"""Exercise tower lifecycle, aura application, buff accounting and purge in Godot."""

from pathlib import Path
import re

from record_lockstep import HERE, ROOT, extract


def prepare(project: Path) -> None:
    script = (HERE / "smoke/towers.gd.in").read_text()
    script += _methods("game_scene/game_client.gd", "_do_tick _update_state")
    for declaration, source, names in (
        ("class Unit extends Node:", "unit/unit.gd",
         "get_uid get_level remove_from_game purge_buff _add_buff_internal "
         "_remove_buff_internal _apply_modifier get_buff_of_type change_modifier_level"),
        ("class BuffType extends Node:", "buffs/buff_type.gd",
         "_init _apply_internal apply_custom_timed apply apply_to_unit_permanent "
         "disable_stacking_behavior _capture_active_buff _stacking_result "
         "_active_was_replaced _new_buff_result _emit_buff_applied _do_stacking_behavior "
         "get_is_owned_by_tower get_tower_family get_tower_tier get_unique_name "
         "add_event_handler add_event_on_cleanup add_event_on_damage set_buff_icon set_buff_tooltip"),
        ("class Buff extends Node:", "buffs/buff.gd",
         "_ready get_is_owned_by_tower get_tower_family get_tower_tier refresh_duration "
         "remove_buff purge_buff _emit_buff_removed _add_event_handler _add_periodic_event "
         "_call_event_handler_list _make_buff_event _refresh_by_new_buff _remove_as_aura "
         "_emit_refresh_event _upgrade_by_new_buff _can_call_event_handlers "
         "_change_giver_of_aura_effect _on_timer_timeout _on_target_death "
         "_on_target_tree_exited _on_caster_tree_exited _on_buff_type_tree_exited "
         "_on_target_kill _on_target_level_changed _on_target_attack _on_target_attacked "
         "_on_target_dealt_damage _on_target_damaged _on_target_spell_casted "
         "_on_target_spell_targeted _on_periodic_event_timer_timeout is_friendly "
         "set_remaining_duration is_purgable set_is_purgable get_modifier set_level "
         "get_level get_buff_type_name get_caster"),
        ("class Aura extends Node2D:", "buffs/aura.gd",
         "_ready get_level _remove_aura_effect_from_units _remove_invalid_targets "
         "_change_buff_level_to_this_aura_level _emit_aura_target_trace _emit_aura_tick_trace "
         "_on_manual_timer_timeout _on_tree_exited _on_caster_level_changed"),
        ("class ManualTimer extends Node:", "game_scene/manual_timer.gd",
         "_ready set_wait_time get_wait_time is_one_shot set_one_shot set_autostart "
         "has_autostart is_paused set_paused start update get_time_left get_uid"),
        ("class Modifier:", "buffs/modifier.gd", "add_modification get_modification_list"),
        ("class Event:", "towers/event.gd", "_init get_target"),
        ("class Action:", "actions/action.gd",
         "capture_balances emit_economy_action_executed emit_economy_action_rejected "
         "capture_tower_identity emit_tower_lifecycle_action_executed"),
        ("class ActionBuildTower:", "actions/action_build_tower.gd", "execute verify"),
        ("class ActionSellTower:", "actions/action_sell_tower.gd", "execute verify"),
    ):
        content = (ROOT / "src" / source).read_text()
        declarations = {
            "Unit": "enum BodyPart",
            "BuffType": "var _unique_name",
            "Buff": "var _caster",
            "Aura": "var _aura_range",
            "ManualTimer": "signal timeout",
            "Modifier": "var _modification_list",
            "Event": "enum Type",
            "Action": "enum Field",
        }
        class_name = declaration.split()[1].rstrip(":")
        if class_name == "Action":
            body = "".join(re.search(rf"^enum {name} \{{.*?^\}}", content, re.M | re.S)[0] + "\n"
                           for name in ("Field", "Type"))
        elif class_name == "ManualTimer":
            body = _between(content, "signal timeout", "func _ready")
        elif class_name == "BuffType":
            body = _between(content, "class SpecialEffect", "func _init")
        elif class_name in {"Buff", "Aura"}:
            body = _between(content, declarations[class_name], "func _ready")
        elif class_name == "Event":
            body = _between(content, "enum Type", "func _init")
        elif class_name in declarations:
            body = _between(content, "enum BodyPart", "const REGEN_PERIOD") if class_name == "Unit" else extract(content, declarations[class_name])
        else:
            body = ""
        stubs = (HERE / f"smoke/towers_{class_name.lower()}.gd.in")
        if stubs.is_file():
            body += stubs.read_text()
        body += _methods(source, names, static=class_name.startswith("Action"))
        script += "\n" + declaration + "\n" + "".join(
            "\t" + line + "\n" if line.strip() else "\n" for line in body.splitlines()
        )
    (project / "scenario.gd").write_text(script)
    (project / "tower_utils.gd").write_text((HERE / "smoke/towers_utils.gd.in").read_text())
    with (project / "project.godot").open("a") as config:
        config.write('Utils="*res://tower_utils.gd"\n')


