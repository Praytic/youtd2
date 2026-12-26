"""Record and replay two-player wave lifecycles under Godot."""

from decimal import Decimal
from functools import partial
from pathlib import Path
import re
from textwrap import indent

from record_lockstep import HERE, ROOT, extract


# Keep production method bodies and traced values intact. Nested classes let
# the fixture supply the small Godot world those methods expect.
SOURCES = {
    "Constants": {
        "singletons/constants.gd": (
            "const BASE_ITEM_DROP_CHANCE", "const TIME_BETWEEN_WAVES", "const WAVE_COUNT_NEVERENDING",
            "const TOMES_WARNING_THRESHOLD", "const WAVE_LEVEL_AFTER_WHICH_TOME_WARNINGS_STOP",
        ),
    },
    "CreepSize": {
        "enums/creep_size.gd": (
            "enum enm", "static var _string_map", "static var _item_drop_roll_count",
            "static var _portal_damage_multiplier_map", "static var _gold_multiplier_map",
            "static var health_multiplier_map", "static func convert_to_string",
            "static func get_item_drop_roll_count",
            "static func get_gold_multiplier", "static func get_portal_damage_multiplier",
            "static func is_challenge",
        ),
    },
    "CreepCategory": {
        "enums/creep_category.gd": (
            "enum enm", "static var _string_map", "static func convert_to_string",
        ),
    },
    **{
        name: {f"enums/{filename}.gd": ("enum enm",)}
        for name, filename in (("Difficulty", "difficulty"), ("ArmorType", "armor_type"),
                               ("GameMode", "game_mode"))
    },
    "ManualTimer": {
        "game_scene/manual_timer.gd": (
            "signal timeout", "var time_left", "@export var wait_time", "@export var one_shot",
            "var _stopped", "var paused", "func set_wait_time", "func get_wait_time",
            "func set_one_shot", "func is_one_shot", "func set_paused", "func is_paused",
            "func start", "func stop", "func update", "func is_stopped", "func get_time_left",
        ),
    },
    "Team": {
        "player/team.gd": (
            "signal started_first_wave", "signal game_lose", "signal game_win",
            "signal level_changed", "const PORTAL_DAMAGE_SFX_COOLDOWN",
            "const START_WAVE_ACTION_COOLDOWN", "var _id", "var _lives", "var _level",
            "var _player_list", "var _finished_the_game", "var _player_defined_autospawn_time",
            "@export var _next_wave_timer", "@export var _portal_damage_sound_cooldown_timer",
            "@export var _start_wave_action_cooldown_timer", "func get_players",
            "func get_wave_is_in_progress", "func finished_the_game", "func start_first_wave",
            "func start_next_wave", "func add_player", "func get_lives_percent", "func modify_lives",
            "func get_level", "func is_local", "func set_autospawn_time",
            "func play_portal_damage_sfx", "func _start_wave", "func _emit_local_game_outcome_observed",
            "func _do_game_win", "func _do_game_lose", "func _start_timer_before_next_wave",
            "func _get_extreme_autospawn_time", "func _get_bonus_wave_autospawn_time",
            "func _on_next_wave_timer_timeout", "func _on_player_wave_spawned",
            "func _on_player_wave_finished",
        ),
    },
    "Player": {
        "player/player.gd": (
            "signal wave_finished", "signal wave_spawned", "signal game_lose", "signal generated_waves",
            "const MAX_GOLD", "const INTEREST_GAIN_MAX", "const MAX_KNOWLEDGE_TOMES",
            "const KNOWLEDGE_TOMES_INCOME", "const INITIAL_GOLD", "const INITIAL_TOMES",
            "var _team", "var _income_rate", "var _interest_rate", "var _gold_centi",
            "var _gold_farmed_centi", "var _tomes", "var _id", "var _builder", "var _is_dropped",
            "func get_id", "func get_team", "func generate_waves", "func start_wave",
            "func wave_is_in_progress", "func wave_is_finished", "func give_gold", "func add_gold",
            "func add_tomes", "func get_tomes", "func _set_gold_centi", "func _set_tomes",
            "func emit_game_lose_signal", "func _on_wave_spawner_wave_finished",
            "func _on_wave_spawner_wave_spawned",
        ),
    },
    "WaveSpawner": {
        "creeps/wave_spawner.gd": (
            "signal wave_spawned", "signal wave_finished", "var _wave_list", "var _current_wave",
            "var _player", "@export var _creep_spawner", "func get_wave", "func set_player",
            "func generate_waves", "func start_wave", "func wave_is_finished",
            "func _generate_waves_for_level_range", "func _on_creep_spawner_all_creeps_spawned",
            "func _on_wave_finished",
        ),
    },
    "CreepSpawner": {
        "creeps/creep_spawner.gd": (
            "signal all_creeps_spawned", "const _creep_delay_map", "var _player", "var _ground_path",
            "var _air_path", "var _current_wave", "var _creep_index", "@export var _timer_between_creeps",
            "func set_player", "func start_spawning_wave", "func _spawn_next_creep",
            "func _get_player_id", "func _get_creep_path", "func _on_spawn_timer_timeout",
            "func _on_game_lose", "static func get_creep_health", "static func get_creep_delay",
        ),
    },
    "Wave": {
        "creeps/wave.gd": (
            "enum State", "signal finished", "var _alive_creep_list", "var _level", "var _race",
            "var _armor_type", "var state", "var _specials", "var _base_hp", "var _base_armor",
            "var _creep_combination", "var _creep_size", "func _on_creep_tree_exited",
            "func get_creep_race", "func get_creep_size", "func get_creep_combination",
            "func get_creep_count", "func get_armor_type", "func get_level", "func get_specials",
            "func get_base_hp", "func get_base_armor", "func add_alive_creep",
            "static func get_scene_name_for_creep_type",
        ),
    },
    "Unit": {
        "unit/unit.gd": (
            "signal kill", "signal death", "signal health_changed", "signal mana_changed", "var _base_health",
            "var _health", "var _lowest_health", "var _kill_count", "var _player",
            "var _uid", "var _base_armor", "var _mana", "func get_uid", "func get_mana",
            "func get_base_armor", "func set_base_armor", "func subtract_mana", "func set_mana",
            "func get_player", "func remove_from_game", "func _killed_by_unit", "func _accept_kill",
            "func _get_bounty_for_target", "func get_damage_done", "func set_health",
            "func set_base_health", "func get_base_health", "func get_overall_health",
        ),
    },
    "Creep": {
        "creeps/creep.gd": (
            "signal moved", "var _path", "var _size", "var _category", "var _armor_type",
            "var _current_path_index", "var _spawn_level", "var _portal_damage_multiplier",
            "func set_properties", "func get_damage_to_portal", "func _move",
            "func _deal_damage_to_portal", "func get_base_bounty_value",
            "func get_size_including_challenge_sizes", "func get_spawn_level", "func get_size",
            "func get_category", "func get_move_path", "func get_armor_type", "func set_portal_damage_multiplier",
        ),
    },
    "CreepCorpse": {"creeps/creep_corpse.gd": ("var _creep_uid", "func get_creep_uid")},
    "CreepNecromancer": {
        "creeps/special_buffs/creep_necromancer.gd": (
            "const RAISE_DELAY", "const RAISE_MANA_COST", "func necromancer_aura_bt_on_death",
        ),
    },
}


