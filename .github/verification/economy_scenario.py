"""Capture production economy actions and project their events into EconomyTrace."""

import csv
from functools import partial
from pathlib import Path
import re
from textwrap import indent

from record_lockstep import HERE, ROOT, extract


TOWERS = {"-1": "None", "1": "A1", "439": "A2", "277": "B1"}
EXECUTED = "economy_action_executed"
REJECTED = "economy_action_rejected"
INCOME = "wave_income_paid"
CLAMPED = "balance_clamped"
ACTION = r"player_id=1 action_type=(\d{1,2}) tower_id=(-?\d{1,3}) prev_tower_id=(-?\d{1,3})"
BALANCE = r"([0-9]{1,8})"
CHANGE = f"{BALANCE}->{BALANCE}"
EXECUTED_FIELDS = f"{ACTION} gold_centi={CHANGE} tomes={CHANGE} food={CHANGE}"
REJECTED_FIELDS = f"{ACTION} gold_centi={BALANCE} tomes={BALANCE} food={BALANCE}"
LIFECYCLE = ("player_id=1 action_type={action_type} tower_uid={uid} tower_id={tower} "
             "tier=1 family={tower} level=0 preceding_uid=-1")


def _body(path, names, prefix="func ", static=False):
    source = (ROOT / "src" / path).read_text(encoding="utf-8")
    chunks = [extract(source, prefix + name) for name in names.split()]
    if static:
        chunks = ["static " + chunk for chunk in chunks]
    return indent("\n".join(chunks), "\t")


def prepare(project: Path, *, driver="default"):
    """Install the economy scene in the isolated recorder project."""
    def declaration(path, name):
        return extract((ROOT / "src" / path).read_text(encoding="utf-8"), name)

    scene = (HERE / "smoke/economy.gd.in").read_text(encoding="utf-8")
    scene += "\n\n" + (HERE / f"smoke/economy_{driver}.gd.in").read_text(encoding="utf-8")
    (project / "economy_utils.gd").write_text(
        (HERE / "smoke/economy_utils.gd.in").read_text(encoding="utf-8"), encoding="utf-8"
    )
    with (project / "project.godot").open("a", encoding="utf-8") as config:
        config.write('Utils="*res://economy_utils.gd"\n')
    player = (HERE / "smoke/economy_player.gd.in").read_text(encoding="utf-8")
    player += _body("player/player.gd", "STARTING_ELEMENT_COST MAX_GOLD MAX_KNOWLEDGE_TOMES "
                    "KNOWLEDGE_TOMES_INCOME INTEREST_GAIN_MAX", "const ")
    player += _body(
        "player/player.gd",
        "get_id get_tower_stash give_gold add_gold get_gold spend_gold enough_gold_for_tower "
        "get_tomes add_tomes spend_tomes enough_tomes_for_tower get_food enough_food_for_tower "
        "add_food_for_tower remove_food_for_tower _set_gold_centi _set_tomes disable_rolling "
        "research_element get_element_level get_research_cost can_afford_research "
        "get_max_element_level get_max_element_level_bonus _on_wave_spawner_wave_finished",
    )
    scene += "\nclass Globals:\n"
    scene += "\tstatic func get_game_mode() -> GameMode.enm: return GameMode.enm.BUILD\n"
    scene += _body("singletons/globals.gd", "game_mode_is_random", static=True)
    scene += "\n" + player
    scene += "\nclass Constants:\n" + _body(
        "singletons/constants.gd",
        "TILE_SIZE MAX_ELEMENT_LEVEL_BASE TOMES_WARNING_THRESHOLD WAVE_LEVEL_AFTER_WHICH_TOME_WARNINGS_STOP",
        "const ",
    )
    scene += "\nclass Action:\n" + _body("actions/action.gd", "Field Type", "enum ")
    scene += "\tvar _data: Dictionary\n" + _body("actions/action.gd", "_init serialize")
    scene += _body(
        "actions/action.gd",
        "capture_balances emit_economy_action_executed emit_economy_action_rejected "
        "capture_tower_identity emit_tower_lifecycle_action_executed",
        "static func ",
    )
    for action, script in (
        ("ActionBuildTower", "action_build_tower"),
        ("ActionSellTower", "action_sell_tower"),
        ("ActionResearchElement", "action_research_element"),
    ):
        scene += f"\nclass {action}:\n" + _body(f"actions/{script}.gd", "make execute verify", "static func ")
    scene += "\nclass BuildTower:\n" + _body(
        "game_scene/build_tower.gd", "enough_resources_for_tower add_error_about_building_tower", "static func "
    )
    scene += "\nclass TowerStash extends Node:\n"
    scene += indent(declaration("player/tower_stash.gd", "signal changed"), "\t")
    scene += indent(declaration("player/tower_stash.gd", "var _tower_map"), "\t")
    scene += _body("player/tower_stash.gd", "add_towers spend_tower has_tower _get_player_id")
    scene += "\nclass Rarity:\n" + _body("enums/rarity.gd", "enm", "enum ")
    scene += "\nclass GameMode:\n" + _body("enums/game_mode.gd", "enm", "enum ")
    scene += _body("enums/game_mode.gd", "_sell_ratio_map", "static var ")
    scene += _body("enums/game_mode.gd", "get_sell_ratio", "static func ")

    with (ROOT / "data/tower_properties.csv").open(encoding="utf-8", newline="") as csv_file:
        towers = {row["id"]: row for row in csv.DictReader(csv_file) if row["id"] in TOWERS}
    rarity = {"common": "COMMON", "uncommon": "UNCOMMON"}
    scene += "\nclass TowerProperties:\n"
    scene += _body("singletons/properties/tower_properties.gd", "CsvProperty", "enum ")
    scene += "\tconst ROWS = {\n"
    for tower in sorted(set(TOWERS) - {"-1"}):
        row = towers[tower]
        scene += (
            f'\t\t{tower}: {{CsvProperty.COST: "{int(row["cost"])}", '
            f'CsvProperty.TIER: "{int(row["tier"])}", CsvProperty.FAMILY_ID: "{int(row["family id"])}", '
            f'CsvProperty.RARITY: Rarity.enm.{rarity[row["rarity"]]}}},\n'
        )
    scene += "\t}\n"
    scene += (
        "\tstatic func _get_property(tower_id: int, field: CsvProperty) -> String:\n"
        "\t\treturn ROWS[tower_id][field]\n\n"
        "\tstatic func get_rarity(tower_id: int) -> Rarity.enm:\n"
        "\t\treturn ROWS[tower_id][CsvProperty.RARITY]\n"
    )
    scene += _body(
        "singletons/properties/tower_properties.gd",
        "get_cost get_tier get_family get_sell_price get_food_cost get_tome_cost",
        static=True,
    )
    (project / "scenario.gd").write_text(scene, encoding="utf-8")