def _between(source: str, start: str, end: str) -> str:
    return source[source.index("\n" + start) + 1:source.index("\n" + end)].rstrip() + "\n"


def _methods(source: str, names: str, *, static: bool = False) -> str:
    content = (ROOT / "src" / source).read_text()
    prefix = "static func " if static else "func "
    return "\n" + "\n".join(extract(content, prefix + name) for name in names.split())


_FIELDS = {
    "parasite": "tier sec nature strikes seen",
    "tower_lifecycle_action_executed": (
        "player_id action_type tower_uid tower_id tier family level preceding_uid"
    ),
    "economy_action_executed": "player_id action_type tower_id prev_tower_id gold_centi tomes food",
    "unit_buff_added": "target_uid buff_type buff_list_size buff_map_size",
    "unit_buff_removed": "target_uid buff_type buff_list_size buff_map_size",
    "buff_applied": "caster_uid target_uid buff_type level time result",
    "buff_removed": "buff_type target_uid caster_uid cause cleanup_done_before",
    "buff_purge_selected": "target_uid friendly buff_count selected_index buff_type",
    "aura_target_resolved": "caster_uid target_uid buff_type takeover_kind target_appended",
    "aura_tick_completed": "caster_uid buff_type level tier family in_range_count target_count",
    "tick_executed": "tick action_count actions paused",
    "checksum_sent": "tick checksum",
}


class _Trace:
    def __init__(self, lines: list[str]):
        self.lines = iter(lines)
        self.index = 0

    def take(self, event: str, **expected: object) -> dict[str, str]:
        self.index += 1
        line = next(self.lines, "")
        parts = line.split(" ")
        fields = _FIELDS[event].split()
        if parts[0] != event or len(parts) != len(fields) + 1:
            raise ValueError(f"Towers line {self.index} expected {event}, got {line!r}")
        result = {}
        for field, token in zip(fields, parts[1:]):
            prefix = field + "="
            if not token.startswith(prefix) or len(token) == len(prefix):
                raise ValueError(f"Towers line {self.index} expected field {field}")
            result[field] = token[len(prefix):]
        for field, value in expected.items():
            if result[field] != str(value):
                raise ValueError(f"Towers line {self.index} expected {field}={value}")
        return result

    def finish(self) -> None:
        extra = next(self.lines, None)
        if extra is not None:
            raise ValueError(f"Towers line {self.index + 1} unexpected event {extra!r}")


def _number(event: dict[str, str], field: str, *, negative: bool = False) -> int:
    value = event[field]
    if not re.fullmatch(r"-?(?:0|[1-9][0-9]*)" if negative else r"0|[1-9][0-9]*", value):
        raise ValueError(f"Invalid Towers integer {field}={value!r}")
    return int(value)


def _record(event: str, tick: int, phase: str, **fields: object) -> str:
    values = dict(
        event=event, tick=tick, phase=phase, family=0, id=0, buffType="buff1", level=0, tier=0,
        caster="slot", duration=0, result="", listSize=0, mapSize=0, towerTierAfter=0,
        trackedAfter=False,
    )
    values.update(fields)
    return "[" + ", ".join(
        f"{key} |-> {str(value).upper() if isinstance(value, bool) else _literal(value)}"
        for key, value in values.items()
    ) + "]"


def _literal(value: object) -> str:
    return f'"{value}"' if isinstance(value, str) else str(value)


def _sizes(event: dict[str, str]) -> dict[str, int]:
    return {"listSize": _number(event, "buff_list_size"), "mapSize": _number(event, "buff_map_size")}


