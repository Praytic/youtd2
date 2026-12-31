"""Exercise the disposable sampler with Godot 4.3 and a minimal local scene."""
import json
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


HERE = Path(__file__).parent


class SamplerTest(unittest.TestCase):
    @unittest.skipUnless(shutil.which("godot"), "Godot is not installed")
    def test_wave_samples_and_output_bound(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            shutil.copyfile(HERE / "sampler.gd.in", root / "sampler.gd")
            (root / "project.godot").write_text('''config_version=5
[application]
config/name="Memory sampler test"
config/version="diagnostic-test-sha"
run/main_scene="res://driver.tscn"
[autoload]
SimBus="*res://sim_bus.gd"
PlayerManager="*res://player_manager.gd"
MemorySampler="*res://sampler.gd"
[rendering]
renderer/rendering_method="gl_compatibility"
''')
            (root / "sim_bus.gd").write_text('''extends Node
signal wave_started(player_id: int, level: int, source: String, dropped: bool)
signal local_game_outcome_observed(player_id: int, team_id: int, outcome: String, finished: bool, neverending: bool)
''')
            (root / "player_manager.gd").write_text('''extends Node
func get_local_player() -> Node:
\treturn self
func get_id() -> int:
\treturn 1
''')
            (root / "driver.tscn").write_text('''[gd_scene load_steps=2 format=3]
[ext_resource type="Script" path="res://driver.gd" id="1"]
[node name="Driver" type="Node"]
script = ExtResource("1")
''')
            (root / "driver.gd").write_text('''extends Node
func _ready() -> void:
\trun.call_deferred()
func run() -> void:
\tMemorySampler.set_process(false)
\tSimBus.wave_started.emit(1, 1, "first", false)
\tSimBus.wave_started.emit(1, 1, "timer", false)
\tSimBus.wave_started.emit(2, 2, "timer", false)
\tSimBus.wave_started.emit(1, 2, "timer", true)
\tMemorySampler._process(15.0)
\tSimBus.wave_started.emit(1, 2, "timer", false)
\tMemorySampler._reports = 599
\tMemorySampler._process(15.0)
\tMemorySampler._process(15.0)
\tSimBus.local_game_outcome_observed.emit(1, 1, "lost", true, false)
\tget_tree().quit()
''')
            result = subprocess.run(["godot", "--headless", "--path", str(root)],
                                    capture_output=True, text=True, timeout=30)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertNotIn("SCRIPT ERROR", result.stderr)
            self.assertNotIn("ERROR:", result.stderr)
            samples = [json.loads(line.removeprefix("WEB_MEMORY_DIAG "))
                       for line in result.stdout.splitlines() if line.startswith("WEB_MEMORY_DIAG ")]
            self.assertEqual([(s["wave"], s["phase"]) for s in samples], [
                (0, "startup"), (1, "wave_start"), (1, "heartbeat"),
                (1, "next_wave_boundary"), (2, "wave_start"), (2, "heartbeat")])
            for sample in samples:
                self.assertEqual(sample["build"], "diagnostic-test-sha")
                self.assertNotIn("wasm_bytes", sample["current"])
                for key, value in sample["current"].items():
                    if value is not None:
                        self.assertGreaterEqual(sample["sampled_peak"][key], value)


if __name__ == "__main__":
    unittest.main()
