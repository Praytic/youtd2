import os
from pathlib import Path
import unittest

from lockstep_replay import check_trace
from multicrit_scenario import convert


CAPTURE = """attack_multicrit_resolved unit_uid=7 crit_count=0 crit_damage=1.5 ratio=1
attack_multicrit_resolved unit_uid=7 crit_count=1 crit_damage=1.5 ratio=1.5
attack_multicrit_resolved unit_uid=7 crit_count=3 crit_damage=1.5 ratio=2.5
attack_multicrit_resolved unit_uid=7 crit_count=2 crit_damage=1.75 ratio=2.5
attack_multicrit_resolved unit_uid=7 crit_count=3 crit_damage=0.75 ratio=0.25
attack_multicrit_resolved unit_uid=7 crit_count=4 crit_damage=0.5 ratio=0
""".splitlines()


def as_trace(lines):
    return "<<" + ",\n".join(convert(lines)) + ">>"


class MulticritReplayTests(unittest.TestCase):
    def test_preserves_observed_result_in_exact_quarter_units(self):
        records = convert(CAPTURE)
        self.assertEqual(len(records), 6)
        self.assertEqual(records[2], "[count |-> 3, critDamage |-> 6, ratio |-> 10]")
        self.assertEqual(records[4], "[count |-> 3, critDamage |-> 3, ratio |-> 1]")
        self.assertEqual(records[5], "[count |-> 4, critDamage |-> 2, ratio |-> 0]")

    def test_rejects_missing_extra_or_wrong_inputs(self):
        for lines in (
            CAPTURE[:-1], CAPTURE + [CAPTURE[-1]],
            [CAPTURE[1], CAPTURE[0], *CAPTURE[2:]],
            [line.replace("unit_uid=7", "unit_uid=8") for line in CAPTURE],
            [line.replace("crit_damage=1.75", "crit_damage=1.76") for line in CAPTURE],
            [line.replace("ratio=2.5", "ratio=2.51") for line in CAPTURE],
        ):
            with self.subTest(lines=lines), self.assertRaises(ValueError):
                convert(lines)

    def test_does_not_normalize_bad_ratio(self):
        bad = CAPTURE.copy()
        bad[2] = bad[2].replace("ratio=2.5", "ratio=3.25")
        self.assertIn("ratio |-> 13", convert(bad)[2])

    @unittest.skipUnless(os.getenv("TLA2TOOLS_JAR"), "TLC jar not configured")
    def test_tlc_accepts_capture_and_rejects_bad_additive_ratio(self):
        jar = Path(os.environ["TLA2TOOLS_JAR"])
        check_trace("Multicrit", as_trace(CAPTURE), jar)
        bad = CAPTURE.copy()
        bad[2] = bad[2].replace("ratio=2.5", "ratio=3.25")
        with self.assertRaisesRegex(ValueError, "TLC deadlock at record 3"):
            check_trace("Multicrit", as_trace(bad), jar)


if __name__ == "__main__":
    unittest.main()
