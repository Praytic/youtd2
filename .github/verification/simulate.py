"""Generate fresh Godot traces and replay them with the family's trace spec."""
import argparse
from functools import partial
from importlib import import_module
from pathlib import Path
import subprocess

import lockstep_replay
import network_scenario
import record_lockstep


FAMILIES = ("ArcaneBook", "Consistency", "Economy", "Lockstep", "Session", "Towers", "Waves")


def family_name(name):
    return next((family for family in FAMILIES if family.lower() == name.lower()), name)


def setup(project, family, online, scene=None):
    if scene:
        if family not in network_scenario.VARIANTS:
            record_lockstep.prepare_project(project)
        scene(project)
    elif family == "Lockstep":
        record_lockstep.prepare(project)
    elif family in ("Session", "Consistency"):
        network_scenario.prepare(project, family, online)
    else:
        record_lockstep.prepare_project(project)
        import_module(f"{family.lower()}_scenario").prepare(project)


def convert(log, family, online=False, adapter=None):
    if family == "Lockstep":
        return lockstep_replay.parse_log(log)
    with log.open("rb") as stream:
        data = stream.read(65537)
    if len(data) > 65536 or not data.endswith(b"\n") or b"\r" in data.replace(b"\r\n", b""):
        raise ValueError("Oversized or incomplete trace")
    lines = data.decode("ascii").replace("\r\n", "\n")[:-1].split("\n")
    if adapter is not None:
        records = adapter(lines)
    elif family == "Session":
        records = network_scenario.session(lines, online)
    elif family == "Consistency":
        records = network_scenario.consistency(lines)
    else:
        records = import_module(f"{family.lower()}_scenario").convert(lines)
    if not records:
        raise ValueError(f"No {family} records")
    return "<<\n" + ",\n".join(records) + "\n>>"


def variants(family):
    if family in network_scenario.VARIANTS:
        return network_scenario, network_scenario.VARIANTS[family]
    if family in ("Economy", "Waves"):
        module = import_module(f"{family.lower()}_scenario")
        return module, module.VARIANTS
    return None, {}


def run(family, engine, jar, directory, online=False, *, variant=None):
    directory.mkdir(parents=True, exist_ok=True)
    log = directory / "sim_trace.log"
    adapter = None
    errors = ()
    scene = None
    if variant:
        module, cases = variants(family)
        scene, adapter = cases[variant]
        errors = getattr(module, "EXPECTED_ERRORS", {}).get(variant, ())
    prepare = partial(setup, family=family, online=online, scene=scene)
    record_lockstep.record(engine, log, family, prepare, expected_errors=errors)
    trace = convert(log, family, online, adapter)
    print(lockstep_replay.check_trace(family, trace, jar, online=online, diagnostics=directory))
    print(f"{family} replay passed ({log})")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--family", required=True, type=family_name, choices=FAMILIES)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--godot", default="godot")
    parser.add_argument("--jar", required=True, type=Path)
    args = parser.parse_args()
    try:
        run(args.family, args.godot, args.jar, args.output)
        if args.family == "Towers":
            run("Parasite", args.godot, args.jar, args.output / "parasite")
        if args.family == "Session":
            run(args.family, args.godot, args.jar, args.output / "online", online=True)
        for case in variants(args.family)[1]:
            run(args.family, args.godot, args.jar, args.output / case, variant=case)
    except (OSError, ValueError, RuntimeError, subprocess.TimeoutExpired) as error:
        parser.exit(1, f"{args.family} replay failed: {error}\n")
