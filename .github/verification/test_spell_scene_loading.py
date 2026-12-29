"""Regression for export-time circular loading of inherited spell scenes."""
from pathlib import Path
import re
import shutil
import subprocess
from tempfile import TemporaryDirectory
import unittest


ROOT = Path(__file__).resolve().parents[2]
SPELL_TYPE = ROOT / "src/spells/spell_type.gd"
SPELLS = (
    "spell_blizzard", "spell_chain_lightning", "spell_forked_lightning", "spell_swarm",
)


class SpellSceneLoadingTest(unittest.TestCase):
    def test_spell_registry_has_all_four_scenes_without_eager_preloads(self):
        source = SPELL_TYPE.read_text()
        expected = ["res://src/spells/" + name + ".tscn" for name in SPELLS]
        registry = re.search(r"const _spell_scene_paths: Dictionary = \{.*?\n\}", source, re.S)
        self.assertIsNotNone(registry)
        self.assertEqual(re.findall(r'"(res://[^"]+\.tscn)"', registry[0]), expected)
        self.assertNotIn("preload(", registry[0])
        self.assertIn("_get_spell_scene(_spell_name)", source)
        for path in expected:
            self.assertTrue((ROOT / path.removeprefix("res://")).is_file())

    @unittest.skipUnless(shutil.which("godot"), "Godot 4.3 not installed")
    def test_load_inherited_scene_first_then_instantiate_and_cache_all_spells(self):
        source = SPELL_TYPE.read_text()
        # Use the actual registry and lookup from production, isolating only the
        # resource-loading dependency from assets and the gameplay simulation.
        registry = re.search(r"const _spell_scene_paths: Dictionary = \{.*?\n\}", source, re.S)[0]
        cache = re.search(r"^static var _spell_scene_cache:.*$", source, re.M)[0]
        enum = re.search(r"^enum Name \{.*?\n\}", source, re.M | re.S)[0]
        lookup = re.search(r"^static func _get_spell_scene\(.*?(?=\n\n\nfunc )", source, re.M | re.S)[0]
        with TemporaryDirectory() as scratch:
            project = Path(scratch)
            spells = project / "src/spells"
            spells.mkdir(parents=True)
            (project / "project.godot").write_text('config_version=5\n[application]\nconfig/name="Spell loading"\n')
            (spells / "spell_type.gd").write_text(
                "class_name SpellType extends Node\n" + enum + "\n"
                "class SpellData:\n\tvar damage: float = 0.0\n" + registry + "\n"
                + cache + "\n" + lookup + "\n"
            )
            (spells / "spell_dummy.gd").write_text(
                "class_name SpellDummy extends Node\n"
                "func apply(_data: SpellType.SpellData):\n\tpass\n"
            )
            (spells / "spell_dummy.tscn").write_text(
                '[gd_scene load_steps=2 format=3]\n'
                '[ext_resource type="Script" path="res://src/spells/spell_dummy.gd" id="1"]\n'
                '[node name="SpellDummy" type="Node"]\nscript = ExtResource("1")\n'
            )
            for name in SPELLS:
                (spells / f"{name}.gd").write_text(
                    "extends SpellDummy\nfunc apply(_data: SpellType.SpellData):\n\tpass\n"
                )
                # Preserve the same inherited scene and attached-script dependency.
                (spells / f"{name}.tscn").write_text(
                    '[gd_scene load_steps=3 format=3]\n\n'
                    '[ext_resource type="PackedScene" path="res://src/spells/spell_dummy.tscn" id="1"]\n'
                    f'[ext_resource type="Script" path="res://src/spells/{name}.gd" id="2"]\n\n'
                    '[node name="Spell" instance=ExtResource("1")]\nscript = ExtResource("2")\n'
                )
            (project / "check.gd").write_text(
                'extends SceneTree\n'
                'func _initialize():\n'
                '\tvar path = OS.get_cmdline_user_args()[0]\n'
                '\tvar first = load(path)\n'
                '\tassert(first is PackedScene and first.can_instantiate())\n'
                '\tvar registry = load("res://src/spells/spell_type.gd")\n'
                '\tfor i in range(4):\n'
                '\t\tvar scene = registry._get_spell_scene(i)\n'
                '\t\tassert(scene is PackedScene and scene.can_instantiate())\n'
                '\t\tassert(scene == registry._get_spell_scene(i))\n'
                '\t\tvar node = scene.instantiate()\n'
                '\t\tassert(node.get_script() != null)\n'
                '\t\tnode.free()\n'
                '\tquit(0)\n'
            )
            def check(*arguments):
                result = subprocess.run(
                    ["godot", "--headless", "--path", str(project), *arguments],
                    stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                    text=True, timeout=30,
                )
                self.assertEqual(result.returncode, 0, result.stdout)
                self.assertNotRegex(result.stdout, r"(?m)^\s*(?:SCRIPT )?ERROR:")
            check("--import")
            for name in SPELLS:
                with self.subTest(name=name):
                    check("--script", "res://check.gd", "--", f"res://src/spells/{name}.tscn")


if __name__ == "__main__":
    unittest.main()
