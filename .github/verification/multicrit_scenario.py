"""Record attack multicrit calculations using the production helper."""
from decimal import Decimal
from pathlib import Path
import re

from record_lockstep import HERE, ROOT, extract


def prepare(project: Path) -> None:
    script = (HERE / "smoke/multicrit.gd.in").read_text()
    source = (ROOT / "src/unit/unit.gd").read_text()
    for method in ("get_uid", "get_prop_atk_crit_damage", "_calc_attack_multicrit_from_crit_count"):
        body = extract(source, "func " + method)
        script += "\n" + "".join("\t" + line + "\n" if line.strip() else "\n"
                                  for line in body.splitlines())
    (project / "scenario.gd").write_text(script)


# Fixed count and multiplier inputs, in exact quarter units. The result
# comes only from the recorder and is checked by TLC.
INPUTS = ((0, 6), (1, 6), (3, 6), (2, 7), (3, 3), (4, 2))
NUMBER = r"-?(?:0|[1-9][0-9]{0,2})(?:\.[0-9]{1,8})?"
LINE = re.compile(
    rf"attack_multicrit_resolved unit_uid=7 crit_count=([0-4]) "
    rf"crit_damage=({NUMBER}) ratio=({NUMBER})"
)


def quarters(raw: str) -> int:
    value = Decimal(raw) * 4
    if value != value.to_integral_value():
        raise ValueError(f"Multicrit value is not an exact quarter: {raw!r}")
    return int(value)


def convert(lines: list[str]) -> list[str]:
    if len(lines) != len(INPUTS):
        raise ValueError("Incomplete or extra Multicrit records")
    records = []
    for number, (line, inputs) in enumerate(zip(lines, INPUTS), 1):
        match = LINE.fullmatch(line)
        if not match:
            raise ValueError(f"Malformed Multicrit line {number}")
        count, damage, ratio = int(match[1]), quarters(match[2]), quarters(match[3])
        if (count, damage) != inputs:
            raise ValueError(f"Wrong Multicrit inputs at line {number}")
        if not -500 <= ratio <= 500:
            raise ValueError(f"Multicrit ratio outside fixture bounds at line {number}")
        records.append(f"[count |-> {count}, critDamage |-> {damage}, ratio |-> {ratio}]")
    return records
