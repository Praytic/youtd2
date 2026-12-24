from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

import event_coverage
from record_lockstep import check_errors


class EventCoverageTest(unittest.TestCase):
    def test_unseen_and_unknown_signals_fail(self):
        with self.assertRaisesRegex(ValueError, "balance_clamped.*unknown signals.*invented"):
            event_coverage.report({"invented": ["Economy/default"]})

    def test_ignores_stale_artifacts_and_requires_each_case(self):
        with TemporaryDirectory() as root:
            root = Path(root)
            for family in event_coverage.FAMILIES:
                for case in ["", "online", *event_coverage.variants(family)[1]]:
                    path = root / f"{family.lower()}-abc" / case
                    path.mkdir(parents=True, exist_ok=True)
                    (path / "sim_trace.log").write_text("test_event x=1\n")
            self.assertEqual(len(event_coverage.coverage(root, "abc")["test_event"]), 13)
            with self.assertRaises(FileNotFoundError):
                event_coverage.coverage(root, "other")
            (root / "waves-abc/failed/sim_trace.log").write_text("")
            with self.assertRaisesRegex(ValueError, "Empty trace"):
                event_coverage.coverage(root, "abc")

    def test_only_exact_expected_diagnostics_pass(self):
        error = "ERROR: expected\n"
        self.assertTrue(check_errors(error, ("expected",)))
        for log in ("", error * 2, error + "SCRIPT ERROR: unexpected", "SCRIPT " + error):
            with self.subTest(log=log):
                self.assertFalse(check_errors(log, ("expected",)))
