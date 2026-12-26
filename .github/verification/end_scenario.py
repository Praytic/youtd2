"""Exercise END-01 in a disposable Godot project and check raw outcomes."""

import argparse
from dataclasses import dataclass
from decimal import Decimal, InvalidOperation
from functools import partial
import json
from math import isclose
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
from textwrap import indent

from record_lockstep import HERE, ROOT, check_errors, extract, prepare_project
import waves_scenario


GUARD = "if out_of_lives && !_finished_the_game:"
OUTCOME = "local_game_outcome_observed"
SCENARIO_COMPLETE = "END_SCENARIO_COMPLETE"
SNAPSHOT_PREFIX = "END_SNAPSHOT "
TICKS_PER_SECOND = 30


class EvidenceError(ValueError):
    """Required fixture evidence is missing or inconsistent."""


class DuplicateOutcome(ValueError):
    """The same local team received a second outcome."""

    def __init__(self, first, second):
        self.first = first
        self.second = second
        super().__init__(
            f"raw line {second.line}: second local outcome "
            f"{second.fields.get('outcome')} after {first.fields.get('outcome')} "
            f"on line {first.line}: {second.raw}"
        )


@dataclass(frozen=True)
class Event:
    line: int
    name: str
    fields: dict[str, str]
    raw: str


def replace_once(script, old, new):
    if script.count(old) != 1:
        raise ValueError(f"Expected one fixture hook {old!r}")
    return script.replace(old, new, 1)


def prepare(project, *, case, mutant=False):
    prepare_project(project)
    waves_scenario.prepare(project)
    scenario = project / "scenario.gd"
    waves = scenario.read_text()
    waves = replace_once(
        waves,
        "static func get_local_player() -> Player: return null",
        "static var local_player: Player\n"
        "\tstatic func get_local_player() -> Player: return local_player\n"
        "\tstatic func get_player_list() -> Array[Player]: return [local_player]",
    )
    waves = replace_once(
        waves,
        'push_error("Unexpected local team in wave fixture")',
        "pass # Match progression does not need persistent game settings.",
    )
    waves = replace_once(
        waves,
        "parent.add_child(effects_timer)",
        'parent.add_child(effects_timer)\n\t\teffects_timer.add_to_group("manual_timers")',
    )
    waves = replace_once(
        waves,
        "class Utils:",
        "class Tower extends Node: pass\n\nclass Utils:",
    )
    waves = replace_once(
        waves,
        "static func get_max_level()",
        "static func sort_objects_for_multiplayer(_objects: Array): pass\n"
        "\tstatic func get_tower_list() -> Array[Tower]: return []\n"
        "\tstatic func get_max_level()",
    )
    waves = replace_once(
        waves,
        "class Creep extends Unit:",
        "class Creep extends Unit:\n"
        "\t# Only the production movement and portal behavior needs a world here.\n"
        "\tfunc update(delta: float): _move(delta)",
    )
    if mutant:
        waves = replace_once(waves, GUARD, "if out_of_lives:")
    (project / "waves.gd").write_text(waves)

    def load(path):
        return (ROOT / "src" / path).read_text()

    client = load("game_scene/game_client.gd")
    action = load("actions/action.gd")
    host = load("game_scene/game_host.gd")
    game_time = load("game_scene/game_time.gd").partition("\n")[2]
    client_members = (
        "const TICKS_PER_SECOND", "const TICKS_BEFORE_STOP_AFTER_WIN",
        "const CHECKSUM_PERIOD_TICKS", "var _tick_delta", "var _turn_length",
        "var _current_tick", "var _timeslot_map", "var _paused_by_host",
        "var _ticks_after_game_over", "var _simulation_is_stopped", "func _do_tick",
        "func _game_is_stopped_by_game_over", "func _all_teams_finished",
        "func _any_team_won", "func _count_tick_after_game_over",
        "func _emit_simulation_stopped", "func _update_state",
    )
    sections = {
        "Action": "".join(extract(action, key) for key in ("enum Field", "enum Type")),
        "GameHost": extract(host, "const MULTIPLAYER_TURN_LENGTH"),
        "GameTime": game_time,
        "GameClient": "".join(extract(client, key) for key in client_members),
    }
    script = (HERE / "smoke/end.gd.in").read_text().replace("@case@", case)
    for name, body in sections.items():
        script = replace_once(script, f"\t@{name}@", indent(body.strip("\n"), "\t"))
    scenario.write_text(script)


