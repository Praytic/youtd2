import json
from pathlib import Path
from subprocess import CompletedProcess, TimeoutExpired
from tempfile import TemporaryDirectory
from types import SimpleNamespace
import unittest
from unittest.mock import patch

import hazards


class HazardReportTests(unittest.TestCase):
    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.args = SimpleNamespace(output=self.root, jar="tlc.jar", godot="godot")
        where = patch.object(hazards, "HERE", self.root)
        where.start()
        self.addCleanup(where.stop)

    def test_missing_pilot_has_no_passing_result(self):
        self.assertEqual(hazards.measure("END-01", self.args)["status"], "inconclusive")

    @patch("hazards.subprocess.run")
    def test_distinguishes_stall_from_tool_error_or_truncated_results(self, run):
        (self.root / "wave_progress.py").touch()
        case = self.root / "WAVE-01"
        case.mkdir()
        report = case / "report.json"
        report.write_text(json.dumps(dict(constraint="WAVE-01", status="finding", detail="stall")))
        run.return_value = CompletedProcess([], 2)
        self.assertEqual(hazards.measure("WAVE-01", self.args)["status"], "finding")
        run.return_value = CompletedProcess([], 0)
        self.assertEqual(hazards.measure("WAVE-01", self.args)["status"], "error")
        report.write_text("{")
        self.assertEqual(hazards.measure("WAVE-01", self.args)["status"], "error")
        run.side_effect = TimeoutExpired([], 1)
        self.assertEqual(hazards.measure("WAVE-01", self.args)["status"], "error")
