"""Capture the Arcane Book of Power award effect through production methods."""

import re
from textwrap import indent

from record_lockstep import HERE, ROOT, extract


def _body(path, names, prefix="func "):
    source = (ROOT / "src" / path).read_text(encoding="utf-8")
    return indent("\n".join(extract(source, prefix + name) for name in names.split()), "\t")


def prepare(project):
    scene = (HERE / "smoke/arcanebook.gd.in").read_text(encoding="utf-8")
    scene += _body("items/item.gd", "consume get_player get_uid")
    scene += "\nclass Player extends Node:\n"
    scene += "\tvar _id: int = 1\n\tvar _tomes: int\n"
    scene += _body("player/player.gd", "MAX_KNOWLEDGE_TOMES", "const ")
    scene += _body("player/player.gd", "get_id get_tomes add_tomes _set_tomes")
    scene += "\nclass ArcaneBookBehavior extends ItemBehavior:\n"
    scene += _body("items/item_behaviors/arcane_book_of_power.gd", "on_consume")
    (project / "scenario.gd").write_text(scene, encoding="utf-8")


def convert(lines):
    """Require all three awards and both actual clamp observations."""
    if len(lines) != 5:
        raise ValueError(f"expected five Arcane Book lines, got {len(lines)}")
    records = []
    for uid, index in ((1, 0), (2, 2), (3, 4)):
        award = re.fullmatch(
            rf"arcane_book_tomes_awarded player_id=1 item_uid={uid} tomes=(\d{{1,6}})->(\d{{1,6}})",
            lines[index],
        )
        if not award:
            raise ValueError(f"expected complete award for book {uid}")
        before, after = map(int, award.groups())
        if index:
            clamp = re.fullmatch(
                r"balance_clamped player_id=1 balance=tomes requested=(\d{1,7}) clamped=(\d{1,6})",
                lines[index - 1],
            )
            if not clamp or tuple(map(int, clamp.groups())) != (before + 8, after):
                raise ValueError(f"inconsistent clamp for book {uid}")
        records.append(f"[before |-> {before}, after |-> {after}]")
    return records
