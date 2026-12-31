import hashlib
import json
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
        self.runner = Mock(return_value=self.status_result([]))

    @staticmethod
    def status_result(channels, target=TARGET):
        return subprocess.CompletedProcess(
            ["butler", "--json", "status", target], 0, stdout=json.dumps({
                "type": "result", "value": {"target": target,
                "channels": [{"name": name} for name in channels]}}) + "\n")

    def manifest(self):
        (self.dist / "SHA256SUMS").write_text("".join(
            f"{hashlib.sha256((self.dist / name).read_bytes()).hexdigest()}  {name}\n"
            for name in CHANNELS), encoding="ascii")

    def test_exact_four_dev_pushes(self):
        self.assertEqual(TARGET, "praytic/youtd2-test")
        upload(self.dist, self.butler, self.env, self.runner)
        self.assertEqual(self.runner.call_count, 5)
        self.assertEqual(self.runner.call_args_list[0].args[0],
                         [str(self.butler), "--json", "status", TARGET])
        for call, (name, channel) in zip(self.runner.call_args_list[1:], CHANNELS.items()):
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
            ("ITCH_DEV_TARGET", "praytic/yt2"),
            ("ITCH_DEV_TARGET", "praytic/youtd2-dev"),
            ("ITCH_DEV_TARGET", ""),
            ("GITHUB_SHA", "main"),
            ("BUTLER_API_KEY", ""),
        ):
            with self.subTest(name=name, value=value):
                with self.assertRaises(DevUploadError):
                    upload(self.dist, self.butler, self.env | {name: value}, self.runner)
        self.runner.assert_not_called()

    def test_explicit_manual_main_dev_upload(self):
        upload(self.dist, self.butler, self.env | {
            "GITHUB_EVENT_NAME": "workflow_dispatch", "ITCH_DEV_MANUAL": "true"
        }, self.runner)
        self.assertEqual(self.runner.call_count, 5)

    def test_manual_upload_still_requires_all_guards(self):
        manual = self.env | {"GITHUB_EVENT_NAME": "workflow_dispatch",
                             "ITCH_DEV_MANUAL": "true"}
        for name, value in (
            ("ITCH_DEV_MANUAL", "false"),
            ("GITHUB_EVENT_NAME", "pull_request"),
            ("GITHUB_EVENT_NAME", "push"),
            ("GITHUB_REF", "refs/heads/other"),
            ("ITCH_DEV_ENABLED", "false"),
            ("ITCH_DEV_TARGET", "praytic/yt2"),
        ):
            with self.subTest(name=name, value=value), self.assertRaises(DevUploadError):
                upload(self.dist, self.butler, manual | {name: value}, self.runner)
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
        self.runner.side_effect = [self.status_result([]), subprocess.CalledProcessError(1, "butler")]
        with self.assertRaisesRegex(DevUploadError, "windows-dev"):
            upload(self.dist, self.butler, self.env, self.runner)
        self.assertEqual(self.runner.call_count, 2)

    def test_second_nightly_uses_existing_channels_without_hidden(self):
        self.runner.return_value = self.status_result(list(CHANNELS.values()))
        upload(self.dist, self.butler, self.env, self.runner)
        self.assertEqual(self.runner.call_count, 5)
        for call in self.runner.call_args_list[1:]:
            self.assertNotIn("--hidden", call.args[0])
            self.assertIn("--if-changed", call.args[0])

    def test_partial_retry_only_creates_missing_channels_hidden(self):
        self.runner.return_value = self.status_result(["windows-dev", "linux-dev"])
        upload(self.dist, self.butler, self.env, self.runner)
        self.assertEqual(self.runner.call_count, 5)
        for call, channel in zip(self.runner.call_args_list[1:], CHANNELS.values()):
            self.assertEqual("--hidden" in call.args[0], channel in {"mac-dev", "web-dev"})

    def test_status_failure_and_wrong_target_prevent_pushes(self):
        cases = [
            subprocess.CalledProcessError(1, "butler"),
            self.status_result([], target="praytic/youtd2"),
            subprocess.CompletedProcess([], 0, stdout="not JSON"),
            subprocess.CompletedProcess([], 0, stdout='{"type":"log","message":"no result"}'),
        ]
        for case in cases:
            with self.subTest(case=type(case)):
                self.runner.reset_mock(return_value=True, side_effect=True)
                if isinstance(case, Exception):
                    self.runner.side_effect = case
                else:
                    self.runner.return_value = case
                with self.assertRaisesRegex(DevUploadError, "no uploads made"):
                    upload(self.dist, self.butler, self.env, self.runner)
                self.assertEqual(self.runner.call_count, 1)


if __name__ == "__main__":
    unittest.main()
