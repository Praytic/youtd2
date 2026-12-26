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
            expected = set()
            for family in event_coverage.FAMILIES:
                cases = ["", *event_coverage.variants(family)[1]]
                if family == "Session":
                    cases.append("online")
                for case in cases:
                    path = root / f"{family.lower()}-abc" / case
                    path.mkdir(parents=True, exist_ok=True)
                    (path / "sim_trace.log").write_text("test_event x=1\n")
                    expected.add(f"{family}/{case or 'default'}")
            # Artifacts for retired or stale scenarios do not count.
            retired = root / "towers-abc/parasite"
            retired.mkdir()
            (retired / "sim_trace.log").write_text("invented x=1\n")
            recorded = event_coverage.coverage(root, "abc")
            self.assertNotIn("invented", recorded)
            # Undeclared signals in a required scenario must still be detected.
            current = root / "towers-abc/sim_trace.log"
            current.write_text("test_event x=1\ninvented x=1\n")
            self.assertEqual(["Towers/default"], event_coverage.coverage(root, "abc")["invented"])
            current.write_text("test_event x=1\n")
            observed = event_coverage.coverage(root, "abc")["test_event"]
            self.assertCountEqual(observed, expected)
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
