"""Record and verify a synthetic solo match in two fresh Godot processes."""

import argparse
from datetime import datetime, timezone
from zipfile import ZipFile
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import uuid

from telemetry_contract import (
    ContractError, LocalIngest, MAX_WIRE_BYTES, load_match, validate_checkpoints,
)
from package_game import PackageError, check_client_config, check_tree

ROOT = Path(__file__).resolve().parents[2]
FIXTURES = Path(__file__).resolve().with_suffix("")
SEED = 42973
TICK_HZ = 30
TURN_LENGTH = 1
PILOT_LAST_TICK = 180
ENGINE_VERSION = "4.3.stable.official.77dcf97d8"


class ReplayError(ValueError):
    pass


def require(condition, message):
    if not condition:
        raise ReplayError(message)


def is_hex(value, length):
    return isinstance(value, str) and re.fullmatch("[0-9a-f]{%d}" % length, value) is not None


def is_int(value, minimum, maximum):
    return type(value) is int and minimum <= value <= maximum


def exact_fields(value, names):
    return isinstance(value, dict) and value.keys() == names


def unique_fields(pairs):
    result = {}
    for name, value in pairs:
        require(name not in result, "duplicate JSON field")
        result[name] = value
    return result


def read_json(path):
    with path.open("rb") as stream:
        data = stream.read(MAX_WIRE_BYTES + 1)
    require(len(data) <= MAX_WIRE_BYTES, "verification input exceeds size limit")
    return json.loads(data, object_pairs_hook=unique_fields)


def compare_checkpoints(expected, actual, last_tick):
    validate_checkpoints(actual, last_tick)
    if [row["tick"] for row in expected] != [row["tick"] for row in actual]:
        raise ReplayError("replay checkpoint ticks differ from the recording")
    for recorded, replayed in zip(expected, actual, strict=True):
        if recorded["state_sha256"] != replayed["state_sha256"]:
            raise ReplayError(f"state diverged at tick {recorded['tick']}")


def asset_digest(project):
    # Match the packaging workflow's sorted sha256sum manifest rooted at assets/.
    assets = project / "assets"
    manifest = hashlib.sha256()
    paths = sorted((path for path in assets.rglob("*") if path.is_file()), key=os.fsencode)
    for path in paths:
        name = os.fsencode(path.relative_to(project))
        escaped = any(character in name for character in (b"\\", b"\n", b"\r"))
        name = name.replace(b"\\", b"\\\\").replace(b"\n", b"\\n").replace(b"\r", b"\\r")
        with path.open("rb") as stream:
            digest = hashlib.file_digest(stream, "sha256").hexdigest().encode("ascii")
        manifest.update((b"\\" if escaped else b"") + digest + b"  " + name + b"\n")
    return manifest.hexdigest()


def build_sha(root):
    result = subprocess.run(["git", "rev-parse", "HEAD"], cwd=root, capture_output=True, check=True)
    sha = result.stdout.decode("ascii").strip()
    require(is_hex(sha, 40), "unable to identify repository build")
    return sha


def replace_once(path, original, replacement):
    source = path.read_text(encoding="utf-8")
    require(source.count(original) == 1, f"verification hook no longer matches {path.name}")
    path.write_text(source.replace(original, replacement), encoding="utf-8")


def install_hooks(project):
    shutil.copyfile(FIXTURES / "override.cfg.in", project / "override.cfg")
    shutil.copyfile(FIXTURES / "driver.gd.in", project / "telemetry_replay_driver.gd")
    # Put the driver after SimBus and the other autoloads. Its physics
    # callback still precedes game scene nodes.
    project_file = project / "project.godot"
    source = project_file.read_text(encoding="utf-8")
    autoload = re.findall(r"(?ms)^\[autoload\]\n.*?(?=^\[)", source)
    require(len(autoload) == 1 and "TelemetryReplay=" not in source,
            "verification hook cannot locate the autoloads")
    marker = 'TelemetryReplay="*res://telemetry_replay_driver.gd"\n\n'
    replace_once(project_file, autoload[0], autoload[0] + marker)

    host = project / "src/game_scene/game_host.gd"
    replace_once(host, "\t_turn_length = Utils.get_turn_length()\n",
                 "\t_turn_length = Utils.get_turn_length()\n"
                 "\tif TelemetryReplay.replaying:\n\t\tset_physics_process(false)\n")
    client = project / "src/game_scene/game_client.gd"
    replace_once(client, "func add_action(action: Action):\n",
                 "func add_action(action: Action):\n"
                 "\tif TelemetryReplay.replaying:\n"
                 "\t\tTelemetryReplay.suppress_generated_action(action)\n\t\treturn\n")
    replace_once(client, "\t_update_state()\n\t_current_tick += 1\n",
                 "\t_update_state()\n\t_current_tick += 1\n"
                 "\tTelemetryReplay.completed_tick(self, _current_tick - 1)\n")


