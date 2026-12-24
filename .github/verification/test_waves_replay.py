import unittest

from waves_scenario import convert


# Godot recorder output for two players clearing two waves with one leak.
TRACE = """\
wave_started player_id=1 level=1 source=first dropped=false
creep_spawned player_id=1 level=1 creep_index=0 creep_count=2
wave_started player_id=2 level=1 source=first dropped=false
creep_spawned player_id=2 level=1 creep_index=0 creep_count=2
creep_spawned player_id=1 level=1 creep_index=1 creep_count=2
creep_spawned player_id=2 level=1 creep_index=1 creep_count=2
lives_changed amount=-2.5 lives=100->97.5 finished=false
creep_leaked player_id=1 level=1 damage_to_portal=2.5 lives_after=97.5
creep_removed level=1 alive_count=1 wave_state=2
creep_killed player_id=2 level=1 bounty=2 lives_after=97.5
creep_removed level=1 alive_count=1 wave_state=2
creep_killed player_id=1 level=1 bounty=2 lives_after=97.5
wave_income_paid player_id=1 level=1 upkeep=22 interest=3 gold_centi=7200->9700
creep_removed level=1 alive_count=0 wave_state=3
creep_killed player_id=2 level=1 bounty=2 lives_after=97.5
wave_income_paid player_id=2 level=1 upkeep=22 interest=3 gold_centi=7400->9900
creep_removed level=1 alive_count=0 wave_state=3
wave_started player_id=1 level=2 source=timer dropped=false
creep_spawned player_id=1 level=2 creep_index=0 creep_count=2
wave_started player_id=2 level=2 source=timer dropped=false
creep_spawned player_id=2 level=2 creep_index=0 creep_count=2
creep_spawned player_id=1 level=2 creep_index=1 creep_count=2
creep_spawned player_id=2 level=2 creep_index=1 creep_count=2
creep_killed player_id=1 level=2 bounty=2 lives_after=97.5
creep_removed level=2 alive_count=1 wave_state=2
creep_killed player_id=2 level=2 bounty=2 lives_after=97.5
creep_removed level=2 alive_count=1 wave_state=2
creep_killed player_id=1 level=2 bounty=2 lives_after=97.5
wave_income_paid player_id=1 level=2 upkeep=24 interest=5 gold_centi=10100->13000
creep_removed level=2 alive_count=0 wave_state=3
creep_killed player_id=2 level=2 bounty=2 lives_after=97.5
wave_income_paid player_id=2 level=2 upkeep=24 interest=5 gold_centi=10300->13200
game_won level=2 lives=97.5 finished_before=false
creep_removed level=2 alive_count=0 wave_state=3
""".splitlines()


class WavesReplayTest(unittest.TestCase):
    def test_merges_lives_income_and_victory_into_registered_removals(self):
        records = convert(TRACE)
        self.assertEqual(len(records), 20)
        self.assertIn('player |-> PlayerTwo', records[2])
        self.assertIn('event |-> "creep_leaked"', records[6])
        self.assertIn('aliveAfter |-> 1, waveStateAfter |-> "Spawned", livesAfter |-> 1', records[6])
        self.assertIn('source |-> "timer"', records[10])
        self.assertIn('aliveAfter |-> 0, waveStateAfter |-> "Finished", livesAfter |-> 1', records[-1])

    def test_rejects_partial_malformed_and_out_of_order_logs(self):
        corruptions = {
            "empty": [],
            "partial final removal": TRACE[:-1],
            "unobserved victory": TRACE[:-2] + TRACE[-1:],
            "unsupported trailing event": TRACE + ["unrelated event=1"],
            "bad portal damage": [
                line.replace("damage_to_portal=2.5", "damage_to_portal=3.5") for line in TRACE
            ],
            "duplicate start": TRACE[:1] + TRACE,
            "out-of-order spawn": TRACE[:1] + TRACE[4:5] + TRACE[2:4] + TRACE[1:2] + TRACE[5:],
            "missing wave income": [line for i, line in enumerate(TRACE) if i != 12],
        }
        for case, trace in corruptions.items():
            with self.subTest(case=case), self.assertRaises(ValueError):
                convert(trace)

    def test_recorded_removal_state_is_preserved_for_tlc(self):
        corrupt = TRACE[:-1] + [TRACE[-1].replace("alive_count=0", "alive_count=1")]
        self.assertIn("aliveAfter |-> 1", convert(corrupt)[-1])


if __name__ == "__main__":
    unittest.main()
