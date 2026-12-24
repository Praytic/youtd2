import unittest

from regeneration_scenario import convert


# Expected Godot recorder output. The runtime matrix records it afresh.
TRACE = """\
creep_regeneration_applied target_uid=1 creep_size=0 overall_health=10000.0 bonus=0.0->500.0
creep_regeneration_applied target_uid=2 creep_size=1 overall_health=20000.0 bonus=10.0->10.0
creep_regeneration_applied target_uid=3 creep_size=2 overall_health=10000.0 bonus=-5.0->245.0
creep_regeneration_applied target_uid=4 creep_size=3 overall_health=20000.0 bonus=0.0->570.0
creep_regeneration_applied target_uid=5 creep_size=4 overall_health=10000.0 bonus=10.0->230.0
creep_regeneration_applied target_uid=6 creep_size=5 overall_health=20000.0 bonus=-5.0->135.0
creep_regeneration_applied target_uid=7 creep_size=6 overall_health=10000.0 bonus=10.0->10.0
""".splitlines()


class RegenerationReplayTest(unittest.TestCase):
    def test_all_sizes_and_prior_bonus(self):
        records = convert(TRACE)
        self.assertEqual(len(records), 7)
        self.assertEqual(records[1], "[size |-> 1, hp |-> 20000, prior |-> 10, bonus |-> 10]")
        self.assertEqual(records[2], "[size |-> 2, hp |-> 10000, prior |-> -5, bonus |-> 245]")

    def test_wrong_output_reaches_tlc(self):
        corrupt = TRACE.copy()
        corrupt[1] = corrupt[1].replace("->10.0", "->1010.0")
        self.assertIn("bonus |-> 1010", convert(corrupt)[1])

    def test_malformed_missing_and_reordered_input(self):
        corruptions = (
            [], TRACE[:-1], TRACE + TRACE[:1],
            TRACE[1:] + TRACE[:1],
            [TRACE[0].replace("10000.0", "5000.0")] + TRACE[1:],
            [TRACE[0].replace("500.0", "500.01")] + TRACE[1:],
        )
        for trace in corruptions:
            with self.subTest(trace=trace), self.assertRaises(ValueError):
                convert(trace)
