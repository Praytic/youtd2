"""Compare optional hazard checks without changing the verification gate."""

import argparse
import json
from pathlib import Path
import subprocess
import sys
from time import monotonic


HERE = Path(__file__).resolve().parent
CASES = {
    "END-01": ("end_scenario.py", "late_leak, clean_loss, guard_removed"),
    "WAVE-01": ("wave_progress.py", "progress_ok, progress_missing"),
}
STATUS = {0: "pass", 1: "error", 2: "finding", 3: "inconclusive"}


def measure(constraint, args):
    script, cases = CASES[constraint]
    folder = args.output / constraint
    command = [sys.executable, str(HERE / script), "--godot", str(args.godot),
               "--output", str(folder)]
    replay = f'python3 .github/verification/{script} --godot godot --output ../{constraint}'
    if constraint == "WAVE-01":
        command += ["--jar", str(args.jar)]
        replay += ' --jar "$TLA2TOOLS_JAR"'
    row = dict(constraint=constraint, scenarios=cases, replay=replay, status="error")
    if not (HERE / script).is_file():
        return dict(row, status="inconclusive", detail="Pilot absent at this revision", seconds=0)

    start = monotonic()
    try:
        with (args.output / f"{constraint}.log").open("w") as log:
            proc = subprocess.run(command, stdout=log, stderr=subprocess.STDOUT, timeout=200)
        report = json.loads((folder / "report.json").read_text())
        if (not isinstance(report, dict) or report.get("constraint") != constraint
                or proc.returncode not in STATUS or report.get("status") != STATUS[proc.returncode]
                or not isinstance(report.get("detail"), str)):
            raise ValueError("inconsistent pilot report or exit status")
        row.update(status=report["status"], detail=report["detail"],
                   mode=report.get("mode"), seed=report.get("seed"))
    except (OSError, ValueError, subprocess.TimeoutExpired) as exc:
        row["detail"] = str(exc)
    row["seconds"] = round(monotonic() - start, 2)
    return row


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--revision", required=True)
    parser.add_argument("--godot", default="godot")
    parser.add_argument("--jar", type=Path, required=True)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=False)
    checks = [measure(name, args) for name in CASES]
    (args.output / "comparison.json").write_text(
        json.dumps(dict(revision=args.revision, checks=checks), indent=2) + "\n")
    print("### Gameplay hazards (advisory)\n")
    print("| Constraint | Result | Added seconds | Scenarios |")
    print("| --- | --- | ---: | --- |")
    for row in checks:
        print(f"| {row['constraint']} | {row['status']} | {row['seconds']} | {row['scenarios']} |")
    print("\nSee `hazards/comparison.json` in the Waves artifact for evidence and replay commands.")
    if any(row["status"] == "error" for row in checks):
        raise SystemExit(1)


if __name__ == "__main__":
    main()
