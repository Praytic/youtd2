"""Replay the bounded two-player smoke run from trace_recorder.gd through TLC."""

import argparse
from pathlib import Path
import re
import shutil
import subprocess
import tempfile


SPEC = Path(__file__).resolve().parents[2] / "spec"
CLIENT = {"1": "TraceClient", "2": "OtherClient"}
# The smoke run has one turn, two indexed actions and a single tick in each
# batch. Require all milestones, including the first skipped update after loss. Only bounded
# captures below enter TLA+ source. Checksum contents and chat text are
# outside the model.
ACTION_TYPE = r"[1-9]|1[0-9]|2[0-4]"  # Action.Type, excluding NONE
ACTIONS = (rf"action_count=(?P<count>2) actions=0:(?P<p0>[12]):(?P<t0>{ACTION_TYPE}),"
           rf"1:(?P<p1>[12]):(?P<t1>{ACTION_TYPE})")
BATCH = r"player_id=(?P<player>1) batch_count=1 batch_ticks=(?P<batch>0)"


def submission(player, action_type):
    # Pin the inputs, since a consistently wrong sender or drop type would
    # otherwise be indistinguishable from a different legal scenario.
    return (rf"player_id=(?P<player>{player}) action_type=(?P<actionType>{action_type}) "
            r"slot_length=(?P<slotLength>[012])")


SCENARIO = (
    ("host_state_changed", 0, r"host_state=(?P<hostState>0) lagging_count=0 lagging_player_ids="),
    ("action_appended", 0, submission(1, 5)),
    ("action_appended", 0, submission(2, 2)),
    ("timeslot_sealed", 0, ACTIONS),
    ("timeslots_delivered", 1, BATCH),
    ("timeslots_received", 0, BATCH),
    ("tick_executed", 0, ACTIONS + r" paused=(?P<paused>true|false)"),
    ("checksum_sent", 0, r"checksum=[0-9a-f]{32}"),
    ("timeslots_acked", 1, r"player_id=(?P<player>1) acked_count=1 acked_ticks=(?P<batch>0)"),
    ("host_state_changed", 1, r"host_state=(?P<hostState>1) lagging_count=1 lagging_player_ids=2"),
    ("action_dropped", 1, submission(2, 5) + r" host_state=(?P<hostState>1)"),
    ("simulation_stopped", 1, r"ticks_after_win=(?P<winTicks>0)"),
)


def parse_log(path):
    records = []
    # Bound reads even for a log without line terminators.
    with path.open("rb") as log:
        for number, (event, tick, pattern) in enumerate(SCENARIO, 1):
            line = log.readline(256).decode("ascii")
            match = re.fullmatch(rf"{event} tick={tick} {pattern}\r?\n", line)
            if not match:
                raise ValueError(f"line {number}: expected complete {event} at tick {tick}, got {line!r}")
            fields = match.groupdict()
            actions = []
            for i in range(int(fields.get("count", 0))):
                player = CLIENT[fields[f"p{i}"]]
                action_type = fields[f"t{i}"]
                actions.append(f"[player |-> {player}, type |-> {action_type}]")
            records.append(
                f'[event |-> "{event}", tick |-> {tick}, player |-> {CLIENT[fields.get("player", "1")]}, '
                f'actionType |-> {fields.get("actionType", 0)}, slotLength |-> {fields.get("slotLength", 0)}, '
                f'hostState |-> {fields.get("hostState", 0)}, count |-> {fields.get("winTicks", len(actions))}, '
                f'actions |-> <<{", ".join(actions)}>>, batch |-> {{{fields.get("batch", "")}}}, '
                f'paused |-> {fields.get("paused", "false").upper()}]'
            )
        if log.read(1):
            raise ValueError("unexpected data after final simulation_stopped")
    return "<<\n" + ",\n".join(records) + "\n>>"


def replay(log, jar):
    trace = parse_log(log)
    return check_trace("Lockstep", trace, jar)


def check_trace(family, trace, jar, *, online=False, diagnostics=None):
    """Bind only the observed records, keeping all invariants and properties."""
    name = f"{family}Trace"
    # The Lockstep runtime scenario drives loss with its first update.
    # Use the existing loss configuration, preserving all trace invariants.
    suffix = "Loss.cfg" if family == "Lockstep" else ("Online.cfg" if online else ".cfg")
    config = (SPEC / (name + suffix)).read_text(encoding="utf8")
    binding = "Trace <- " + ("LossTrace" if family == "Lockstep" else
                             ("OnlineSampleTrace" if online else "SampleTrace"))
    if config.count(binding) != 1:
        raise ValueError(f"cannot replace {binding} in {name}")
    with tempfile.TemporaryDirectory() as directory:
        work = Path(directory)
        for module in (family + ".tla", name + ".tla"):
            shutil.copyfile(SPEC / module, work / module)
        (work / "Replay.tla").write_text(
            f"---- MODULE Replay ----\nEXTENDS {name}\nRecorded == {trace}\n====\n",
            encoding="ascii",
        )
        (work / "Replay.cfg").write_text(
            config.replace(binding, "Trace <- Recorded"), encoding="utf8"
        )
        if diagnostics:
            for path in work.iterdir():
                shutil.copyfile(path, diagnostics / path.name)
        result = subprocess.run(
            ["java", "-XX:+UseParallelGC", f"-Djava.io.tmpdir={work}", "-cp", str(jar.resolve(strict=True)), "tlc2.TLC", "Replay"],
            cwd=work, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=60,
        )
    output = result.stdout
    if result.returncode or "Model checking completed. No error has been found." not in output:
        consumed = re.findall(r"/\\ ln = (\d+)", output)
        if consumed and "Error: Deadlock reached." in output:
            location = "log line" if family == "Lockstep" else "record"
            raise ValueError(f"TLC deadlock at {location} {int(consumed[-1]) + 1}\n{output}")
        raise ValueError(f"TLC did not verify the trace (exit {result.returncode})\n{output}")
    return output


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("log", type=Path)
    parser.add_argument("--jar", type=Path, required=True, help="path to tla2tools.jar")
    args = parser.parse_args()
    try:
        print(replay(args.log, args.jar))
    except (OSError, ValueError, subprocess.TimeoutExpired) as error:
        parser.exit(1, f"Lockstep replay failed: {error}\n")
    print(f"Lockstep replay passed ({len(SCENARIO)} events from {args.log})")


if __name__ == "__main__":
    main()
