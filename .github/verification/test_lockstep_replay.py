"""Run with unittest discover -s .github/verification and TLA2TOOLS_JAR set for TLC."""

import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import lockstep_replay as replay
import record_lockstep


LOG = """host_state_changed tick=0 host_state=0 lagging_count=0 lagging_player_ids=
action_appended tick=0 player_id=1 action_type=5 slot_length=1
action_appended tick=0 player_id=2 action_type=2 slot_length=2
timeslot_sealed tick=0 action_count=2 actions=0:1:5,1:2:2
timeslots_delivered tick=1 player_id=1 batch_count=1 batch_ticks=0
timeslots_received tick=0 player_id=1 batch_count=1 batch_ticks=0
tick_executed tick=0 action_count=2 actions=0:1:5,1:2:2 paused=false
checksum_sent tick=0 checksum=0123456789abcdef0123456789abcdef
timeslots_acked tick=1 player_id=1 acked_count=1 acked_ticks=0
host_state_changed tick=1 host_state=1 lagging_count=1 lagging_player_ids=2
action_dropped tick=1 player_id=2 action_type=5 slot_length=0 host_state=1
simulation_stopped tick=1 ticks_after_win=0
"""
JAR = os.environ.get("TLA2TOOLS_JAR")


class ReplayTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.log = Path(tmp.name) / "sim_trace.log"

    def write(self, data):
        self.log.write_bytes(data.encode("ascii"))
        return self.log

    def test_action_enum_used_by_the_turn(self):
        # Keep the wire values in the converter tied to Action.Type.
        project = self.log.parent / "project"
        record_lockstep.prepare(project)
        source = (project / "host.gd").read_text()
        action_types = source.split("enum Type {", 1)[1].split("}", 1)[0]
        names = [name.strip() for name in action_types.split(",")]
        for action, number in (("UPGRADE_TOWER", 5), ("CHAT", 2)):
            self.assertEqual(number, names.index(action))
            self.assertIn(f"Action.Type.{action}", source)
            self.assertIn(f"action_type={number} ", LOG)

    def test_requires_complete_run(self):
        with self.assertRaises(FileNotFoundError):
            replay.parse_log(self.log)
        lines = LOG.splitlines(keepends=True)
        for i in range(len(lines)):
            with self.subTest(missing=i + 1), self.assertRaises(ValueError):
                replay.parse_log(self.write("".join(lines[:i] + lines[i + 1:])))
        for data in ("", LOG[:-1], LOG + lines[-1]):
            with self.assertRaises(ValueError):
                replay.parse_log(self.write(data))

    def test_malformed_fields(self):
        for old, new in (
            ("player_id=2 action_type=5", "player_id=1 action_type=5"),
            ("action_count=2", "action_count=1"), ("1:2:2", "0:2:2"),
            ("player_id=2", "player_id=3"), ("batch_ticks=0", "batch_ticks=0,0"),
            ("checksum=0", "checksum="), ("paused=false", "paused=FALSE"),
            ("action_type=5", "action_type=5 action_type=2"), ("lagging_count=1", "lagging_count=0"),
            ("simulation_stopped tick=1", "simulation_stopped tick=0"),
            ("ticks_after_win=0", "ticks_after_win=1"),
        ):
            with self.subTest(field=old), self.assertRaises(ValueError):
                replay.parse_log(self.write(LOG.replace(old, new, 1)))

    @patch("lockstep_replay.subprocess.run")
    def test_requires_success_verdict_and_exit_code(self, run):
        for code, output in [(0, ""), (1, "Model checking completed. No error has been found.")]:
            run.return_value.returncode = code
            run.return_value.stdout = output
            with self.assertRaisesRegex(ValueError, "TLC did not verify"):
                replay.replay(self.write(LOG), self.log)

    @unittest.skipUnless(JAR, "set TLA2TOOLS_JAR to run TLC")
    def test_tlc(self):
        replay.replay(self.write(LOG), Path(JAR))
        for old, new, line in (
            ("slot_length=1", "slot_length=0", 2),
            ("0:1:5", "0:1:6", 4),
            ("1:2:2 paused", "1:2:5 paused", 7),
            ("slot_length=0", "slot_length=1", 11),
        ):
            with self.subTest(line=line), self.assertRaisesRegex(ValueError, f"deadlock at log line {line}\\n"):
                replay.replay(self.write(LOG.replace(old, new, 1)), Path(JAR))