def read_events(lines):
    """Read source line numbers and raw events before applying any family schema."""
    events = []
    for number, raw in enumerate(lines, 1):
        name, _, fields = raw.partition(" ")
        if name:
            events.append(Event(number, name, dict(re.findall(r"(\w+)=([^ ]*)", fields)), raw))
    return events


def require(condition, message):
    if not condition:
        raise EvidenceError(message)


def local_outcome(events, expected):
    seen = None
    for event in events:
        if event.name != OUTCOME:
            continue
        who = (event.fields.get("player_id"), event.fields.get("team_id"))
        require(who == ("1", "1"), f"raw line {event.line}: unexpected local player or team")
        require(event.fields.get("neverending") == "false"
                and event.fields.get("finished") == "true",
                f"raw line {event.line}: expected a finalized finite result")
        if seen is not None:
            raise DuplicateOutcome(seen, event)
        seen = event
    require(seen is not None, "missing local outcome")
    require(seen.fields.get("outcome") == expected,
            f"raw line {seen.line}: expected local outcome {expected}: {seen.raw}")
    return seen


def only(events, name):
    matches = [event for event in events if event.name == name]
    require(len(matches) == 1, f"expected one {name} event, found {len(matches)}")
    return matches[0]


def check_leak(events, outcome, case):
    leak = only(events, "creep_leaked")
    require(leak.fields.get("player_id") == "1" and leak.fields.get("level") == "1",
            f"raw line {leak.line}: expected the player's earlier creep to leak")
    lives = Decimal(leak.fields["lives_after"])
    damage = Decimal(leak.fields["damage_to_portal"])
    require(damage > 0 and lives == 0, f"raw line {leak.line}: leak was not lethal")

    changes = [event for event in events if event.name == "lives_changed"]
    require(len(changes) == 2, "expected one lives setup and one portal damage event")
    setup, lethal = changes
    before, after = map(Decimal, lethal.fields["lives"].split("->"))
    require(lethal.line < leak.line and 0 < before <= damage and after == lives
            and Decimal(lethal.fields["amount"]) == -damage
            and lethal.fields.get("finished") == "true",
            f"raw line {lethal.line}: expected live portal damage to reduce lives to zero")

    result = only(events, "game_won" if case == "late_leak" else "game_lost")
    other = "game_lost" if case == "late_leak" else "game_won"
    require(not any(event.name == other for event in events),
            f"unexpected {other} event")
    require(setup.line < result.line < outcome.line < lethal.line
            and result.fields.get("finished_before") == "false",
            "expected the team to finalize once before reporting portal damage")
    require(result.fields.get("level") == ("2" if case == "late_leak" else "1")
            and Decimal(result.fields["lives"]) == (before if case == "late_leak" else after),
            "team event level or lives do not match the final result")
    return leak


