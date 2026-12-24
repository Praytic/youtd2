"""Tests for the Towers runtime trace adapter."""

import unittest

import towers_scenario


# Recorder output from the two-tick Towers scenario.
TRACE = """
tower_lifecycle_action_executed player_id=1 action_type=4 tower_uid=1 tower_id=1 tier=1 family=1 level=1 preceding_uid=-1
economy_action_executed player_id=1 action_type=4 tower_id=1 prev_tower_id=-1 gold_centi=10000->7500 tomes=0->0 food=0->1
unit_buff_added target_uid=3 buff_type=-duplicate buff_list_size=1 buff_map_size=1
buff_applied caster_uid=2 target_uid=3 buff_type=-duplicate level=1 time=-1 result=created
unit_buff_added target_uid=3 buff_type=-duplicate buff_list_size=2 buff_map_size=1
buff_applied caster_uid=2 target_uid=3 buff_type=-duplicate level=1 time=-1 result=created
buff_removed buff_type=-duplicate target_uid=3 caster_uid=2 cause=direct cleanup_done_before=false
unit_buff_removed target_uid=3 buff_type=-duplicate buff_list_size=1 buff_map_size=0
tick_executed tick=0 action_count=1 actions=0:1:4 paused=false
checksum_sent tick=0 checksum=cfcd208495d565ef66e7dff9f98764da
unit_buff_added target_uid=3 buff_type=-aura buff_list_size=2 buff_map_size=1
buff_applied caster_uid=1 target_uid=3 buff_type=-aura level=1 time=-1 result=created
aura_target_resolved caster_uid=1 target_uid=3 buff_type=-aura takeover_kind=create target_appended=true
aura_tick_completed caster_uid=1 buff_type=-aura level=1 tier=1 family=1 in_range_count=1 target_count=0->1
unit_buff_added target_uid=3 buff_type=-slow buff_list_size=3 buff_map_size=2
buff_applied caster_uid=1 target_uid=3 buff_type=-slow level=1 time=2 result=created
unit_buff_added target_uid=3 buff_type=-poison buff_list_size=4 buff_map_size=3
buff_applied caster_uid=2 target_uid=3 buff_type=-poison level=1 time=1 result=created
buff_purge_selected target_uid=3 friendly=false buff_count=4 selected_index=2 buff_type=-slow
buff_removed buff_type=-slow target_uid=3 caster_uid=1 cause=purge cleanup_done_before=false
unit_buff_removed target_uid=3 buff_type=-slow buff_list_size=3 buff_map_size=2
buff_purge_selected target_uid=3 friendly=false buff_count=3 selected_index=2 buff_type=-poison
buff_removed buff_type=-poison target_uid=3 caster_uid=2 cause=purge cleanup_done_before=false
unit_buff_removed target_uid=3 buff_type=-poison buff_list_size=2 buff_map_size=1
buff_removed buff_type=-aura target_uid=3 caster_uid=1 cause=caster_tree_exit cleanup_done_before=false
unit_buff_removed target_uid=3 buff_type=-aura buff_list_size=1 buff_map_size=0
tower_lifecycle_action_executed player_id=1 action_type=7 tower_uid=1 tower_id=1 tier=1 family=1 level=1 preceding_uid=-1
economy_action_executed player_id=1 action_type=7 tower_id=1 prev_tower_id=-1 gold_centi=7500->9500 tomes=0->0 food=1->0
tick_executed tick=1 action_count=1 actions=0:1:7 paused=false
""".strip().splitlines()


class TowersReplayTest(unittest.TestCase):
    def test_converts_the_runtime_cascades(self):
        records = towers_scenario.convert(TRACE)
        self.assertEqual(
            [record.split('"', 2)[1] for record in records],
            [
                "tower_built", "dup_added", "dup_added", "dup_removed", "aura_resolved",
                "timer_tick", "buff_applied", "buff_applied", "buff_purged", "buff_purged",
                "tower_sold",
            ],
        )
        self.assertIn("mapSize |-> 0", records[3])
        self.assertIn("trackedAfter |-> TRUE", records[4])
        self.assertIn('caster |-> "ext"', records[7])
        self.assertIn('tick |-> 1', records[-1])

    def test_rejects_partial_malformed_and_out_of_order_logs(self):
        reordered = TRACE.copy()
        reordered[20], reordered[21] = reordered[21], reordered[20]
        malformed = [line.replace("selected_index=2", "selected_index=no") for line in TRACE]
        wrong_caster = [line.replace("caster_uid=1 cause=caster_tree_exit",
                                     "caster_uid=2 cause=caster_tree_exit") for line in TRACE]
        for lines in (TRACE[:-1], reordered, malformed, wrong_caster, [*TRACE, TRACE[-1]]):
            with self.subTest(lines=lines), self.assertRaises(ValueError):
                towers_scenario.convert(lines)

    def test_keeps_observed_sizes_for_tlc_to_check(self):
        corrupted = [
            line.replace("buff_list_size=3", "buff_list_size=8")
            if line.startswith("unit_buff_added target_uid=3 buff_type=-slow ") else line
            for line in TRACE
        ]
        self.assertIn("listSize |-> 8", towers_scenario.convert(corrupted)[6])


if __name__ == "__main__":
    unittest.main()
