"""Record Void Drake's periodic XP drain through the game methods in Godot."""

import csv
from pathlib import Path
import re

from record_lockstep import HERE, ROOT, extract


# Each row is a fresh tower: tier, level, centiunits above its level floor.
CASES = ((1, 1, 0), (1, 1, 9), (1, 1, 10), (1, 1, 11),
         (1, 1, 1000), (2, 1, 1000), (2, 24, 11),
         (1, 25, 400), (2, 25, 400), (1, 26, 1000), (2, 26, 1000))


def xp_table():
    with (ROOT / "data/exp_for_level.csv").open(newline="") as source:
        return {int(row["level"]): int(row["exp"]) for row in csv.DictReader(source)}


def methods(path, names, *, static=False):
    content = (ROOT / "src" / path).read_text()
    return "".join(
        ("static " if static else "") + extract(content, "func " + name)
        for name in names.split()
    )


def indent(body):
    return "".join("\t" + line + "\n" if line.strip() else "\n" for line in body.splitlines())


def prepare(project: Path):
    """Copy exact production methods; stub players, visuals and unrelated tower state."""
    script = (HERE / "smoke/voiddrain.gd.in").read_text()
    script = script.replace("CASE_ROWS", repr([list(case) for case in CASES]))
    script += "\nclass VoidDrake extends Node:\n" + indent(
        "var tower: Tower\nvar _stats: Dictionary\n" +
        methods("towers/tower_behaviors/void_drake.gd", "get_tier_stats periodic")
    )
    script += "\nclass Unit extends Node:\n" + indent(
        (HERE / "smoke/voiddrain_unit.gd.in").read_text() +
        methods("unit/unit.gd", "get_uid get_exp get_level remove_exp_flat _change_experience")
    )
    script += "\nclass Experience:\n" + indent(
        f"static var _exp_for_level: Dictionary = {xp_table()!r}\n"
        "static var _level_at_exp: Dictionary\n" +
        methods("singletons/experience.gd",
                "make_level_at_exp_map get_exp_for_level get_level_at_exp", static=True)
    )
    constants = (ROOT / "src/singletons/constants.gd").read_text()
    script += "\nclass Constants:\n" + indent("".join(
        extract(constants, "const " + name)
        for name in ("TOWER_MAX_LEVEL_WITH_BONUS", "LEVEL_UP_EFFECT_SIZE")
    ))
    (project / "scenario.gd").write_text(script)


FIELDS = ("tower_uid", "tier", "level_before", "floor_exp",
          "exp_before", "exp_after", "level_after")


def convert(lines):
    """Require every fixture callback once; leave observed results for TLC."""
    if len(lines) != len(CASES):
        raise ValueError("Incomplete or unexpected VoidDrain trace")
    table = xp_table()
    records = []
    for index, (line, (tier, level, offset)) in enumerate(zip(lines, CASES), start=1):
        parts = line.split(" ")
        if parts[0] != "void_drake_exp_drained" or len(parts) != len(FIELDS) + 1:
            raise ValueError(f"VoidDrain record {index} has wrong event or fields")
        values = {}
        for field, token in zip(FIELDS, parts[1:]):
            match = re.fullmatch(field + r"=(0|[1-9][0-9]*)", token)
            if not match:
                raise ValueError(f"VoidDrain record {index} has invalid {field}")
            values[field] = int(match[1])
        if (values["tower_uid"], values["tier"], values["level_before"], values["exp_before"]) != (
            index, tier, level, table[level] * 100 + offset,
        ):
            raise ValueError(f"VoidDrain record {index} did not exercise the fixture input")
        records.append(
            "[tier |-> {tier}, levelBefore |-> {level_before}, floorExp |-> {floor_exp}, "
            "expBefore |-> {exp_before}, expAfter |-> {exp_after}, levelAfter |-> {level_after}]".format(
                **values
            )
        )
    return records
