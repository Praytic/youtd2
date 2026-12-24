"""Run two logical players through the production host and client methods."""
import re
import shutil
from textwrap import indent

import record_lockstep


def prepare(project, family, online=False):
    record_lockstep.prepare(project, network=True)
    shutil.copy(record_lockstep.HERE / f"smoke/{family.lower()}.gd.in", project / "scenario.gd")
    if online:
        config = project / "project.godot"
        config.write_text(config.read_text().replace("[application]", "[application]\nconfig/online=true"))


def prepare_desync(project):
    prepare(project, "desync")
    client = (record_lockstep.SCENE / "game_client.gd").read_text()
    with (project / "client.gd").open("a") as script:
        script.write("\n" + record_lockstep.extract(client, "var _checksum_data_map"))
        script.write('\n@rpc("authority", "call_local", "reliable")\n')
        script.write(record_lockstep.extract(client, "func receive_desync_notification"))


def prepare_outcome(project):
    prepare(project, "Session")
    (project / "scenario.gd").rename(project / "session.gd")
    script = (record_lockstep.HERE / "smoke/outcome.gd.in").read_text()
    for name, declarations in {
        "Player": ("signal game_lose", "var _id", "func get_id", "func emit_game_lose_signal"),
        "Team": ("signal game_lose", "var _id", "var _lives", "var _level", "var _player_list",
                 "var _finished_the_game", "func finished_the_game", "func is_local", "func modify_lives",
                 "func _do_game_lose", "func _emit_local_game_outcome_observed"),
    }.items():
        source = (record_lockstep.ROOT / f"src/player/{name.lower()}.gd").read_text()
        code = "\n".join(record_lockstep.extract(source, declaration) for declaration in declarations)
        script = script.replace(f"\t@{name}@\n", indent(code, "\t"))
    (project / "scenario.gd").write_text(script)


def _session_record(event, peer, members=""):
    return (f'[event |-> "{event}", peer |-> {peer}, members |-> {{{members}}}, '
            'roster |-> {Host, PeerTwo}]')


def session(lines, online=False):
    # Player IDs and the names the HUD receives refer to the same fixed roster.
    expected = [
        ("host_state_changed tick=0 host_state=1 lagging_count=1 lagging_player_ids=2",
         "host_waiting", "PeerTwo", "PeerTwo"),
        ("lagging_players_received tick=0 player_id=1 lagging_count=1 lagging_player_names=Peer2",
         "lagging_received", "Host", "PeerTwo"),
    ]
    if not online:
        expected += [
            ("host_state_changed tick=0 host_state=0 lagging_count=0 lagging_player_ids=",
             "host_resumed", "Host", ""),
            ("lagging_players_received tick=0 player_id=1 lagging_count=0 lagging_player_names=",
             "lagging_received", "Host", ""),
        ]
    records = []
    for index, (line, (raw, event, peer, members)) in enumerate(zip(lines, expected, strict=True), 1):
        if line != raw:
            raise ValueError(f"Session line {index}: expected {raw!r}, got {line!r}")
        records.append(_session_record(event, peer, members))
    return records


def _consistency_record(event, client="FirstClient", action=0, value=1, observed=0, flag="FALSE"):
    return (f'[event |-> "{event}", client |-> {client}, action |-> {action}, value |-> {value}, '
            f'flag |-> {flag}, members |-> {{}}, obsValue |-> {observed}, outcome |-> "", endedAfter |-> ""]')


def _consistency_line(lines, index, pattern):
    match = re.fullmatch(pattern, lines[index])
    if not match:
        raise ValueError(f"Consistency line {index + 1}: unexpected {lines[index]!r}")
    return match.groups()


def _consistency_turn(lines):
    # In this one-action turn the action ID 1 denotes a normal action.
    # Each receipt identifies the client executing the following tick.
    length, = _consistency_line(lines, 0, r"action_appended tick=0 player_id=1 action_type=5 slot_length=([012])")
    slot = "tick=0 action_count=1 actions=0:1:5"
    _consistency_line(lines, 1, "timeslot_sealed " + slot)
    records = [_consistency_record("action_appended", action=1, value=length), _consistency_record("slot_sealed")]
    checksums = []
    for number, client in enumerate(("FirstClient", "SecondClient"), 1):
        offset = 3 * number - 1
        _consistency_line(lines, offset, f"timeslots_received tick=0 player_id={number} batch_count=1 batch_ticks=0")
        _consistency_line(lines, offset + 1, "tick_executed " + slot + " paused=false")
        checksum, = _consistency_line(lines, offset + 2, r"checksum_sent tick=0 checksum=([a-f0-9]{32})")
        checksums.append(checksum)
        records.append(_consistency_record("tick_executed", client, observed=1))
    return records, checksums


def consistency(lines):
    if len(lines) != 9:
        raise ValueError("Expected one seal, two client turns and a checksum verdict")
    records, checksums = _consistency_turn(lines)
    mismatch, = _consistency_line(lines, 8, r"checksums_verified tick=0 mismatch_found=(true|false) desynced_count=0 "
                                          r"desynced_player_ids= indicator_player_id=-1")
    if checksums[0] != checksums[1] or mismatch != "false":
        raise ValueError("Clients disagreed on the sealed turn")
    records.append(_consistency_record("checksums_verified", flag=mismatch.upper()))
    return records


def desync(lines):
    if len(lines) != 11:
        raise ValueError("Expected one divergent turn, a checksum verdict and two notifications")
    records, checksums = _consistency_turn(lines)
    if checksums[0] == checksums[1]:
        raise ValueError("Expected the injected divergent state to change the second client's checksum")
    _consistency_line(lines, 8, "checksums_verified tick=0 mismatch_found=true desynced_count=1 "
                               "desynced_player_ids=2 indicator_player_id=1")
    for index, player in enumerate((1, 2), 9):
        _consistency_line(lines, index, f"desync_notification_received tick=0 player_id={player}")
    # ConsistencyTrace replays the observed actions and ticks. Its model has
    # no trace step for the injected checksum-visible divergence or the RPC.
    return records


def outcome(lines):
    records = session(lines[:4])
    expected = (
        "game_lost level=1 lives=0 finished_before=false",
        "lives_changed amount=-100 lives=100->0 finished=true",
        "game_lost level=1 lives=0 finished_before=false",
        "local_game_outcome_observed player_id=1 team_id=1 outcome=lost finished=true neverending=false",
        "lives_changed amount=-100 lives=100->0 finished=true",
    )
    for index, (line, raw) in enumerate(zip(lines[4:], expected, strict=True), 5):
        if line != raw:
            raise ValueError(f"Session line {index}: expected {raw!r}, got {line!r}")
    # SessionTrace models game completion. The checks above also verify
    # outcome fields and that the other team generated no local observation.
    records.append(_session_record("game_lost", "Host"))
    return records


VARIANTS = {
    "Consistency": {"desync": (prepare_desync, desync)},
    "Session": {"outcome": (prepare_outcome, outcome)},
}

EXPECTED_ERRORS = {"desync": ("!!! DESYNC NOTIFICATION received from server for tick 0 !!!",) * 2}
