import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
from subprocess import CompletedProcess

from wave_progress import MissingEvidence, liveness, observe


def example(missing=True):
    lines = []
    for player in (1, 2):
        lines.extend([f"wave_started player_id={player} level=1 source=first dropped=false",
                      f"creep_spawned player_id={player} level=1 creep_index=0 creep_count=2"])
    event = "creep_spawn_failed" if missing else "creep_spawned"
    lines += [f"{event} player_id=1 level=1 creep_index=1 creep_count=2",
              "creep_spawned player_id=2 level=1 creep_index=1 creep_count=2"]
    for elapsed, paused in [(1, "false"), (1, "true"), (1, "true"), (2, "false"), (3, "false")]:
        for player in (1, 2):
            index = 1 if missing and player == 1 else 2
            lines.append(f"spawn_sample player={player} level=1 index={index} state={index} "
                         f"stopped=true paused={paused} elapsed={elapsed}")
    return lines


class WaveProgressTests(unittest.TestCase):
    def test_follows_each_player_across_pause(self):
        self.assertEqual(observe(example(False), False), ({}, set()))
        self.assertEqual(observe(example(), True), ({1: 5}, {1}))

    def test_no_finding_on_partial_misaligned_or_unexpected_evidence(self):
        lines = example()
        for bad in (lines[:-1], lines[1:], lines + [lines[-1]], example(False), lines[:5] + lines[6:]):
            with self.assertRaises(MissingEvidence):
                observe(bad, True)
        for row, old, new in [(4, "index=1", "index=0"), (4, "level=1", "level=2"),
                              (8, "elapsed=1", "elapsed=2"), (10, "paused=true", "paused=false"),
                              (-2, "stopped=true", "stopped=false"), (-1, "player=2", "player=1"),
                              (-1, "state=2", "state=1")]:
            altered = lines.copy()
            altered[row] = altered[row].replace(old, new)
            with self.subTest(row=row), self.assertRaises(MissingEvidence):
                observe(altered, True)

    @patch("wave_progress.subprocess.run")
    def test_tlc_failure_is_not_a_counterexample(self, run):
        with tempfile.TemporaryDirectory() as tmp:
            for code in (0, 1, 13):
                run.return_value = CompletedProcess([], code, "Temporal properties were violated.")
                with self.assertRaises(RuntimeError):
                    liveness(Path("tools.jar"), Path(tmp), {1: 5})

    @unittest.skipUnless(os.environ.get("TLA2TOOLS_JAR"), "set TLA2TOOLS_JAR to run TLC")
    def test_progress_with_both_scenes(self):
        with tempfile.TemporaryDirectory() as tmp:
            self.assertTrue(liveness(Path(os.environ["TLA2TOOLS_JAR"]), Path(tmp), {}))
