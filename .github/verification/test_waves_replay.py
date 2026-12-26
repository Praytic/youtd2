import unittest

from waves_scenario import VARIANTS, convert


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

FAILED_SPAWN = "creep_spawn_failed player_id=1 level=1 creep_index=1 creep_count=2"
FAILED_TRACE = TRACE[:4] + [FAILED_SPAWN] + TRACE[5:6]

CHILD_SPAWN = "child_creep_created player_id=2 level=1 kind=necromancer"
CHILD_KILL = "creep_killed player_id=2 level=1 bounty=2 lives_after=97.5"
CHILD_TRACE = TRACE[:11] + [CHILD_SPAWN, CHILD_KILL] + TRACE[11:]
CHILD_TRACE = [
    line.replace("7400->9900", "7600->10100").replace("10300->13200", "10500->13400")
    for line in CHILD_TRACE
]

LOSS_PREFIX = TRACE[:22]
LOSS_TRACE = LOSS_PREFIX + """\
game_lost level=2 lives=0 finished_before=false
creep_removed level=2 alive_count=1 wave_state=2
creep_removed level=2 alive_count=0 wave_state=1
creep_removed level=2 alive_count=0 wave_state=3
lives_changed amount=-100 lives=97.5->0 finished=true
creep_leaked player_id=1 level=2 damage_to_portal=100 lives_after=0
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

    def test_failed_spawn_is_replayed_at_the_stalled_index(self):
        replay = VARIANTS["failed"][1]
        records = replay(FAILED_TRACE)
        self.assertEqual(len(records), 6)
        self.assertIn('event |-> "creep_spawn_failed", player |-> PlayerOne', records[4])
        self.assertIn("creepIndex |-> 1, creepCount |-> 2", records[4])
        for corrupt in (
            FAILED_TRACE[:4] + FAILED_TRACE[5:],
            FAILED_TRACE[:4] + [FAILED_SPAWN.replace("index=1", "index=0")] + FAILED_TRACE[5:],
            FAILED_TRACE[:-1],
            FAILED_TRACE + [TRACE[4]],
        ):
            with self.subTest(trace=corrupt), self.assertRaises(ValueError):
                replay(corrupt)

    def test_necromancer_child_is_merged_with_parent_kill_and_removed_unregistered(self):
        replay = VARIANTS["child"][1]
        records = replay(CHILD_TRACE)
        self.assertEqual(len(records), 21)
        self.assertIn('event |-> "creep_killed", player |-> PlayerTwo', records[7])
        self.assertIn("registered |-> TRUE, spawnChild |-> TRUE", records[7])
        self.assertIn('event |-> "creep_killed", player |-> PlayerTwo', records[8])
        self.assertIn("registered |-> FALSE, spawnChild |-> FALSE", records[8])
        for corrupt in (
            TRACE,
            TRACE[:11] + [CHILD_SPAWN.replace("player_id=2", "player_id=1"), CHILD_KILL] + TRACE[11:],
            TRACE[:11] + [CHILD_KILL, CHILD_SPAWN] + TRACE[11:],
            CHILD_TRACE[:13] + ["creep_removed level=1 alive_count=0 wave_state=3"] + CHILD_TRACE[13:],
        ):
            with self.subTest(trace=corrupt), self.assertRaises(ValueError):
                replay(corrupt)

    def test_loss_combines_fatal_leak_with_the_synchronous_cleanup(self):
        replay = VARIANTS["loss"][1]
        records = replay(LOSS_TRACE)
        self.assertEqual(len(records), 16)
        self.assertIn('event |-> "creep_leaked", player |-> PlayerOne, level |-> 2', records[-1])
        self.assertIn('aliveAfter |-> 0, waveStateAfter |-> "Finished", livesAfter |-> 0', records[-1])
        for corrupt in (
            LOSS_PREFIX + LOSS_TRACE[len(LOSS_PREFIX) + 1:],
            LOSS_TRACE[:-4] + LOSS_TRACE[-3:],
            LOSS_TRACE[:-4] + [LOSS_TRACE[-4].replace("wave_state=1", "wave_state=3")] + LOSS_TRACE[-3:],
            LOSS_TRACE[:-2] + [LOSS_TRACE[-2].replace("finished=true", "finished=false")] + LOSS_TRACE[-1:],
            LOSS_TRACE[:-1],
            LOSS_TRACE + [TRACE[16]],
        ):
            with self.subTest(trace=corrupt), self.assertRaises(ValueError):
                replay(corrupt)


if __name__ == "__main__":
    unittest.main()