def check_snapshots(snapshots, events, leak, expected):
    require(len(snapshots) >= 4, "missing state samples")
    before, resolved, *ticks = snapshots
    require([before["phase"], resolved["phase"]] == ["before_resolution", "after_resolution"]
            and all(sample["phase"] == "after_tick" for sample in ticks),
            "unexpected state sample sequence")
    require(not before["finished"] and before["team_outcomes"] == []
            and before["lives"] > 0 and before["earlier_alive"] == 1
            and resolved["earlier_alive"] == 1 and resolved["lives"] == before["lives"],
            "expected a live earlier creep and positive lives before the tick sequence")
    require(before["next_tick"] == resolved["next_tick"] and before["time"] == resolved["time"],
            "clock advanced during fixture setup")
    if expected == "won":
        require(before["level"] == resolved["level"] == 2 and before["final_alive"] > 0
                and resolved["final_alive"] == 0 and resolved["finished"]
                and resolved["team_outcomes"] == ["won"] and resolved["fireworks"],
                "final wave clear did not produce a finished team and active fireworks")
    else:
        require(before["level"] == resolved["level"] == 1
                and not resolved["finished"] and resolved["team_outcomes"] == [],
                "loss control had already finished before the leak")

    stop = only(events, "simulation_stopped")
    require(stop.line > leak.line, "simulation stopped before the leak")
    stop_tick = int(stop.fields["tick"])
    stop_count = int(stop.fields["ticks_after_win"])
    turn_events = [event for event in events if event.name == "tick_executed"]
    require(turn_events, "missing executed turns")
    paused_turns = 0
    post_stop_turns = 0
    leak_tick = None
    turns_before_leak = []
    turns_after_leak = []
    turn_ticks = []
    for event in turn_events:
        tick = int(event.fields["tick"])
        index = tick - resolved["next_tick"]
        require(0 <= index < len(ticks)
                and ticks[index]["next_tick"] == tick + 1
                and event.fields.get("paused") == str(ticks[index]["paused"]).lower(),
                f"raw line {event.line}: turn does not align with the post-tick snapshot")
        paused_turns += event.fields.get("paused") == "true" and event.line < leak.line
        post_stop_turns += event.line > stop.line and tick > stop_tick
        turn_ticks.append(tick)
        if event.line < leak.line:
            turns_before_leak.append(tick)
        else:
            turns_after_leak.append(tick)
    turn_length = turn_ticks[0]
    require(turn_length > 0
            and turn_ticks == list(range(resolved["next_tick"], ticks[-1]["next_tick"], turn_length)),
            "expected every executed turn to appear in the raw trace")

    previous = resolved
    for current in ticks:
        tick = previous["next_tick"]
        require(current["next_tick"] == tick + 1, f"tick {tick}: transport did not advance")
        require(current["stopped"] == (tick >= stop_tick),
                f"tick {tick}: stop event disagrees with independently sampled client state")
        if tick == stop_tick:
            require(current["ticks_after_win"] == stop_count,
                    f"tick {tick}: stop event disagrees with the fireworks update count")
        expected_delta = 0 if current["paused"] or current["stopped"] else 1 / TICKS_PER_SECOND
        require(isclose(current["time"] - previous["time"], expected_delta, abs_tol=1e-9),
                f"tick {tick}: game clock advanced incorrectly")

        if previous["lives"] > 0 and current["lives"] == 0:
            require(leak_tick is None and expected_delta > 0 and previous["earlier_alive"] == 1
                    and current["earlier_alive"] == 0,
                    f"tick {tick}: expected the earlier creep to leak on an active update")
            if expected == "won":
                require(previous["fireworks"] and previous["finished"]
                        and current["ticks_after_win"] > 0,
                        f"tick {tick}: the lethal leak occurred outside the victory period")
            leak_tick = tick
        committed = expected == "won" or leak_tick is not None
        require(current["finished"] == committed
                and current["team_outcomes"] == ([expected] if committed else []),
                f"tick {tick}: team state changed the committed outcome")
        previous = current

    require(leak_tick is not None, "missing lethal transition in sampled team state")
    require(turns_before_leak and turns_after_leak
            and turns_before_leak[-1] <= leak_tick < turns_after_leak[0],
            "raw leak does not align with the sampled lethal transition")
    require(paused_turns > 0, "missing paused turn before the leak")
    require(post_stop_turns >= 2 and ticks[-1]["stopped"],
            "expected game time to remain frozen through two later turns")


