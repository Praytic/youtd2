import unittest

from arcanebook_scenario import convert


CAPTURE = """arcane_book_tomes_awarded player_id=1 item_uid=1 tomes=999988->999996
balance_clamped player_id=1 balance=tomes requested=1000004 clamped=999999
arcane_book_tomes_awarded player_id=1 item_uid=2 tomes=999996->999999
balance_clamped player_id=1 balance=tomes requested=1000007 clamped=999999
arcane_book_tomes_awarded player_id=1 item_uid=3 tomes=999999->999999""".splitlines()


class ArcaneBookTraceTest(unittest.TestCase):
    def test_projects_exact_balances(self):
        self.assertEqual(convert(CAPTURE), [
            "[before |-> 999988, after |-> 999996]",
            "[before |-> 999996, after |-> 999999]",
            "[before |-> 999999, after |-> 999999]",
        ])

    def test_preserves_bad_award_for_tlc(self):
        lines = CAPTURE.copy()
        lines[0] = lines[0].replace("999996", "999995")
        self.assertIn("after |-> 999995", convert(lines)[0])

    def test_rejects_incomplete_and_duplicate_records(self):
        for lines in (CAPTURE[:-1], CAPTURE + [CAPTURE[-1]], [CAPTURE[2], *CAPTURE[1:]]):
            with self.subTest(lines=lines), self.assertRaises(ValueError):
                convert(lines)

    def test_rejects_bad_clamp_observations(self):
        for old, new in (("1000004", "1000003"), ("clamped=999999", "clamped=999998")):
            lines = CAPTURE.copy()
            lines[1] = lines[1].replace(old, new)
            with self.subTest(lines=lines), self.assertRaises(ValueError):
                convert(lines)


if __name__ == "__main__":
    unittest.main()
