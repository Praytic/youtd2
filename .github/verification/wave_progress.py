"""WAVE-01. Compare Godot spawn progress with a bounded TLC liveness check."""

import argparse
from functools import partial
import json
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

import record_lockstep
import tlc
import waves_scenario


class MissingEvidence(ValueError):
    """A truncated trace or an unmodeled control path cannot establish progress."""


def observe(lines, missing):
    """Return the first failed spawn and players still blocked after active updates."""
    started, failed = set(), {}
    count = {1: 0, 2: 0}
    # The independent clock must freeze twice and then advance again.
    samples = iter((player, paused, elapsed) for paused, elapsed in
                   [(False, 1), (True, 1), (True, 1), (False, 2), (False, 3)]
                   for player in (1, 2))
    blocked = set()
    # Only the two observed one-shot timers can make progress in this fixture.
    sampled = False
    for number, line in enumerate(lines, 1):
        event, _, fields = line.partition(" ")
        if event == "spawn_sample":
            sampled = True
            match = re.fullmatch(
                r"player=([12]) level=1 index=(\d+) state=(\d+) stopped=(true|false) "
                r"paused=(true|false) elapsed=(\d+)", fields)
            if not match:
                raise MissingEvidence(f"malformed sample at line {number}")
            player, index, state, stopped, paused, elapsed = match.groups()
            player = int(player)
            if (player, paused == "true", int(elapsed)) != next(samples, None):
                raise MissingEvidence(f"unexpected player or clock at line {number}")
            if int(index) != count[player] or state != ("2" if count[player] == 2 else "1"):
                raise MissingEvidence(f"spawner and trace disagree at line {number}")
            if elapsed == "3" and count[player] < 2:
                if stopped != "true" or player not in failed:
                    raise MissingEvidence(f"unresolved timer for player {player}")
                blocked.add(player)
            continue

        if sampled:
            raise MissingEvidence(f"new behavior during the observation window at line {number}")
        schema = waves_scenario.SCHEMAS.get(event)
        match = re.fullmatch(schema, fields) if schema else None
        if not match or event not in ("wave_started", "creep_spawned", "creep_spawn_failed"):
            raise MissingEvidence(f"unexpected event at line {number}")
        player, level, *data = match.groups()
        player = int(player)
        if level != "1" or player not in count:
            raise MissingEvidence(f"unexpected wave at line {number}")
        if event == "wave_started":
            if player in started or data != ["first"]:
                raise MissingEvidence(f"unexpected start at line {number}")
            started.add(player)
        elif player not in started or data != [str(count[player]), "2"] or count[player] >= 2:
            raise MissingEvidence(f"invalid spawn at line {number}")
        elif event == "creep_spawn_failed":
            if count[player] != 1:
                raise MissingEvidence(f"wrong failure position at line {number}")
            failed.setdefault(player, number)
        else:
            count[player] += 1

    if next(samples, None) or set(failed) != ({1} if missing else set()) or count[2] != 2:
        raise MissingEvidence("missing clock, fault injection or peer completion")
    return failed, blocked


def liveness(jar, directory, failed):
    """The only temporal property is WaveProgress. Tool failures are never findings."""
    model = tlc.ROOT / "spec/waves/SpawnProgress.tla"
    config = ("SPECIFICATION Spec\nCONSTANT Missing = {" + ", ".join(map(str, sorted(failed))) +
              "}\nPROPERTY WaveProgress\n")
    (directory / "SpawnProgress.cfg").write_text(config)
    with tempfile.TemporaryDirectory() as tmp:
        shutil.copy(model, tmp)
        shutil.copy(directory / "SpawnProgress.cfg", tmp)
        proc = subprocess.run(
            ["java", "-XX:+UseParallelGC", f"-Djava.io.tmpdir={tmp}", "-cp", str(jar.resolve()),
             "tlc2.TLC", "-tool", "-workers", "1", "SpawnProgress"],
            cwd=tmp, env=tlc.java_environment(), stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
            text=True, timeout=60)
    (directory / "tlc.log").write_text(proc.stdout)
    check = tlc.Check("Waves", "SpawnProgress", "SpawnProgress")
    error = tlc.classify(check, proc.returncode, proc.stdout)
    if error is None:
        return True
    messages = tlc.MESSAGE.findall(proc.stdout)
    errors = [code for code, kind, _ in messages if kind in ("1", "2")]
    states = [body for code, kind, body in messages if (code, kind) == ("2217", "4")]
    if (proc.returncode == 13 and errors == ["2116", "2264"] and messages[-1][:2] == ("2186", "0")
            and len(messages) * 2 == len(re.findall(r"^@!@!@(?:STARTMSG|ENDMSG)\b", proc.stdout, re.M))
            and sum(code == "2219" and kind == "0" for code, kind, _ in messages) == 1
            and any(code == "2122" for code, _, _ in messages)
            and states and "completed = {2}" in states[-1] and "armed = {}" in states[-1]):
        return False
    raise RuntimeError(error)


def prepare(project, scenario):
    record_lockstep.prepare_project(project)
    waves_scenario.prepare(project, scenario=scenario)


def run(godot, jar, output):
    for missing in (False, True):
        case = "progress_missing" if missing else "progress_ok"
        directory = output / case
        directory.mkdir(parents=True, exist_ok=True)
        log = directory / "sim_trace.log"
        errors = waves_scenario.EXPECTED_ERRORS["failed"] if missing else ()
        record_lockstep.record(godot, log, "Waves", partial(prepare, scenario=case), errors)
        failed, blocked = observe(log.read_text(encoding="ascii").splitlines(), missing)
        progresses = liveness(jar, directory, failed)
        if progresses != (not blocked):
            raise MissingEvidence(f"{case}: model and runtime disagree")
        if blocked:
            return "finding", (f"{case} trace line {failed[1]}: player 1, wave 1, spawn index 1 "
                               "remains pending with its timer stopped while player 2 finishes spawning")
        print(f"WAVE-01 {case} completed")
    return "pass", "both players finished spawning"


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--godot", default="godot")
    parser.add_argument("--jar", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=False)
    try:
        status, detail = run(args.godot, args.jar, args.output)
    except MissingEvidence as exc:
        status, detail = "inconclusive", str(exc)
    except (OSError, RuntimeError, ValueError, subprocess.TimeoutExpired) as exc:
        status, detail = "error", str(exc)
    report = dict(constraint="WAVE-01", status=status, detail=detail, seed=21, mode="Build")
    (args.output / "report.json").write_text(json.dumps(report, indent=2) + "\n")
    print(f"WAVE-01 {status}: {detail}")
    raise SystemExit({"pass": 0, "error": 1, "finding": 2, "inconclusive": 3}[status])