def prepare(project: Path, *, scenario="victory"):
    script = (HERE / "smoke/waves.gd.in").read_text()
    script = script.replace("@scenario@", scenario)
    for name, source_methods in SOURCES.items():
        sections = []
        for path, declarations in source_methods.items():
            source = (ROOT / "src" / path).read_text()
            sections.extend(extract(source, declaration) for declaration in declarations)
        script = script.replace(f"\t@{name}@", indent("\n".join(sections), "\t"))
    (project / "scenario.gd").write_text(script)


PLAYERS = {1, 2}
WAVE_COUNT = 2
CREEPS_PER_WAVE = 2
INIT_LIVES = 2
RAW_INIT_LIVES = Decimal(100)
WAVE_STATES = {1: '"Spawning"', 2: '"Spawned"', 3: '"Finished"'}
INTEGER = r"(0|[1-9][0-9]{0,8})"
DECIMAL = r"(-?(?:0|[1-9][0-9]{0,8})(?:\.[0-9]{1,15})?)"
SCHEMAS = {
    "wave_started": rf"player_id={INTEGER} level={INTEGER} source=(first|timer) dropped=false",
    "creep_spawned": (
        rf"player_id={INTEGER} level={INTEGER} creep_index={INTEGER} creep_count={INTEGER}"
    ),
    "creep_spawn_failed": (
        rf"player_id={INTEGER} level={INTEGER} creep_index={INTEGER} creep_count={INTEGER}"
    ),
    "lives_changed": rf"amount={DECIMAL} lives={DECIMAL}->{DECIMAL} finished=(true|false)",
    "creep_leaked": rf"player_id={INTEGER} level={INTEGER} damage_to_portal={DECIMAL} lives_after={DECIMAL}",
    "creep_killed": rf"player_id={INTEGER} level={INTEGER} bounty={INTEGER} lives_after={DECIMAL}",
    "wave_income_paid": (
        rf"player_id={INTEGER} level={INTEGER} upkeep={INTEGER} interest={INTEGER} "
        rf"gold_centi={INTEGER}->{INTEGER}"
    ),
    "game_won": rf"level={INTEGER} lives={DECIMAL} finished_before=false",
    "game_lost": rf"level={INTEGER} lives={DECIMAL} finished_before=false",
    "creep_removed": rf"level={INTEGER} alive_count={INTEGER} wave_state={INTEGER}",
    "child_creep_created": rf"player_id={INTEGER} level={INTEGER} kind=necromancer",
}


