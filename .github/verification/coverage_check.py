"""Check the production script inventory and require evidence for changes to mapped paths."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[2]


def inventory(data):
    result = {p: set() for p in data["unmodeled"]}
    for family, model in data["models"].items():
        for name in model["paths"] + data["shared"]:
            result.setdefault(name, set()).add(family)
    return {f"src/{name}.gd": families for name, families in result.items()}


def validate(data):
    source = {p.relative_to(ROOT).as_posix() for p in (ROOT / "src").rglob("*.gd")
              if "tests" != p.relative_to(ROOT / "src").parts[0]}
    paths = inventory(data)
    for path in sorted(source - paths.keys()):
        yield f"{path}: unclassified production script"
    for path in sorted(paths.keys() - source):
        yield f"{path}: stale coverage entry"
    bus = (ROOT / "src/singletons/sim_bus.gd").read_text()
    signals = set(re.findall(r"^signal (\w+)", bus, re.M))
    assigned = set()
    modules = {p.stem for p in (ROOT / "spec").glob("*.tla") if not p.stem.endswith("Trace")}
    if modules != data["models"].keys():
        yield "model inventory does not match spec/*.tla"
    for family, model in data["models"].items():
        if family not in modules:
            continue
        if not all(model.get(k) for k in ("paths", "properties", "events", "limits")):
            yield f"{family}: incomplete mapping"
        cfg = (ROOT / "spec" / f"{family}.cfg").read_text().split()
        for prop in model["properties"]:
            if prop not in cfg:
                yield f"{family}: missing property {prop}"
        assigned.update(model["events"])
        for name in model["paths"] + data["shared"]:
            if name in data["unmodeled"]:
                yield f"{name}: both mapped and unmodeled"
    for event in sorted(signals ^ assigned):
        yield f"event inventory differs from SimBus: {event}"


def drift(data, previous, changed):
    current, old = inventory(data), inventory(previous)
    for path in sorted(changed):
        families = current.get(path, set()) | old.get(path, set())
        if not families:
            continue
        target = ROOT / path
        digest = hashlib.sha256(target.read_bytes()).hexdigest() if target.exists() else "deleted"
        note = data["rationales"].get(path, {})
        if (note.get("sha256") == digest and note.get("reason", "").strip()
                and note != previous.get("rationales", {}).get(path)):
            continue
        for family in sorted(families):
            evidence = {f"spec/{family}.tla", f"spec/{family}Trace.tla",
                        f".github/verification/test_{family.lower()}_replay.py"}
            if not changed & evidence:
                yield f"{path}: update {family} model or replay test, or explain unchanged behavior ({digest})"


def git(*args):
    return subprocess.check_output(["git", *args], cwd=ROOT, text=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base", help="PR base SHA")
    base = parser.parse_args().base
    manifest = "spec/coverage.json"
    data = json.loads((ROOT / manifest).read_text())
    errors = list(validate(data))
    if base:
        revision = git("rev-parse", "--verify", "--end-of-options", base + "^{commit}").strip()
        changed = set(git("diff", "--name-only", "--no-renames", "-z", revision, "HEAD", "--").split("\0"))
        # The initial rollout adds the manifest to a base that has none.
        previous = (json.loads(git("show", f"{revision}:{manifest}"))
                    if git("ls-tree", revision, "--", manifest) else data)
        errors.extend(drift(data, previous, changed))
    paths = inventory(data)
    partial = sum(bool(families) for families in paths.values())
    print(f"{len(paths)} scripts, {partial} partially mapped, {len(paths) - partial} unmodeled")
    if errors:
        raise SystemExit("\n".join(errors))


if __name__ == "__main__":
    main()
