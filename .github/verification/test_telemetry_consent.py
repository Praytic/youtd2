"""Test the isolated consent pilot with Godot and a mock web adapter."""

import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


PILOT = Path(__file__).resolve().parent / "telemetry_consent"
GODOT = next(
    (path for name in ("godot", "godot4", "godot-mono") if (path := shutil.which(name))),
    None,
)
NODE = shutil.which("node")


class TelemetryConsentTest(unittest.TestCase):
    @unittest.skipUnless(GODOT, "Godot is not installed")
    def test_godot_settings_and_consent(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            project = root / "project"
            project.mkdir()
            for source in PILOT.iterdir():
                if source.suffix in {".gd", ".godot", ".tscn"}:
                    shutil.copyfile(source, project / source.name)
            env = {
                "HOME": str(root), "PATH": os.environ["PATH"], "LANG": "C.UTF-8",
                "XDG_DATA_HOME": str(root / "data"),
                "XDG_CONFIG_HOME": str(root / "config"),
                "XDG_CACHE_HOME": str(root / "cache"),
            }
            result = subprocess.run(
                [GODOT, "--headless", "--path", str(project), "--script", "res://test_consent.gd"],
                env=env,
                capture_output=True,
                text=True,
                timeout=30,
            )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertNotIn("ERROR:", result.stderr)
        self.assertIn("Telemetry consent scenarios complete", result.stdout)

    @unittest.skipUnless(NODE, "Node is not installed")
    def test_web_deferred_mock_diagnostics(self):
        result = subprocess.run(
            [NODE, "--test", str(PILOT / "test_web_diagnostics.mjs")],
            capture_output=True,
            text=True,
            timeout=15,
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)


if __name__ == "__main__":
    unittest.main()
