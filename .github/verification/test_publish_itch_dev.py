import hashlib
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import Mock
from zipfile import ZipFile

from publish_itch_dev import CHANNELS, TARGET, DevUploadError, upload


class ItchDevUploadTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.dist = self.root / "dist"
        self.dist.mkdir()
        self.butler = self.root / "butler"
        self.butler.touch()
        self.env = {
            "GITHUB_EVENT_NAME": "schedule",
            "GITHUB_REF": "refs/heads/main",
            "GITHUB_SHA": "a" * 40,
            "ITCH_DEV_ENABLED": "true",
            "ITCH_DEV_TARGET": TARGET,
            "BUTLER_API_KEY": "fake-test-key",
            "GH_TOKEN": "not-for-butler",
        }
        for name in CHANNELS:
            with ZipFile(self.dist / name, "w") as archive:
                archive.writestr("sample.txt", name)
        self.manifest()
        self.runner = Mock()

    def manifest(self):
        (self.dist / "SHA256SUMS").write_text("".join(
            f"{hashlib.sha256((self.dist / name).read_bytes()).hexdigest()}  {name}\n"
            for name in CHANNELS), encoding="ascii")

    def test_exact_four_dev_pushes(self):
        upload(self.dist, self.butler, self.env, self.runner)
        self.assertEqual(self.runner.call_count, 4)
        for call, (name, channel) in zip(self.runner.call_args_list, CHANNELS.items()):
            args = call.args[0]
            self.assertEqual(args[:4], [str(self.butler), "push", str(self.dist / name),
                                         f"{TARGET}:{channel}"])
            self.assertIn("--hidden", args)
            self.assertIn("--if-changed", args)
            self.assertRegex(args[-1], r"^nightly-a{12}-[0-9a-f]{12}$")
            self.assertNotIn("fake-test-key", " ".join(args))
            self.assertNotIn("GH_TOKEN", call.kwargs["env"])
            self.assertEqual(call.kwargs["env"]["BUTLER_API_KEY"], "fake-test-key")

    def test_disabled_manual_pr_branch_and_public_target_never_upload(self):
        for name, value in (
            ("GITHUB_EVENT_NAME", "workflow_dispatch"),
            ("GITHUB_EVENT_NAME", "pull_request"),
            ("GITHUB_EVENT_NAME", "push"),
            ("GITHUB_REF", "refs/heads/other"),
            ("ITCH_DEV_ENABLED", ""),
            ("ITCH_DEV_ENABLED", "false"),
            ("ITCH_DEV_TARGET", "praytic/youtd2"),
            ("ITCH_DEV_TARGET", ""),
            ("GITHUB_SHA", "main"),
            ("BUTLER_API_KEY", ""),
        ):
            with self.subTest(name=name, value=value):
                with self.assertRaises(DevUploadError):
                    upload(self.dist, self.butler, self.env | {name: value}, self.runner)
        self.runner.assert_not_called()

    def test_late_archive_corruption_prevents_all_uploads(self):
        (self.dist / "web.zip").write_bytes(b"incorrect")
        with self.assertRaises(DevUploadError):
            upload(self.dist, self.butler, self.env, self.runner)
        self.runner.assert_not_called()

    def test_unexpected_archive_prevents_all_uploads(self):
        (self.dist / "extra.zip").touch()
        with self.assertRaises(DevUploadError):
            upload(self.dist, self.butler, self.env, self.runner)
        self.runner.assert_not_called()

    def test_missing_manifest_entry_prevents_all_uploads(self):
        p = self.dist / "SHA256SUMS"
        p.write_text(p.read_text().splitlines()[0] + "\n")
        with self.assertRaises(DevUploadError):
            upload(self.dist, self.butler, self.env, self.runner)
        self.runner.assert_not_called()

    def test_duplicate_manifest_entry_prevents_all_uploads(self):
        p = self.dist / "SHA256SUMS"
        p.write_text(p.read_text() + p.read_text().splitlines()[0] + "\n")
        with self.assertRaises(DevUploadError):
            upload(self.dist, self.butler, self.env, self.runner)
        self.runner.assert_not_called()

    def test_failed_upload_stops_remaining_channels(self):
        self.runner.side_effect = subprocess.CalledProcessError(1, "butler")
        with self.assertRaisesRegex(DevUploadError, "windows-dev"):
            upload(self.dist, self.butler, self.env, self.runner)
        self.assertEqual(self.runner.call_count, 1)


if __name__ == "__main__":
    unittest.main()
