import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch
from zipfile import ZipFile

import package_game


WEB_HTML = (
    '<script src="index.js"></script><script>\n'
    'const GODOT_CONFIG = {"fileSizes":{"index.pck":0,"index.wasm":0}};\n'
    '</script><video src="loading_screen.mp4"></video>'
    '<img src="loading_screen.png">'
)
MAC_APP = "You TD 2.app"
MAC_FRAMEWORK = "webrtc.framework"
MAC_LIBRARY = f"{MAC_FRAMEWORK}/webrtc.dylib"
DESCRIPTOR = """
[configuration]
entry_symbol = "webrtc_extension_init"

[libraries]
linux.release.x86_64 = "lib/webrtc.so"
windows.release.x86_64 = "lib/webrtc.dll"
macos.release = "lib/webrtc.framework"
"""


class PackageGameTest(unittest.TestCase):
    def setUp(self):
        self.scratch = TemporaryDirectory()
        self.addCleanup(self.scratch.cleanup)
        self.root = Path(self.scratch.name)
        self.project = self.root / "project"
        self.output = self.root / "dist"
        for name in package_game.INPUTS:
            self.write(self.project, name, b"fixture")
        self.write(self.project, package_game.CLIENT_CONFIG,
                   b"key,value\nsocket.server_key,public\nice.username,public\nice.credential,public\n")
        extension = self.project / "webrtc" / "addons" / "webrtc"
        self.write(extension, "webrtc.gdextension", DESCRIPTOR.encode())
        self.write(extension, "lib/webrtc.so", b"\x7fELF")
        self.write(extension, "lib/webrtc.dll", b"MZ")
        self.write(extension, f"lib/{MAC_LIBRARY}", b"\xca\xfe\xba\xbe")
        self.write(extension, f"lib/{MAC_FRAMEWORK}/Resources/Info.plist", b"plist")

    @staticmethod
    def write(directory, name, contents):
        path = directory / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(contents)
        return path

    def fake_godot(self, _godot, _project, _stage, *arguments):
        if arguments == ("--version",):
            return b"4.3.stable.official.77dcf97d8\n"
        if arguments[-1] == "--import":
            return b""
        platform, target = arguments[-2:]
        target = Path(target)
        if platform == "macos":
            with ZipFile(target, "w") as archive:
                archive.writestr(f"{MAC_APP}/Contents/MacOS/You TD 2", b"\xca\xfe\xba\xbe")
                archive.writestr(f"{MAC_APP}/Contents/Resources/You TD 2.pck", b"GDPC")
                archive.writestr(f"{MAC_APP}/Contents/Info.plist", b"plist")
                archive.writestr(f"{MAC_APP}/Contents/Frameworks/{MAC_LIBRARY}", b"\xca\xfe\xba\xbe")
                archive.writestr(
                    f"{MAC_APP}/Contents/Frameworks/{MAC_FRAMEWORK}/Resources/Info.plist", b"plist"
                )
        elif platform == "web":
            contents = {"index.html": WEB_HTML.encode(), "index.pck": b"GDPC",
                        "index.wasm": b"\0asm", "index.side.wasm": b"\0asm"}
            for name in package_game.WEB_REQUIRED:
                if name != "full-size.html" and name not in package_game.WEB_MEDIA:
                    self.write(target.parent, name, contents.get(name, b"fixture"))
        else:
            magic = b"MZ" if platform == "windows" else b"\x7fELF"
            library = "webrtc.dll" if platform == "windows" else "webrtc.so"
            target.write_bytes(magic)
            target.chmod(0o755)
            self.write(target.parent, "YouTD2.pck", b"GDPC")
            self.write(target.parent, library, magic)
            self.write(target.parent, ".env", b"never package this")
        return b""

    def package(self, runner):
        with patch.object(package_game, "run_godot", side_effect=runner):
            package_game.package_game(Path("godot"), self.project, self.output)

    def test_packages_four_exports_and_excludes_unexpected_desktop_files(self):
        self.package(self.fake_godot)
        self.assertEqual(
            {path.name for path in self.output.iterdir()},
            {f"{platform}.zip" for platform in package_game.EXPORTS},
        )
        with ZipFile(self.output / "linux.zip") as archive:
            self.assertEqual(set(archive.namelist()), {"YouTD2.x86_64", "YouTD2.pck", "webrtc.so"})
            self.assertTrue((archive.getinfo("YouTD2.x86_64").external_attr >> 16) & 0o100)
        with ZipFile(self.output / "web.zip") as archive:
            self.assertEqual(set(archive.namelist()), set(package_game.WEB_REQUIRED))
            html = archive.read("index.html").decode()
            config = json.loads(html.split("const GODOT_CONFIG = ")[1].split(";")[0])
            self.assertEqual(config["fileSizes"], {"index.pck": 4, "index.wasm": 4})
            self.assertEqual(archive.read("full-size.html"), html.encode())

    def test_export_error_summary_is_redacted_and_preserves_failure(self):
        from subprocess import CompletedProcess

        raw = (b"ERROR: unable to load resource res://assets/secrets/private-value.csv\n"
               b"   at: load (core/io/resource_loader.cpp:42)\n"
               b"SCRIPT ERROR: private credentials secret123\n"
               b"   at: private_func (res://private/user-file.gd:7)\n")
        with patch.object(package_game.subprocess, "run",
                          return_value=CompletedProcess([], 0, raw)):
            with self.assertRaises(package_game.PackageError) as result:
                package_game.run_godot("godot", self.project, "windows release export")
        diagnostic = str(result.exception)
        self.assertIn("exit 0", diagnostic)
        self.assertIn("errors=2", diagnostic)
        self.assertIn("resource-load=1", diagnostic)
        self.assertIn("script=1", diagnostic)
        self.assertIn("core/io/resource_loader.cpp:42", diagnostic)
        for private in ("private-value", "secret123", "private_func", "user-file"):
            self.assertNotIn(private, diagnostic)

    def test_known_script_sites_and_unknown_values_are_separated(self):
        raw = (b"SCRIPT ERROR: Parse Error: TOP_SECRET\n"
               b"   at: GDScript::reload (res://src/known.gd:17)\n"
               b"ERROR: Failed to load script \"res://src/known.gd\" with error TOP_SECRET\n"
               b"   at: load (core/io/resource_loader.cpp:283)\n"
               b"ERROR: Failed loading resource: res://assets/image.png\n"
               b"ERROR: Failed loading resource: res://assets/secrets/secrets.csv\n"
               b"ERROR: Failed to load script res://src/known.gd.PRIVATE_TOKEN\n"
               b"ERROR: Failed to load script res://untracked/private.gd\n")
        summary = package_game.godot_error_summary(
            raw, (b"src/known.gd", b"assets/image.png"))
        self.assertIn("errors=6", summary)
        self.assertIn("src/known.gd:17", summary)
        self.assertIn("assets/image.png", summary)
        self.assertIn("parse-error", summary)
        self.assertIn("failed-script-load", summary)
        for private in ("TOP_SECRET", "PRIVATE_TOKEN", "secrets.csv", "private.gd"):
            self.assertNotIn(private, summary)

    def test_tracked_resource_allowlist_excludes_secret_and_untracked_paths(self):
        tracked = (b"src/known.gd\0tools/test.gd\0assets/image.png.import\0"
                   b"assets/secrets/secrets.csv.import\0assets/private.csv\0"
                   b"src/../private.gd\0webrtc/untracked.gd\0")
        with patch.object(package_game.subprocess, "check_output", return_value=tracked):
            self.assertEqual(package_game.tracked_diagnostic_paths(self.project),
                             (b"assets/image.png", b"src/known.gd", b"tools/test.gd"))

    def test_nonzero_exit_without_error_text_still_fails(self):
        from subprocess import CompletedProcess

        with patch.object(package_game.subprocess, "run",
                          return_value=CompletedProcess([], 2, b"private output")):
            with self.assertRaisesRegex(package_game.PackageError, "exit 2; errors=0"):
                package_game.run_godot("godot", self.project, "windows release export")

    def test_warnings_do_not_change_pass_fail_gate(self):
        from subprocess import CompletedProcess

        raw = b"WARNING: harmless output"
        with patch.object(package_game.subprocess, "run",
                          return_value=CompletedProcess([], 0, raw)):
            self.assertEqual(package_game.run_godot("godot", self.project, "export"), raw)

    def test_missing_exported_webrtc_fails_without_publishing(self):
        def runner(*args):
            result = self.fake_godot(*args)
            if args[-2] == "linux":
                Path(args[-1]).with_name("webrtc.so").unlink()
            return result

        with self.assertRaisesRegex(package_game.PackageError, "Linux|linux"):
            self.package(runner)
        self.assertFalse(self.output.exists())

    def test_missing_production_input_fails_before_invoking_godot(self):
        (self.project / "assets/misc/icob_min.png").unlink()
        with patch.object(package_game, "run_godot") as runner:
            with self.assertRaisesRegex(package_game.PackageError, "icob_min.png"):
                package_game.package_game(Path("godot"), self.project, self.output)
            runner.assert_not_called()

    def test_rejects_escaping_macos_archive_member(self):
        def runner(*args):
            result = self.fake_godot(*args)
            if args[-2] == "macos":
                with ZipFile(args[-1], "a") as archive:
                    archive.writestr("../escape", b"fixture")
            return result

        with self.assertRaisesRegex(package_game.PackageError, "Unsafe entry"):
            self.package(runner)
        self.assertFalse(self.output.exists())

    def test_requires_title_row_consumed_by_game(self):
        path = self.project / package_game.CLIENT_CONFIG
        path.write_bytes(path.read_bytes().split(b"\n", 1)[1])
        with self.assertRaisesRegex(package_game.PackageError, "CSV header"):
            self.package(self.fake_godot)

    def test_rejects_unexpected_client_config_keys_without_logging_values(self):
        config = self.project / package_game.CLIENT_CONFIG
        with config.open("ab") as stream:
            stream.write(b"unexpected_key,private_value\n")
        with self.assertRaisesRegex(package_game.PackageError, "^Invalid client configuration CSV$"):
            self.package(self.fake_godot)
        self.assertFalse(self.output.exists())

    def test_web_reimports_without_native_extension_and_restores_marker_on_failure(self):
        marker = self.project / "webrtc" / ".gdignore"
        imports = []

        def runner(*args):
            if args[-1] == "--import":
                imports.append(marker.is_file())
            if args[-2] == "web":
                self.assertTrue(marker.is_file())
                raise package_game.PackageError("Web export error")
            return self.fake_godot(*args)

        with self.assertRaisesRegex(package_game.PackageError, "Web export error"):
            self.package(runner)
        self.assertEqual(imports, [False, True])
        self.assertFalse(marker.exists())
        self.assertFalse(self.output.exists())


if __name__ == "__main__":
    unittest.main()
