import unittest
from pathlib import Path
from unittest.mock import patch

from end_scenario import DuplicateOutcome, EvidenceError, check, result


WIN = "local_game_outcome_observed player_id=1 team_id=1 outcome=won finished=true neverending=false"
LOSS = WIN.replace("outcome=won", "outcome=lost")


def sample(next_tick, time, *, phase="after_tick", paused=False, stopped=False,
           finished=True, earlier_alive=1, final_alive=0, lives=1, fireworks=True,
           level=2, game_over_ticks=0, team_outcomes=("won",)):
    return {
        "phase": phase, "next_tick": next_tick, "time": time, "paused": paused,
        "stopped": stopped, "finished": finished, "earlier_alive": earlier_alive,
        "final_alive": final_alive, "lives": lives, "fireworks": fireworks,
        "level": level, "ticks_after_win": game_over_ticks, "team_outcomes": list(team_outcomes),
    }


def trace_and_snapshots():
    trace = [
        "lives_changed amount=-99 lives=100->1 finished=false",
        "game_won level=2 lives=1 finished_before=false",
        WIN,
        "tick_executed tick=1 action_count=0 actions= paused=true",
        "tick_executed tick=2 action_count=0 actions= paused=false",
        "lives_changed amount=-5 lives=1->0 finished=true",
        "creep_leaked player_id=1 level=1 damage_to_portal=5 lives_after=0",
        "tick_executed tick=3 action_count=0 actions= paused=false",
        "simulation_stopped tick=3 ticks_after_win=1",
        "tick_executed tick=4 action_count=0 actions= paused=false",
        "tick_executed tick=5 action_count=0 actions= paused=false",
    ]
    end_state = {"time": 1 / 30, "lives": 0, "earlier_alive": 0, "game_over_ticks": 1}
    snapshots = [
        sample(1, 0, phase="before_resolution", finished=False,
               final_alive=2, fireworks=False, team_outcomes=()),
        sample(1, 0, phase="after_resolution"),
        sample(2, 0, paused=True),
        sample(3, **end_state),
        sample(4, stopped=True, **end_state),
        sample(5, stopped=True, **end_state),
        sample(6, stopped=True, **end_state),
    ]
    return trace, snapshots


class EndScenarioTest(unittest.TestCase):
    def test_accepts_win_followed_by_a_lethal_leak_and_frozen_clock(self):
        trace, snapshots = trace_and_snapshots()
        check(trace, snapshots, "late_leak")

    def test_detects_second_local_outcome_before_interpreting_other_fields(self):
        trace = ["unrelated malformed event", WIN, "unfiltered event", LOSS]
        with self.assertRaisesRegex(DuplicateOutcome, "raw line 4: second local outcome lost after won"):
            check(trace, [], "late_leak")

    def test_counts_an_identical_result_repeated_after_stop(self):
        trace, snapshots = trace_and_snapshots()
        trace.append(WIN)
        with self.assertRaisesRegex(DuplicateOutcome, "second local outcome won after won"):
            check(trace, snapshots, "late_leak")

    def test_requires_leak_evidence_even_with_zero_sampled_lives(self):
        trace, snapshots = trace_and_snapshots()
        del trace[6]
        with self.assertRaisesRegex(EvidenceError, "expected one creep_leaked event"):
            check(trace, snapshots, "late_leak")

    def test_rejects_game_time_during_pause_or_after_stop(self):
        for sample_index in (2, 5):
            with self.subTest(sample_index=sample_index):
                trace, snapshots = trace_and_snapshots()
                snapshots[sample_index]["time"] += 1 / 30
                with self.assertRaisesRegex(EvidenceError, "game clock advanced incorrectly"):
                    check(trace, snapshots, "late_leak")

    def test_rejects_sampled_team_state_that_disagrees_with_local_outcome(self):
        trace, snapshots = trace_and_snapshots()
        snapshots[-1]["team_outcomes"].append("lost")
        with self.assertRaisesRegex(EvidenceError, "team state changed the committed outcome"):
            check(trace, snapshots, "late_leak")

    def test_classifies_baseline_duplicate_as_a_finding(self):
        with patch("end_scenario.record", return_value=([WIN, LOSS], [])):
            code, status, detail = result("godot", Path("never-created"))
        self.assertEqual((code, status), (2, "finding"))
        self.assertIn("raw line 2: second local outcome", detail)

    def test_classifies_missing_evidence_separately_from_a_tool_error(self):
        with patch("end_scenario.record", return_value=([], [])):
            self.assertEqual(result("godot", Path("never-created"))[:2], (3, "inconclusive"))
        with patch("end_scenario.record", side_effect=OSError("engine unavailable")):
            self.assertEqual(result("godot", Path("never-created"))[:2], (1, "error"))


if __name__ == "__main__":
    unittest.main()