# Exact milestones and identity prevent a shorter legal trace from passing.
# Auxiliary events are checked in position and excluded from the economy model.
SCENARIO = (
    ("stash_changed", r"player_id=1 tower_id=1 count=1", None),
    ("stash_changed", r"player_id=1 tower_id=439 count=1", None),
    ("stash_changed", r"player_id=1 tower_id=277 count=1", None),
    ("tower_lifecycle_action_executed", LIFECYCLE.format(action_type=4, uid=1, tower=1), None),
    (EXECUTED, EXECUTED_FIELDS, (4, "1")),
    (REJECTED, REJECTED_FIELDS, (4, "439")),
    ("tower_lifecycle_action_executed", LIFECYCLE.format(action_type=4, uid=2, tower=277), None),
    (EXECUTED, EXECUTED_FIELDS, (4, "277")),
    ("tower_lifecycle_action_executed", LIFECYCLE.format(action_type=7, uid=1, tower=1), None),
    (EXECUTED, EXECUTED_FIELDS, (7, "1")),
    (INCOME, f"player_id=1 level=1 upkeep={BALANCE} interest={BALANCE} gold_centi={CHANGE}", None),
    (EXECUTED, EXECUTED_FIELDS, (17, "-1")),
)

CLAMP_SCENARIO = (
    ("stash_changed", r"player_id=1 tower_id=1 count=1", None),
    ("stash_changed", r"player_id=1 tower_id=439 count=1", None),
    ("tower_lifecycle_action_executed",
     r"player_id=1 action_type=4 tower_uid=1 tower_id=439 tier=2 family=1 level=0 preceding_uid=-1", None),
    (EXECUTED, f"{ACTION} gold_centi=(15000)->{BALANCE} tomes=(29)->{BALANCE} food={CHANGE}", (4, "439")),
    (CLAMPED, r"player_id=1 balance=gold_centi requested=-25 clamped=0", None),
    (REJECTED, f"{ACTION} gold_centi=(0) tomes=(29) food={BALANCE}", (4, "1")),
    (CLAMPED, r"player_id=1 balance=tomes requested=-1 clamped=0", None),
    (REJECTED, r"player_id=1 action_type=4 tower_id=1 prev_tower_id=-1 gold_centi=0 tomes=0 food=2", None),
    (CLAMPED, r"player_id=1 balance=gold_centi requested=99999925 clamped=99999900", None),
    (CLAMPED, r"player_id=1 balance=tomes requested=1000000 clamped=999999", None),
    ("tower_lifecycle_action_executed", LIFECYCLE.format(action_type=4, uid=2, tower=1), None),
    (EXECUTED, r"player_id=1 action_type=4 tower_id=1 prev_tower_id=-1 "
     r"gold_centi=99999900->99996900 tomes=999999->999999 food=2->4", None),
)


