"""Run PlaytestBot in a disposable copy of the actual game and verify its recording."""
import argparse
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

from package_game import check_client_config, check_tree
from playtest_trace import ROOT, LAST_WAVE, read_log, replay, require

FIXTURES = Path(__file__).parent / "playtest"
SHUTDOWN_LOG = "playtest_shutdown.json"


def markers(stdout):
    starts = re.findall(r"^PLAYTEST_STARTED seed=(\d+) towers=([1-9]\d*) waves=(\d+)$", stdout, re.M)
    ends = re.findall(r"^PLAYTEST_FINISHED outcome=(won|lost)$", stdout, re.M)
    require(len(starts) == len(ends) == 1 and int(starts[0][2]) == LAST_WAVE,
            "expected a full-length game with bot towers and one terminal outcome")
    return int(starts[0][0]), int(starts[0][1]), ends[0]


def known_exit_diagnostic(stdout):
    # Godot 4.3 reports this resource even after a normal return to title.
    # Only classify it after the result and with verbose resource attribution.
    end = re.search(r"^PLAYTEST_FINISHED outcome=(?:lost|won)$", stdout, re.M)
    if not end:
        return False
    shutdown = stdout[end.end():]
    return bool(re.search(
        r"^ERROR: 1 resources still in use at exit\.\n"
        r" +at: clear \(core/io/resource\.cpp:599\)\n"
        r"Resource still in use: res://src/towers/event\.gd \(GDScript\)$", shutdown, re.M))


def run_engine(godot, root, output, work, observe_stop=False):
    project = work / "game"
    check_tree(root / "assets")
    check_client_config(root)
    shutil.copytree(root, project, ignore=shutil.ignore_patterns(".git", ".godot", "__pycache__"))
    data = work / "data"
    env = {"PATH": os.environ["PATH"], "HOME": str(work), "XDG_DATA_HOME": str(data), "LANG": "C.UTF-8"}
    args = [str(godot.resolve(strict=True)), "--headless", "--path", str(project)]

    def engine(stage, options, timeout, initial=False):
        # Never include the raw engine console or asset configuration in an artifact.
        result = subprocess.run(args + options, env=env, cwd=project, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, timeout=timeout)
        stdout = result.stdout.decode("utf-8", errors="replace")
        errors = re.findall(r"(?m)^\s*(?:SCRIPT )?ERROR:", stdout)
        known = stage == "PlaytestBot" and len(errors) == 1 and known_exit_diagnostic(stdout)
        # Report source locations without the arguments or the content of messages.
        locations = sorted(set(re.findall(r"res://(src/[\w/]+\.gd:\d+)", stdout)))
        with (output / "engine.log").open("a") as log:
            print(stage, "exit", result.returncode, "errors", len(errors), file=log)
            if known:
                warning = "Warning: Godot retained src/towers/event.gd at shutdown after the match."
                print(warning, file=log)
                print(warning)
            for location in locations:
                print(location, file=log)
        require(result.returncode == 0 and (initial or not errors or known), f"{stage} failed, see engine.log")
        return stdout

    # Fresh imports can briefly see unresolved resources. The second pass must be clean.
    engine("initial import", ["--import"], 600, initial=True)
    engine("asset check", ["--import"], 600)
    shutil.copyfile(FIXTURES / "driver.gd.in", project / "nightly_driver.gd")
    shutil.copyfile(FIXTURES / "override.cfg.in", project / "override.cfg")
    options = ["--fixed-fps", "30", "--disable-render-loop", "--verbose"]
    if observe_stop:
        options.extend(["--", "--observe-stop"])
    try:
        console = engine("PlaytestBot", options, 2400)
    finally:
        user_data = data / "godot/app_userdata/YouTD 2"
        for name in ("sim_trace.log", SHUTDOWN_LOG):
            evidence = user_data / name
            if evidence.is_file():
                shutil.move(evidence, output / name)
    return markers(console)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--godot", required=True, type=Path)
    parser.add_argument("--jar", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--observe-stop", action="store_true", help="run the END-01 shutdown pilot")
    args = parser.parse_args()
    output = args.output.resolve()
    require(not output.is_relative_to(ROOT), "store the playtest outside the game tree")
    output.mkdir(parents=True, exist_ok=False)
    with tempfile.TemporaryDirectory() as tmp:
        seed, towers, verdict = run_engine(args.godot, ROOT, output, Path(tmp), args.observe_stop)
    shutdown_log = output / SHUTDOWN_LOG if args.observe_stop else None
    records, summary = read_log(output / "sim_trace.log", verdict, shutdown_log)
    summary.update(seed=seed, starting_towers=towers)
    (output / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")
    replay(records, args.jar, output)
    print(f"PlaytestBot {verdict} on wave {summary['waves']}. Verified {summary['lines']} events "
          f"including {len(records)} TLC records.")
    if args.observe_stop:
        end01 = summary["end01"]
        print(f"END-01 verified one {verdict} result and a frozen game clock through "
              f"{end01['turns_after_stop']} turns after simulation stopped.")
        if end01["victory"] == "not_exercised":
            print("END-01 victory was not exercised.")
        elif not end01["late_zero_lives"]:
            print("END-01 a fall to zero lives after victory was not exercised.")


if __name__ == "__main__":
    main()
