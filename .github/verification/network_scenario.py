"""Run two logical players through the production host and client methods."""
import re
import shutil

import record_lockstep


def prepare(project, family, online=False):
    record_lockstep.prepare(project, network=True)
    shutil.copy(record_lockstep.HERE / f"smoke/{family.lower()}.gd.in", project / "scenario.gd")
    if online:
        config = project / "project.godot"
        config.write_text(config.read_text().replace("[application]", "[application]\nconfig/online=true"))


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
        records.append(f'[event |-> "{event}", peer |-> {peer}, members |-> {{{members}}}, '
                       'roster |-> {Host, PeerTwo}]')
    return records


def consistency(lines):
    # In this one-action turn the action ID 1 denotes a normal action.
    # Each receipt identifies the client executing the following tick.
    def record(event, client="FirstClient", action=0, value=1, observed=0, flag="FALSE"):
        return (f'[event |-> "{event}", client |-> {client}, action |-> {action}, value |-> {value}, '
                f'flag |-> {flag}, members |-> {{}}, obsValue |-> {observed}, outcome |-> "", endedAfter |-> ""]')

    def read(index, pattern):
        match = re.fullmatch(pattern, lines[index])
        if not match:
            raise ValueError(f"Consistency line {index + 1}: unexpected {lines[index]!r}")
        return match.groups()

    if len(lines) != 9:
        raise ValueError("Expected one seal, two client turns and a checksum verdict")
    length, = read(0, r"action_appended tick=0 player_id=1 action_type=5 slot_length=([012])")
    slot = "tick=0 action_count=1 actions=0:1:5"
    read(1, "timeslot_sealed " + slot)
    records = [record("action_appended", action=1, value=length), record("slot_sealed")]
    checksums = []
    for number, client in enumerate(("FirstClient", "SecondClient"), 1):
        offset = 3 * number - 1
        read(offset, f"timeslots_received tick=0 player_id={number} batch_count=1 batch_ticks=0")
        read(offset + 1, "tick_executed " + slot + " paused=false")
        checksum, = read(offset + 2, r"checksum_sent tick=0 checksum=([a-f0-9]{32})")
        checksums.append(checksum)
        records.append(record("tick_executed", client, observed=1))
    mismatch, = read(8, r"checksums_verified tick=0 mismatch_found=(true|false) desynced_count=0 "
                        r"desynced_player_ids= indicator_player_id=-1")
    if checksums[0] != checksums[1] or mismatch != "false":
        raise ValueError("Clients disagreed on the sealed turn")
    records.append(record("checksums_verified", flag=mismatch.upper()))
    return records
