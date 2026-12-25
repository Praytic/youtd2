"""Require fresh runtime evidence for every SimBus signal across the matrix."""

import argparse
from collections import defaultdict
from pathlib import Path
import re

from record_lockstep import ROOT
from simulate import FAMILIES, variants


def coverage(directory, sha):
    observed = defaultdict(list)
    for family in FAMILIES:
        root = directory / f"{family.lower()}-{sha}"
        cases = ["", *variants(family)[1]]
        if family == "Towers":
            cases.append("parasite")
        if family == "Session":
            cases.append("online")
        for case in cases:
            path = root / case / "sim_trace.log"
            events = {line.split(" ", 1)[0] for line in path.read_text(encoding="ascii").splitlines()}
            # Parasite replay also records a fixture observation, not a SimBus signal.
            if family == "Towers" and case == "parasite":
                events.discard("parasite")
            if not events:
                raise ValueError(f"Empty trace: {path}")
            for event in events:
                observed[event].append(f"{family}/{case or 'default'}")
    return observed


def report(observed):
    source = (ROOT / "src/singletons/sim_bus.gd").read_text()
    signals = set(re.findall(r"^signal (\w+)", source, re.M))
    if not signals or signals != observed.keys():
        raise ValueError(f"Unseen SimBus signals: {sorted(signals - observed.keys())}, "
                         f"unknown signals: {sorted(observed.keys() - signals)}")
    rows = [f"### Runtime event coverage ({len(observed)}/{len(signals)})", "",
            "| Signal | Scenarios |", "| --- | --- |"]
    rows.extend(f"| `{name}` | {', '.join(observed[name])} |" for name in sorted(signals))
    return "\n".join(rows)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    parser.add_argument("sha")
    args = parser.parse_args()
    print(report(coverage(args.directory, args.sha)))
