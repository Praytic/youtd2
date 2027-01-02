#!/usr/bin/env python3
"""Run public gameplay scenarios with stock Godot in a disposable project."""
import argparse
import json
import math
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
TESTS = ROOT / "tests"


def check_path(path, folder):
    if not isinstance(path, str) or not re.fullmatch(folder + r"/[\w/-]+\.gd", path, re.ASCII):
        raise ValueError(f"Expected a .gd path under {folder}/")
    if not (ROOT / path).is_file():
        raise ValueError(f"Missing {path}")


def matches(actual, expected):
    if type(expected) in (int, float) and type(actual) in (int, float):
        return math.isclose(actual, expected, rel_tol=0, abs_tol=1e-6)
    return type(expected) is type(actual) and actual == expected


def run_case(project, path, engine):
    case = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(case, dict):
        raise ValueError("Expected a scenario object")
    check_path(case.get("source"), "src")
    check_path(case.get("driver"), "tests/drivers")
    steps = case.get("steps")
    if not isinstance(steps, list) or not steps:
        raise ValueError("Expected a nonempty steps array")
    for index, step in enumerate(steps, 1):
        if not isinstance(step, dict) or not isinstance(step.get("expect"), dict) or not step["expect"]:
            raise ValueError(f"Step {index} needs at least one expectation")

    result = subprocess.run(
        [engine, "--headless", "--path", str(project), "--quit-after", "2", "--",
         "res://" + path.relative_to(ROOT).as_posix()],
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace", timeout=30,
        env={**os.environ, "GODOT_SILENCE_ROOT_WARNING": "1", "XDG_DATA_HOME": str(project / ".data")},
    )
    lines = result.stdout.splitlines()
    records = [line[7:] for line in lines if line.startswith("RESULT ")]
    if result.returncode or len(records) != 1 or any("ERROR:" in line for line in lines):
        raise ValueError(f"Godot failed for {case['source']}\n{result.stdout[-1600:]}")
    states = json.loads(records[0])
    if not isinstance(states, list) or len(states) != len(steps):
        raise ValueError("Driver must return one snapshot per step")
    for index, (step, state) in enumerate(zip(steps, states), 1):
        if not isinstance(state, dict):
            raise ValueError(f"Step {index} needs a dictionary snapshot")
        for field, expected in step["expect"].items():
            if field not in state or not matches(state[field], expected):
                actual = json.dumps(state[field]) if field in state else "<missing>"
                raise ValueError(f"{case['source']} step {index}, {field} expected "
                                 f"{json.dumps(expected)}, got {actual}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("case", nargs="?", help="Scenario ID, e.g. timers/one_shot")
    parser.add_argument("--godot", default=os.environ.get("GODOT", "godot"))
    parser.add_argument("--json", action="store_true", help="Emit a single machine-readable result")
    args = parser.parse_args()
    files = {p.relative_to(TESTS).with_suffix("").as_posix(): p for p in sorted(TESTS.rglob("*.json"))}
    if args.case is not None:
        files = {k: p for k, p in files.items() if k == args.case}
    if not files:
        parser.error("No matching scenarios in tests/")
    engine = shutil.which(args.godot)
    if not engine:
        parser.error("Install Godot 4.3 or set GODOT to the executable path")
    failures = []
    with tempfile.TemporaryDirectory(prefix="youtd2-tests-") as tmp:
        project = Path(tmp)
        for name in ("src", "tests", "data"):
            shutil.copytree(ROOT / name, project / name,
                            ignore=shutil.ignore_patterns(".godot", ".gdignore", "__pycache__"))
        shutil.copyfile(TESTS / "project.godot", project / "project.godot")
        for key, path in files.items():
            try:
                if not re.fullmatch(r"[a-z0-9_/-]+", key):
                    raise ValueError("Use lowercase letters, digits, underscores and dashes in scenario IDs")
                run_case(project, path, engine)
            except (ValueError, OSError, subprocess.TimeoutExpired) as exc:
                failures.append({"case": key, "message": str(exc)})
                if not args.json:
                    print(f"FAIL {key}  {exc}\nRerun with python3 tests/run.py {key}")
            else:
                if not args.json:
                    print(f"PASS {key}")
    if args.json:
        print(json.dumps({"total": len(files), "failures": failures}))
    else:
        print(f"{len(files) - len(failures)}/{len(files)} scenarios passed")
    return int(bool(failures))


if __name__ == "__main__":
    raise SystemExit(main())
