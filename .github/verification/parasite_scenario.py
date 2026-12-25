"""Replay overlapping Slumbering Parasite hits in the Towers fixture."""

import csv
from pathlib import Path
import re
from textwrap import indent

from record_lockstep import HERE, ROOT, extract
import towers_scenario


# Tier, level on first and second hit, second at which deletion is queued
# (6 means still valid at the end of the five-second observation window).
CASES = ((1, 1, 25, 6), (2, 25, 1, 6), (3, 30, 30, 3), (4, 30, 1, 4))
BEHAVIOR = "towers/tower_behaviors/afflicted_obelisk.gd"


def prepare(project: Path):
    with (ROOT / "data/tower_properties.csv").open(newline="") as source:
        tiers = sorted((int(row["tier"]), int(row["ability list"]))
                       for row in csv.DictReader(source)
                       if row["family id"] == "121" and row["script path"] == f"res://src/{BEHAVIOR}")
    if tiers != [(tier, tier + 102) for tier in range(1, 5)]:
        raise ValueError("Unexpected Slumbering Parasite tiers or abilities")

    towers_scenario.prepare(project)
    (project / "scenario.gd").rename(project / "tower_base.gd")
    with (project / "tower_utils.gd").open("a") as utils:
        utils.write('\nconst ManualTimer = preload("res://tower_base.gd").ManualTimer\n')
        utils.write(towers_scenario._methods("singletons/utils.gd", "create_manual_timer unit_is_valid"))

    script = (HERE / "smoke/parasite.gd.in").read_text()
    script = script.replace("CASE_ROWS", repr([list(case) for case in CASES]))
    for name, path in (("AttackType", "attack_type"), ("ModificationType", "modification_type")):
        source = (ROOT / f"src/enums/{path}.gd").read_text()
        script += f"\nclass {name}:\n" + indent(extract(source, "enum enm"), "\t")
    script += "\nclass Afflicted extends TowerBehavior:\n\tvar _stats: Dictionary\n"
    script += indent(extract((ROOT / "src" / BEHAVIOR).read_text(), "var parasite_bt")
                     + towers_scenario._methods(BEHAVIOR, "get_tier_stats load_triggers tower_init on_damage"), "\t")
    script = script.replace("UNIT_METHODS", indent(towers_scenario._methods(
        "unit/unit.gd", "modify_property _modify_property_internal"), "\t"))
    (project / "scenario.gd").write_text(script)


def convert(lines):
    """Pin inputs and the marker refresh. Leave the combat results to TLC."""
    trace = towers_scenario._Trace(lines)
    records = []

    def added(uid, name):
        trace.take("unit_buff_added", target_uid=uid, buff_type=name,
                   buff_list_size=1, buff_map_size=1)

    for tier, first, second, lost in CASES:
        added(tier, "-triggers_bt")
        trace.take("buff_applied", caster_uid=tier, target_uid=tier, buff_type="-triggers_bt",
                   level=0, time=-1, result="created")
        added(tier + 10, "-parasite_bt")
        for sec in range(6):
            if sec < 2:
                trace.take("buff_applied", caster_uid=tier, target_uid=tier + 10,
                           buff_type="-parasite_bt", level=0, time="1.5",
                           result="created" if sec == 0 else "refreshed")
            row = trace.take("parasite", tier=tier, sec=sec)
            values = []
            for field in ("nature", "strikes", "seen"):
                if not re.fullmatch(r"0|[1-9][0-9]{0,5}", row[field]):
                    raise ValueError(f"Invalid Parasite {field}")
                values.append(row[field])
            records.append(f"Observe(Case({tier}, {first}, {second}, {lost}), {sec}, "
                           + ", ".join(values) + ")")
    trace.finish()
    return records
