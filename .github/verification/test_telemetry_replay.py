"""Check the synthetic replay's wire boundaries and divergence diagnostic."""

from copy import deepcopy
import hashlib
from pathlib import Path
import tempfile
import unittest

from telemetry_replay import (
    ReplayError,
    asset_digest,
    compare_checkpoints,
    replace_once,
    reconstruct_pilot,
)
from test_telemetry_contract import synthetic_match


def fixture():
    match = synthetic_match()
    match["last_tick"] = 180
    match["checkpoints"] = [{"tick": tick, "state_sha256": "d" * 64} for tick in range(181)]
    return match


class TelemetryReplayTest(unittest.TestCase):
    def test_requires_full_synthetic_window_even_with_valid_endpoints(self):
        from json import loads
        self.assertEqual(loads(reconstruct_pilot(fixture())), fixture())
        for version in ("short", "gap"):
            recorded = fixture()
            if version == "short":
                recorded["last_tick"] = 11
                recorded["checkpoints"] = recorded["checkpoints"][:12]
            else:
                del recorded["checkpoints"][60]
            with self.assertRaisesRegex(ReplayError, "181-tick"):
                reconstruct_pilot(recorded)

    def test_checks_first_divergence(self):
        recorded = fixture()["checkpoints"]
        replayed = deepcopy(recorded)
        replayed[2]["state_sha256"] = "e" * 64
        replayed[3]["state_sha256"] = "f" * 64
        with self.assertRaisesRegex(ReplayError, "^state diverged at tick 2$"):
            compare_checkpoints(recorded, replayed, 180)

    def test_asset_digest_is_sorted_and_uses_paths(self):
        with tempfile.TemporaryDirectory() as directory:
            project = Path(directory)
            assets = project / "assets"
            assets.mkdir()
            (assets / "b").write_bytes(b"B")
            (assets / "a").write_bytes(b"A")
            lines = []
            for name in ("a", "b"):
                digest = hashlib.sha256(name.upper().encode()).hexdigest()
                lines.append(f"{digest}  assets/{name}\n")
            expected = hashlib.sha256("".join(lines).encode()).hexdigest()
            self.assertEqual(asset_digest(project), expected)
            (assets / "a").rename(assets / "c")
            self.assertNotEqual(asset_digest(project), expected)

    def test_instrumentation_requires_exactly_one_anchor(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "example.gd"
            for source in ("other", "hook hook"):
                path.write_text(source)
                with self.assertRaises(ReplayError):
                    replace_once(path, "hook", "new_hook")
                self.assertEqual(path.read_text(), source)
            path.write_text("one hook")
            replace_once(path, "hook", "new_hook")
            self.assertEqual(path.read_text(), "one new_hook")


if __name__ == "__main__":
    unittest.main()