def _record(event, player, level, **values):
    fields = {
        "event": f'"{event}"', "player": ("PlayerOne" if player == 1 else "PlayerTwo"), "level": level,
        "source": '""', "dropped": "FALSE", "creepIndex": 0, "creepCount": 0,
        "registered": "TRUE", "spawnChild": "FALSE", "aliveAfter": 0,
        "waveStateAfter": '"Pending"', "livesAfter": 0,
    }
    fields.update(values)
    return "[" + ", ".join(f"{key} |-> {value}" for key, value in fields.items()) + "]"


def convert(lines: list[str], *, scenario="victory") -> list[str]:
    """Merge the recorder's synchronous removal clusters for WavesTrace.

    Curve damage stays exact in the log checks and each non-final leak
    becomes one spec life. The final leak drains the remaining spec lives.
    """
    records = []
    spawned = {}
    removed = {}
    final_spawn_order = []
    level = 0
    lives = INIT_LIVES
    raw_lives = RAW_INIT_LIVES
    won = False
    lost = False
    failed = False
    child_killed = False
    position = 0

    def peek():
        return lines[position].partition(" ")[0] if position < len(lines) else None

    def take(event):
        nonlocal position
        pattern = f"{event} {SCHEMAS[event]}"
        match = re.fullmatch(pattern, lines[position]) if position < len(lines) else None
        if match is None:
            raise ValueError(f"Waves line {position + 1}: expected {event}")
        position += 1
        return match.groups()

    def require(condition, message):
        if not condition:
            raise ValueError(f"Waves line {position}: {message}")

    def wave_cleared(wave_level):
        return all(removed.get((player, wave_level)) == CREEPS_PER_WAVE for player in PLAYERS)

    while position < len(lines):
        event = peek()
        require(not (won or lost), "unexpected event after game outcome")
        if event == "wave_started":
            player_text, level_text, source = take(event)
            player, event_level = int(player_text), int(level_text)
            key = (player, event_level)
            require(player in PLAYERS and 1 <= event_level <= WAVE_COUNT, "unknown player or wave")
            require(event_level in (level, level + 1) and key not in spawned, "out-of-order wave start")
            if event_level != level:
                require(level == 0 or wave_cleared(level), "next wave started before the previous clear")
                level = event_level
            require(source == ("first" if level == 1 else "timer"), "unexpected wave start source")
            spawned[key] = 0
            removed[key] = 0
            records.append(_record(event, player, level, source=f'"{source}"'))
            continue

        if event == "creep_spawned":
            player, event_level, index, count = map(int, take(event))
            key = (player, event_level)
            require(
                event_level == level and spawned.get(key) == index < count == CREEPS_PER_WAVE,
                "spawn index or wave composition mismatch",
            )
            spawned[key] += 1
            if level == WAVE_COUNT:
                final_spawn_order.append(player)
            records.append(_record(event, player, level, creepIndex=index, creepCount=count))
            continue

        if event == "creep_spawn_failed":
            player, event_level, index, count = map(int, take(event))
            require(
                scenario == "failed" and not failed and (player, event_level, index) == (1, 1, 1)
                and level == event_level and spawned.get((player, level)) == index
                and count == CREEPS_PER_WAVE,
                "unexpected failed spawn position or wave composition",
            )
            failed = True
            records.append(_record(event, player, level, creepIndex=index, creepCount=count))
            continue

        if event == "game_lost":
            loss_level, zero_lives = take(event)
            require(
                scenario == "loss" and level == int(loss_level) == WAVE_COUNT
                and Decimal(zero_lives) == 0 and lives == INIT_LIVES - 1
                and spawned.get((1, level)) == CREEPS_PER_WAVE and spawned.get((2, level)) == 1
                and all(removed[(player, level)] == 0 for player in PLAYERS),
                "unexpected final-wave loss or spawn progress",
            )
            # Loss clears the world synchronously, in insertion order, before
            # Creep emits the leak. Only the last removal per owner survives
            # in the replay record. Check the rest of the cascade here.
            remaining = {player: spawned[(player, level)] for player in PLAYERS}
            post_cascade = {}
            for player in final_spawn_order:
                removed_level, alive_after, state = map(int, take("creep_removed"))
                remaining[player] -= 1
                expected_state = 1 if spawned[(player, level)] < CREEPS_PER_WAVE else (
                    2 if remaining[player] else 3
                )
                require(
                    removed_level == level and alive_after == remaining[player] and state == expected_state,
                    "invalid removal in loss cascade",
                )
                post_cascade[player] = (alive_after, state)
            amount_text, before_text, after_text, finished = take("lives_changed")
            amount, before, after = map(Decimal, (amount_text, before_text, after_text))
            player_text, leak_level, damage_text, life_text = take("creep_leaked")
            player = int(player_text)
            require(
                player == 1 and int(leak_level) == level and Decimal(damage_text) == -amount == RAW_INIT_LIVES
                and before == raw_lives and max(0, before + amount) == after == Decimal(life_text) == 0
                and finished == "true",
                "inconsistent fatal leak or lives transition",
            )
            alive_after, state = post_cascade[player]
            records.append(
                _record("creep_leaked", player, level, aliveAfter=alive_after,
                        waveStateAfter=WAVE_STATES[state], livesAfter=0)
            )
            lost = True
            continue

        leak = event == "lives_changed"
        if leak:
            amount_text, before_text, after_text, finished = take(event)
            amount, before, after = map(Decimal, (amount_text, before_text, after_text))
            require(
                lives == INIT_LIVES and level == 1 and 0 < after < before == raw_lives and
                before + amount == after and finished == "false",
                "inconsistent portal damage or lives transition",
            )
            raw_lives, lives = after, lives - 1
        event = "creep_leaked" if leak else "creep_killed"
        player_text, level_text, damage_or_bounty, life_text = take(event)
        player, event_level = int(player_text), int(level_text)
        key = (player, event_level)
        require(event_level == level and key in removed, "removal without a wave start")
        require(
            all(spawned.get((owner, level)) == CREEPS_PER_WAVE for owner in PLAYERS)
            and removed[key] < CREEPS_PER_WAVE,
            "removal without a live spawned creep",
        )
        require(Decimal(life_text) == raw_lives, "removal lives disagree with the team")
        if leak:
            require(Decimal(damage_or_bounty) == -amount, "leak damage disagrees with the lives change")
        removed[key] += 1
        finished = removed[key] == CREEPS_PER_WAVE
        if finished:
            owner, income_level, upkeep, interest, before, after = map(int, take("wave_income_paid"))
            require(
                (owner, income_level) == key and after - before == 100 * (upkeep + interest),
                "inconsistent wave income",
            )
            if level == WAVE_COUNT and wave_cleared(level):
                win_level, win_lives = take("game_won")
                require(int(win_level) == level and Decimal(win_lives) == raw_lives, "invalid victory")
                won = True

        removed_level, alive_after, state = map(int, take("creep_removed"))
        require(removed_level == level and state in (2, 3), "invalid wave removal state")
        # Use the recorded count and state in the replay. TLC verifies that
        # they agree with the Wave transition.
        spawned_child = peek() == "child_creep_created"
        if spawned_child:
            child_owner, child_level = map(int, take("child_creep_created"))
            require(
                scenario == "child" and not child_killed and not leak and not finished
                and (child_owner, child_level) == key == (2, 1),
                "child creation did not follow the registered parent kill",
            )
        records.append(
            _record(event, player, level, aliveAfter=alive_after, waveStateAfter=WAVE_STATES[state],
                    livesAfter=lives, spawnChild="TRUE" if spawned_child else "FALSE")
        )
        if spawned_child:
            child_owner, child_level, _, child_lives = take("creep_killed")
            require(
                (int(child_owner), int(child_level)) == key and Decimal(child_lives) == raw_lives
                and peek() != "creep_removed",
                "expected an unregistered child kill with no wave removal",
            )
            records.append(_record("creep_killed", player, level, registered="FALSE", livesAfter=lives))
            child_killed = True

    if scenario == "failed":
        require(
            failed and level == 1 and spawned == {(1, 1): 1, (2, 1): CREEPS_PER_WAVE},
            "trace ended without the stalled spawn and the other player's completed spawn",
        )
    elif scenario == "loss":
        require(lost, "trace ended without the fatal leak and loss cascade")
    else:
        require(won and lives == INIT_LIVES - 1, "trace ended without the leak and final-wave victory")
        if scenario == "child":
            require(child_killed, "trace ended without a child creation and unregistered kill")
    return records


VARIANTS = {
    scenario: (partial(prepare, scenario=scenario), partial(convert, scenario=scenario))
    for scenario in ("child", "failed", "loss")
}
EXPECTED_ERRORS = {"failed": ("Could not find a scene for creep size [3] and race [3].",)}
