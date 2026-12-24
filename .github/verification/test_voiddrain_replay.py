"""Tests for the Void Drake periodic XP replay adapter."""

import os
from pathlib import Path
import unittest

from lockstep_replay import check_trace
import voiddrain_scenario


# Actual Godot 4.3 output from the isolated scenario.
TRACE = """
void_drake_exp_drained tower_uid=1 tier=1 level_before=1 floor_exp=12 exp_before=1200 exp_after=1200 level_after=1
void_drake_exp_drained tower_uid=2 tier=1 level_before=1 floor_exp=12 exp_before=1209 exp_after=1209 level_after=1
void_drake_exp_drained tower_uid=3 tier=1 level_before=1 floor_exp=12 exp_before=1210 exp_after=1210 level_after=1
void_drake_exp_drained tower_uid=4 tier=1 level_before=1 floor_exp=12 exp_before=1211 exp_after=1200 level_after=1
void_drake_exp_drained tower_uid=5 tier=1 level_before=1 floor_exp=12 exp_before=2200 exp_after=2178 level_after=1
void_drake_exp_drained tower_uid=6 tier=2 level_before=1 floor_exp=12 exp_before=2200 exp_after=2166 level_after=1
void_drake_exp_drained tower_uid=7 tier=2 level_before=24 floor_exp=541 exp_before=54111 exp_after=54100 level_after=24
void_drake_exp_drained tower_uid=8 tier=1 level_before=25 floor_exp=576 exp_before=58000 exp_after=58000 level_after=25
void_drake_exp_drained tower_uid=9 tier=2 level_before=25 floor_exp=576 exp_before=58000 exp_after=58000 level_after=25
void_drake_exp_drained tower_uid=10 tier=1 level_before=26 floor_exp=612 exp_before=62200 exp_after=61255 level_after=26
void_drake_exp_drained tower_uid=11 tier=2 level_before=26 floor_exp=612 exp_before=62200 exp_after=61200 level_after=26
""".strip().splitlines()


class VoidDrainReplayTest(unittest.TestCase):
    def test_converts_actual_callbacks(self):
        records = voiddrain_scenario.convert(TRACE)
        self.assertEqual(len(records), 11)
        self.assertIn("expAfter |-> 58000", records[7])
        self.assertIn("expAfter |-> 61200", records[-1])

    def test_rejects_missing_duplicate_reordered_and_malformed_events(self):
        swapped = TRACE.copy()
        swapped[0], swapped[1] = swapped[1], swapped[0]
        malformed = TRACE.copy()
        malformed[0] = malformed[0].replace("exp_after=1200", "exp_after=oops")
        for trace in (TRACE[:-1], [*TRACE, TRACE[-1]], swapped, malformed):
            with self.subTest(trace=trace), self.assertRaises(ValueError):
                voiddrain_scenario.convert(trace)

    @unittest.skipUnless(os.getenv("TLA2TOOLS_JAR"), "set TLA2TOOLS_JAR to run TLC")
    def test_replay_rejects_a_level_25_drain(self):
        jar = Path(os.environ["TLA2TOOLS_JAR"])
        trace = lambda lines: "<<\n" + ",\n".join(voiddrain_scenario.convert(lines)) + "\n>>"
        check_trace("VoidDrain", trace(TRACE), jar)
        changed = TRACE.copy()
        changed[7] = changed[7].replace("exp_after=58000", "exp_after=57999")
        with self.assertRaisesRegex(ValueError, "TLC deadlock at record 8"):
            check_trace("VoidDrain", trace(changed), jar)


if __name__ == "__main__":
    unittest.main()
