import unittest

from economy_scenario import convert


CAPTURE = """stash_changed player_id=1 tower_id=1 count=1
stash_changed player_id=1 tower_id=439 count=1
stash_changed player_id=1 tower_id=277 count=1
tower_lifecycle_action_executed player_id=1 action_type=4 tower_uid=1 tower_id=1 tier=1 family=1 level=0 preceding_uid=-1
economy_action_executed player_id=1 action_type=4 tower_id=1 prev_tower_id=-1 gold_centi=15000->12000 tomes=29->29 food=0->2
economy_action_rejected player_id=1 action_type=4 tower_id=439 prev_tower_id=-1 gold_centi=12000 tomes=29 food=2
tower_lifecycle_action_executed player_id=1 action_type=4 tower_uid=2 tower_id=277 tier=1 family=277 level=0 preceding_uid=-1
economy_action_executed player_id=1 action_type=4 tower_id=277 prev_tower_id=-1 gold_centi=12000->2000 tomes=29->25 food=2->5
tower_lifecycle_action_executed player_id=1 action_type=7 tower_uid=1 tower_id=1 tier=1 family=1 level=0 preceding_uid=-1
economy_action_executed player_id=1 action_type=7 tower_id=1 prev_tower_id=-1 gold_centi=2000->3500 tomes=25->25 food=5->3
wave_income_paid player_id=1 level=1 upkeep=22 interest=2 gold_centi=5500->7900
economy_action_executed player_id=1 action_type=17 tower_id=-1 prev_tower_id=-1 gold_centi=7900->7900 tomes=33->13 food=3->3
""".splitlines()


class EconomyTraceTest(unittest.TestCase):
    def test_projects_recorded_values(self):
        records = convert(CAPTURE)
        self.assertEqual(len(records), 6)
        self.assertIn('kind |-> "B1"', records[2])
        self.assertIn("goldBefore |-> 12, goldAfter |-> 2", records[2])
        self.assertIn("tomesBefore |-> 9, tomesAfter |-> 5", records[2])
        self.assertIn("foodBefore |-> 2, foodAfter |-> 5", records[2])
        self.assertIn("goldBefore |-> 12, goldAfter |-> 12", records[1])
        self.assertIn("goldBefore |-> 2, goldAfter |-> 3", records[3])
        self.assertIn("goldBefore |-> 5, goldAfter |-> 7", records[4])
        self.assertIn("tomesBefore |-> 5, tomesAfter |-> 7", records[4])
        self.assertIn("tomesBefore |-> 7, tomesAfter |-> 5", records[5])

    def test_preserves_bad_balance_for_tlc(self):
        lines = CAPTURE.copy()
        lines[7] = lines[7].replace("12000->2000", "12000->3000")
        self.assertIn("goldBefore |-> 12, goldAfter |-> 3", convert(lines)[2])

    def test_rejects_rounding_drift(self):
        for old, new in (("12000->2000", "12000->2001"), ("upkeep=22", "upkeep=23")):
            with self.subTest(field=old), self.assertRaises(ValueError):
                convert([line.replace(old, new) for line in CAPTURE])

    def test_rejects_truncation_extra_line_and_reordering(self):
        reordered = CAPTURE.copy()
        reordered[4], reordered[7] = reordered[7], reordered[4]
        for lines in (CAPTURE[:-1], CAPTURE + ["trailing"], reordered):
            with self.subTest(lines=lines), self.assertRaises(ValueError):
                convert(lines)

    def test_rejects_partial_line_and_unmapped_tower(self):
        for old, new in (("food=0->2", "food=0->"), ("tower_id=1", "tower_id=99")):
            lines = CAPTURE.copy()
            lines[4] = lines[4].replace(old, new)
            with self.subTest(new=new), self.assertRaises(ValueError):
                convert(lines)


if __name__ == "__main__":
    unittest.main()