def convert(lines: list[str]) -> list[str]:
    """Merge this fixture's recorder cascades into the TowersTrace vocabulary."""
    trace = _Trace(lines)
    build = trace.take(
        "tower_lifecycle_action_executed", player_id=1, action_type=4, tower_uid=1,
        tower_id=1, level=1, preceding_uid=-1,
    )
    family = _number(build, "family")
    tier = _number(build, "tier")
    trace.take(
        "economy_action_executed", player_id=1, action_type=4, tower_id=1, prev_tower_id=-1,
        gold_centi="10000->7500", tomes="0->0", food="0->1",
    )
    records = [_record("tower_built", 0, "Action", family=family, towerTierAfter=tier)]

    # Identical stacking-disabled instances share a recorder type. The fixture
    # assigns IDs in creation order and directly removes the first instance.
    for instance in (1, 2):
        added = trace.take("unit_buff_added", target_uid=3, buff_type="-duplicate")
        trace.take("buff_applied", caster_uid=2, target_uid=3, buff_type="-duplicate",
                   level=1, time=-1, result="created")
        records.append(_record("dup_added", 0, "Action", id=instance, **_sizes(added)))
    trace.take("buff_removed", buff_type="-duplicate", target_uid=3, caster_uid=2,
               cause="direct", cleanup_done_before="false")
    removed = trace.take("unit_buff_removed", target_uid=3, buff_type="-duplicate")
    records.append(_record("dup_removed", 0, "Action", id=1, **_sizes(removed)))
    trace.take("tick_executed", tick=0, action_count=1, actions="0:1:4", paused="false")
    checksum = trace.take("checksum_sent", tick=0)["checksum"]
    if not re.fullmatch(r"[0-9a-f]{32}", checksum):
        raise ValueError("Invalid Towers tick checksum")

    trace.take("unit_buff_added", target_uid=3, buff_type="-aura", buff_list_size=2, buff_map_size=1)
    aura = trace.take("buff_applied", caster_uid=1, target_uid=3, buff_type="-aura",
                     time=-1, result="created")
    decision = trace.take(
        "aura_target_resolved", caster_uid=1, target_uid=3, buff_type="-aura",
        takeover_kind="create", target_appended="true",
    )
    completion = trace.take(
        "aura_tick_completed", caster_uid=1, buff_type="-aura", level=aura["level"],
        tier=tier, family=family, in_range_count=1, target_count="0->1",
    )
    records.append(_record(
        "aura_resolved", 0, "Timers", family=_number(completion, "family"), buffType="aura",
        level=_number(completion, "level"), tier=_number(completion, "tier"),
        result="create", trackedAfter=decision["target_appended"] == "true",
    ))
    # The aura timer completion is the observable boundary of this fixture's
    # timer phase. Timed debuffs only enter the tree in the projectile phase.
    records.append(_record("timer_tick", 0, "Timers"))

    for buff_name, buff_type, caster_uid, caster, caster_tier, caster_family in (
        ("-slow", "buff1", 1, "slot", tier, family),
        ("-poison", "buff2", 2, "ext", 1, 1),
    ):
        added = trace.take("unit_buff_added", target_uid=3, buff_type=buff_name)
        applied = trace.take("buff_applied", caster_uid=caster_uid, target_uid=3,
                             buff_type=buff_name, result="created")
        records.append(_record(
            "buff_applied", 0, "Projectiles", family=caster_family, buffType=buff_type,
            level=_number(applied, "level"), tier=caster_tier, caster=caster,
            duration=_number(applied, "time", negative=True), result=applied["result"],
            **_sizes(added),
        ))

    for buff_count, map_size, buff_name, buff_type, caster_uid in (
        (4, 2, "-slow", "buff1", 1),
        (3, 1, "-poison", "buff2", 2),
    ):
        trace.take("buff_purge_selected", target_uid=3, friendly="false", buff_count=buff_count,
                   selected_index=2, buff_type=buff_name)
        trace.take("buff_removed", buff_type=buff_name, target_uid=3, caster_uid=caster_uid,
                   cause="purge", cleanup_done_before="false")
        trace.take("unit_buff_removed", target_uid=3, buff_type=buff_name,
                   buff_list_size=buff_count - 1, buff_map_size=map_size)
        records.append(_record("buff_purged", 0, "Projectiles", buffType=buff_type))

    # ActionSellTower removes the caster before emitting its lifecycle event.
    trace.take("buff_removed", buff_type="-aura", target_uid=3, caster_uid=1,
               cause="caster_tree_exit", cleanup_done_before="false")
    trace.take("unit_buff_removed", target_uid=3, buff_type="-aura", buff_list_size=1, buff_map_size=0)
    trace.take(
        "tower_lifecycle_action_executed", player_id=1, action_type=7, tower_uid=1,
        tower_id=1, tier=tier, family=family, level=1, preceding_uid=-1,
    )
    trace.take(
        "economy_action_executed", player_id=1, action_type=7, tower_id=1, prev_tower_id=-1,
        gold_centi="7500->9500", tomes="0->0", food="1->0",
    )
    trace.take("tick_executed", tick=1, action_count=1, actions="0:1:7", paused="false")
    trace.finish()
    records.append(_record("tower_sold", 1, "Action", towerTierAfter=0))
    return records
