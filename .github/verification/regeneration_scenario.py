"""Replay the ordinary regeneration special for all seven creep sizes."""

from decimal import Decimal
from pathlib import Path
import re
from textwrap import indent

from record_lockstep import HERE, ROOT, extract


def prepare(project: Path) -> None:
    script = (HERE / "smoke/regeneration.gd.in").read_text()
    sources = {
        "CreepSize": ("enums/creep_size.gd", ("enum enm",)),
        "ModificationType": ("enums/modification_type.gd", ("enum enm",)),
        "Unit": ("unit/unit.gd", (
            "func get_uid", "func modify_property", "func _modify_property_internal",
            "func get_base_health", "func get_base_health_bonus", "func get_base_health_bonus_percent",
            "func get_overall_health", "func get_health_ratio", "func get_base_health_regen_bonus",
            "func get_base_mana", "func get_base_mana_bonus", "func get_base_mana_bonus_percent",
            "func get_overall_mana", "func get_mana_ratio",
        )),
        "Creep": ("creeps/creep.gd", ("func get_size_including_challenge_sizes",)),
        "CreepRegeneration": ("creeps/special_buffs/creep_regeneration.gd", (
            "var _regen_ratio_map", "func _init", "func on_create", "static func regen_special_on_create",
        )),
    }
    for name, (path, names) in sources.items():
        content = (ROOT / "src" / path).read_text()
        methods = "\n".join(extract(content, declaration) for declaration in names)
        script = script.replace(f"\t@{name}@", indent(methods.rstrip(), "\t"))
    (project / "scenario.gd").write_text(script)


# Pin fixture inputs and order. Preserve observed output, even if it is
# incorrect, for TLC to validate. Reject missing events and nonintegral
# measurements rather than silently rounding them.
HEALTH = (10000, 20000, 10000, 20000, 10000, 20000, 10000)
PRIOR = (0, 10, -5, 0, 10, -5, 10)
NUMBER = r"-?(?:0|[1-9][0-9]{0,9})(?:\.[0-9]{1,15})?"
LINE = re.compile(
    rf"creep_regeneration_applied target_uid=(\d+) creep_size=(\d+) "
    rf"overall_health=({NUMBER}) bonus=({NUMBER})->({NUMBER})"
)


def convert(lines: list[str]) -> list[str]:
    if len(lines) != len(HEALTH):
        raise ValueError("expected one ordinary regeneration event per creep size")
    records = []
    for index, line in enumerate(lines):
        match = LINE.fullmatch(line)
        if not match:
            raise ValueError(f"invalid Regeneration record {index + 1}")
        uid, size = map(int, match.groups()[:2])
        hp, prior, bonus = map(Decimal, match.groups()[2:])
        if (uid, size, hp, prior) != (index + 1, index, HEALTH[index], PRIOR[index]):
            raise ValueError(f"unexpected Regeneration inputs at record {index + 1}")
        if bonus != bonus.to_integral_value():
            raise ValueError(f"nonintegral Regeneration bonus at record {index + 1}")
        records.append(
            f"[size |-> {size}, hp |-> {int(hp)}, prior |-> {int(prior)}, bonus |-> {int(bonus)}]"
        )
    return records