def check(lines, snapshots, case):
    expected = "won" if case == "late_leak" else "lost"
    events = read_events(lines)
    outcome = local_outcome(events, expected)
    leak = check_leak(events, outcome, case)
    check_snapshots(snapshots, events, leak, expected)


def check_mutation(lines, snapshots, duplicate):
    require([event.fields.get("outcome") for event in (duplicate.first, duplicate.second)]
            == ["won", "lost"], f"sensitivity check detected the wrong duplicate: {duplicate}")
    events = read_events(lines)
    loss = only(events, "game_lost")
    leak = only(events, "creep_leaked")
    require(duplicate.first.line < loss.line < duplicate.second.line < leak.line
            and loss.fields.get("finished_before") == "true"
            and leak.fields.get("level") == "1" and Decimal(leak.fields["lives_after"]) == 0,
            "sensitivity check did not reproduce a second result from the late lethal leak")
    require(snapshots and snapshots[-1]["team_outcomes"] == ["won", "lost"],
            "sensitivity check did not observe both team signals independently")


def record(engine, output, setup):
    output.mkdir(parents=True, exist_ok=True)
    raw = output / "sim_trace.log"
    raw.unlink(missing_ok=True)
    with tempfile.TemporaryDirectory(prefix="youtd2-end-") as temp:
        work = Path(temp)
        project = work / "project"
        trace = work / "data/godot/app_userdata/YouTD2Trace/sim_trace.log"
        setup(project)
        try:
            with (output / "godot.log").open("w") as console:
                result = subprocess.run(
                    [engine, "--headless", "--path", str(project), "--quit-after", "120"],
                    env={**os.environ, "XDG_DATA_HOME": str(work / "data")},
                    stdout=console, stderr=subprocess.STDOUT, timeout=30,
                )
        finally:
            if trace.is_file():
                shutil.copyfile(trace, raw)
    console = (output / "godot.log").read_text()
    if (result.returncode or not check_errors(console, ())
            or SCENARIO_COMPLETE not in console.splitlines() or not raw.is_file()):
        raise RuntimeError(f"Godot run failed. See {output / 'godot.log'}")
    snapshots = [
        json.loads(line.removeprefix(SNAPSHOT_PREFIX))
        for line in console.splitlines() if line.startswith(SNAPSHOT_PREFIX)
    ]
    return raw.read_text().splitlines(), snapshots


def run(engine, output):
    for case in ("late_leak", "clean_loss"):
        lines, snapshots = record(engine, output / case, partial(prepare, case=case))
        check(lines, snapshots, case)
        print(f"END-01 {case}: passed")
    lines, snapshots = record(
        engine, output / "guard_removed", partial(prepare, case="late_leak", mutant=True),
    )
    try:
        check(lines, snapshots, "late_leak")
    except DuplicateOutcome as duplicate:
        check_mutation(lines, snapshots, duplicate)
        detail = f"late_leak and clean_loss passed. guard_removed detected {duplicate}"
        print(f"END-01 guard_removed: detected {duplicate}")
        return detail
    raise EvidenceError("guard removal failed to produce a second local outcome")


def result(engine, output):
    try:
        detail = run(engine, output)
    except DuplicateOutcome as error:
        return 2, "finding", str(error)
    except EvidenceError as error:
        return 3, "inconclusive", str(error)
    except (ValueError, KeyError, TypeError, InvalidOperation,
            RuntimeError, OSError, subprocess.SubprocessError) as error:
        return 1, "error", str(error)
    return 0, "pass", detail


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--godot", default="godot")
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    code, status, detail = result(args.godot, args.output)
    report = {"constraint": "END-01", "status": status, "detail": detail, "seed": 21, "mode": "Build"}
    try:
        args.output.mkdir(parents=True, exist_ok=True)
        (args.output / "report.json").write_text(json.dumps(report, indent=2) + "\n")
    except OSError as error:
        parser.exit(1, f"END-01 error writing report: {error}\n")
    if code:
        parser.exit(code, f"END-01 {status}: {detail}\n")


if __name__ == "__main__":
    main()