def run_godot(base_args, project, profile, stage, options, *, import_first=False, runtime=False):
    # Both game processes have a fresh user:// and never use host preferences.
    profile.mkdir(exist_ok=True)
    env = {
        "PATH": os.environ["PATH"], "HOME": str(profile), "LANG": "C.UTF-8",
        "XDG_DATA_HOME": str(profile / "data"), "XDG_CONFIG_HOME": str(profile / "config"),
        "XDG_CACHE_HOME": str(profile / "cache"),
    }
    try:
        result = subprocess.run(base_args + options, cwd=project, env=env, stdin=subprocess.DEVNULL,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                timeout=90 if runtime else 600)
    except subprocess.TimeoutExpired as error:
        raise ReplayError(f"Godot timed out during {stage}") from error

    stdout = result.stdout.decode("utf-8", errors="replace")
    errors = re.findall(r"(?m)^\s*(?:SCRIPT )?ERROR:", stdout)
    finished, marker, shutdown = stdout.partition("TELEMETRY_REPLAY_FINISHED\n")
    # Godot 4.3 may report this specific resource late in a normal shutdown.
    known_exit = runtime and bool(marker) and len(errors) == 1 and re.search(
        r"(?m)^ERROR: 1 resources still in use at exit\.\n"
        r" +at: clear \(core/io/resource\.cpp:599\)\n"
        r"Resource still in use: res://src/towers/event\.gd \(GDScript\)$", shutdown)
    if result.returncode != 0 or (errors and not (import_first or known_exit)) or (runtime and not marker):
        locations = sorted(set(re.findall(
            r"res://((?:src/[\w/]+|telemetry_replay_driver)\.gd:\d+)", stdout)))
        detail = f" at {', '.join(locations[:5])}" if locations else ""
        # Driver failures carry a fixed category, never player-supplied data.
        diagnostic = re.search(r"(?m)^TELEMETRY_REPLAY_FAILED ([a-z -]+)$", finished)
        if diagnostic:
            detail = f" ({diagnostic[1]})"
        raise ReplayError(f"Godot failed during {stage}{detail}")


def reconstruct_pilot(match):
    """Replay only data rebuilt from typed rows. Never pass the recorder output through."""
    store = LocalIngest()
    wire = json.dumps(match, sort_keys=True, separators=(",", ":")).encode()
    report = store.ingest(wire, datetime.now(timezone.utc).date())
    require(match["last_tick"] == PILOT_LAST_TICK and
            report.row_counts["checkpoints"] == PILOT_LAST_TICK + 1,
            "expected a complete 181-tick pilot window")
    return store.reconstruct(match["match_id"])


def write_json(path, value):
    path.write_text(json.dumps(value, sort_keys=True, separators=(",", ":")) + "\n", encoding="utf-8")


def run(godot, output, replay_path=None):
    output = output.resolve()
    require(not output.is_relative_to(ROOT), "store verification output outside the game tree")
    require(not output.exists(), "verification output directory must be new")
    check_tree(ROOT / "assets")
    check_client_config(ROOT)
    godot = godot.resolve(strict=True)
    version = subprocess.check_output([str(godot), "--version"], timeout=15, text=True)
    require(version.strip() == ENGINE_VERSION, f"replay requires Godot {ENGINE_VERSION}")
    revision = build_sha(ROOT)

    with tempfile.TemporaryDirectory(prefix="youtd2-telemetry-") as directory:
        work = Path(directory)
        project = work / "game"
        # Use the immutable revision, ignoring local preferences and untracked game
        # scripts. Only the external assets and the verification harness are local.
        archive = work / "game.zip"
        subprocess.run(["git", "archive", "--format=zip", "-o", str(archive), revision],
                       cwd=ROOT, check=True)
        with ZipFile(archive) as source:
            source.extractall(project)
        shutil.copytree(ROOT / "assets", project / "assets", dirs_exist_ok=True)
        assets = asset_digest(project)
        install_hooks(project)
        base = [str(godot.resolve(strict=True)), "--headless", "--path", str(project)]
        process_options = ["--fixed-fps", str(TICK_HZ), "--disable-render-loop", "--verbose",
                           "--quit-after", str(PILOT_LAST_TICK + 900), "--"]

        if replay_path is not None:
            match = load_match(replay_path)
            require(match["build_sha"] == revision and match["asset_sha256"] == assets,
                    "replay build or assets differ from the recording")

        run_godot(base, project, work / "import", "initial import", ["--import"], import_first=True)
        run_godot(base, project, work / "import", "asset check", ["--import"])
        if replay_path is None:
            recording = work / "recording.json"
            run_godot(base, project, work / "record", "recording",
                      process_options + ["record", str(recording)], runtime=True)
            recorded = read_json(recording)
            require(exact_fields(recorded, {"last_tick", "actions", "checkpoints"}),
                    "invalid engine recording fields")
            match = {
                "schema_version": 1, "match_id": uuid.uuid4().hex, "provenance": "synthetic",
                "build_sha": revision, "asset_sha256": assets, "seed": SEED, "tick_hz": TICK_HZ,
                "turn_length": TURN_LENGTH, "complete": True, **recorded,
            }

        replay_input = work / "input.json"
        replay_result = work / "result.json"
        replay_input.write_bytes(reconstruct_pilot(match))
        run_godot(base, project, work / "replay", "replay",
                  process_options + ["replay", str(replay_result), str(replay_input)], runtime=True)
        actual = read_json(replay_result)
        require(exact_fields(actual, {"last_tick", "checkpoints", "suppressed_wisdom"})
                and is_int(actual["last_tick"], match["last_tick"], match["last_tick"]),
                "replay last tick differs from the recording")
        compare_checkpoints(match["checkpoints"], actual["checkpoints"], match["last_tick"])
        require(is_int(actual["suppressed_wisdom"], 1, 1), "replay did not suppress generated wisdom")

        output.mkdir(mode=0o700, parents=True, exist_ok=False)
        write_json(output / "match.json", match)
    return match


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--godot", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--replay", type=Path, metavar="MATCH", help="verify an existing synthetic match")
    args = parser.parse_args()
    try:
        match = run(args.godot, args.output, args.replay)
    except (ReplayError, ContractError) as error:
        parser.exit(1, f"{error}\n")
    except (OSError, UnicodeError, json.JSONDecodeError, PackageError, subprocess.SubprocessError):
        parser.exit(1, "Unable to read the game, assets, or verification data.\n")
    print(f"Verified {len(match['actions'])} actions and {len(match['checkpoints'])} checkpoints "
          f"through tick {match['last_tick']}.")


if __name__ == "__main__":
    main()