def _capture(lines, scenario):
    if len(lines) != len(scenario):
        raise ValueError(f"expected {len(scenario)} Economy recorder lines, got {len(lines)}")

    events = []
    for number, (line, (event, pattern, identity)) in enumerate(zip(lines, scenario), 1):
        match = re.fullmatch(f"{event} {pattern}", line)
        if not match:
            if event == CLAMPED:
                raise ValueError(f"line {number}: expected {event} {pattern}")
            raise ValueError(f"line {number}: expected complete {event}")
        if identity is not None and match.groups()[:3] != (str(identity[0]), identity[1], "-1"):
            raise ValueError(f"line {number}: unexpected economy action or tower identity")
        if identity is not None or event == INCOME:
            events.append((event, match.groups()))
    return events


def convert(lines: list[str]) -> list[str]:
    # The sale credits 15, the external bounty 20 and wave one pays 24.
    remainders = ((0, 0), (0, 0), (0, 0), (0, 500), (500, 900), (900, 900))
    return _project(_capture(lines, SCENARIO), remainders)


def convert_clamp(lines: list[str]) -> list[str]:
    # TLC replays the build and the rejection at the gold floor through
    # its silent gold debit. The model infers the debit from the observed
    # balance change, so the excess debit and the out-of-scale tome and
    # cap steps are checked against the exact production recorder lines.
    return _project(_capture(lines, CLAMP_SCENARIO), ((0, 0), (0, 0)))


def _project(events, remainders):
    # Gold uses the spec's 10 game gold per model gold, rounded down.
    # Tome balances preserve the 4-tome tower price. The model begins
    # 20 tomes below the game so the actor can afford real research.
    # Account for the fixed scale differences in wave awards (8 vs 2)
    # and first-level research (20 vs 2) across those observed actions.
    records = []
    tome_offset = 20
    for i, (event, values) in enumerate(events):
        level = upkeep = interest = 0
        if event == INCOME:
            level = 1
            upkeep, interest, gold_before, gold_after = map(int, values)
            if gold_after - gold_before != (upkeep + interest) * 100:
                raise ValueError("Wave payout differs from recorded upkeep and interest")
            upkeep //= 10
            interest //= 10
            tome_before = int(events[i - 1][1][6]) - tome_offset
            food_before = food_after = int(events[i - 1][1][8])
            tome_offset += 6
            tome_after = int(events[i + 1][1][5]) - tome_offset
            action_type, tower, previous = "0", "-1", "-1"
        else:
            action_type, tower, previous, *balances = values
            if event == REJECTED:
                gold_before, tome_before, food_before = map(int, balances)
                gold_after, tome_after, food_after = gold_before, tome_before, food_before
            else:
                gold_before, gold_after, tome_before, tome_after, food_before, food_after = map(int, balances)
            tome_before -= tome_offset
            if event == EXECUTED and action_type == "17":
                tome_offset -= 18
            tome_after -= tome_offset

        # TLC sees only whole units of ten gold. Guard the remainder
        # separately so a one-cent change cannot disappear in rounding.
        if (gold_before % 1000, gold_after % 1000) != remainders[i]:
            raise ValueError(f"Unexpected fractional model gold at record {i + 1}")
        records.append(
            f'[event |-> "{event}", player |-> TracePlayer, actionType |-> {action_type}, '
            f'kind |-> "{TOWERS[tower]}", prevKind |-> "{TOWERS[previous]}", '
            f'goldBefore |-> {gold_before // 1000}, goldAfter |-> {gold_after // 1000}, '
            f'tomesBefore |-> {tome_before}, tomesAfter |-> {tome_after}, '
            f'foodBefore |-> {food_before}, foodAfter |-> {food_after}, '
            f'level |-> {level}, upkeep |-> {upkeep}, interest |-> {interest}]'
        )
    return records


VARIANTS = {"clamp": (partial(prepare, driver="clamp"), convert_clamp)}
