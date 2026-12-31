#!/usr/bin/env python3
"""Publish already verified archives to the separate itch.io development project."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
from zipfile import BadZipFile, ZipFile

TARGET = "praytic/youtd2-test"
CHANNELS = {
    "windows.zip": "windows-dev",
    "linux.zip": "linux-dev",
    "macos.zip": "mac-dev",
    "web.zip": "web-dev",
}


class DevUploadError(Exception):
    pass


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def verify_archives(dist):
    manifest = dist / "SHA256SUMS"
    if manifest.is_symlink() or not manifest.is_file():
        raise DevUploadError("Missing trusted archive manifest")
    hashes = {}
    for line in manifest.read_text(encoding="ascii").splitlines():
        match = re.fullmatch(r"([0-9a-f]{64}) [ *](windows|linux|macos|web)\.zip", line)
        if not match:
            raise DevUploadError("Invalid archive manifest entry")
        name = match[2] + ".zip"
        if name in hashes:
            raise DevUploadError("Duplicate archive manifest entry")
        hashes[name] = match[1]
    if set(hashes) != set(CHANNELS):
        raise DevUploadError("Manifest must contain all four archives")
    if set(p.name for p in dist.iterdir()) != set(CHANNELS) | {"SHA256SUMS"}:
        raise DevUploadError("Unexpected file in staged archive directory")
    for name, expected in hashes.items():
        path = dist / name
        if path.is_symlink() or not path.is_file() or digest(path) != expected:
            raise DevUploadError(f"Archive digest mismatch: {name}")
        with ZipFile(path) as archive:
            if not archive.namelist() or archive.testzip() is not None:
                raise DevUploadError(f"Archive integrity check failed: {name}")
    # Stable build version identifies both code and exact archive set.
    return digest(manifest)


def existing_channels(butler, child_env, runner):
    # Butler v15.32.0 exposes authenticated project channel status as JSON
    # lines; a missing channel is represented by its absence, not by an
    # authentication/network error. Never print the raw result or logs.
    try:
        result = runner([str(butler), "--json", "status", TARGET],
                        env=child_env, stdout=subprocess.PIPE,
                        stderr=subprocess.DEVNULL, text=True,
                        check=True, timeout=60)
        messages = [json.loads(line) for line in result.stdout.splitlines() if line.strip()]
        results = [message["value"] for message in messages
                   if isinstance(message, dict) and message.get("type") == "result"]
        if len(results) != 1 or results[0].get("target") != TARGET:
            raise ValueError("Unexpected target/status result")
        channels = results[0]["channels"]
        if not isinstance(channels, list):
            raise ValueError("Invalid channels")
        names = set()
        for channel in channels:
            name = channel["name"]
            if not isinstance(name, str) or not name or name in names:
                raise ValueError("Invalid or duplicate channel name")
            names.add(name)
        return names
    except (OSError, subprocess.SubprocessError, ValueError, KeyError, TypeError, AttributeError):
        raise DevUploadError("Could not verify existing development channels; no uploads made")


def upload(dist, butler, environment, runner=subprocess.run):
    event = environment.get("GITHUB_EVENT_NAME")
    allowed_event = event == "schedule" or (
        event == "workflow_dispatch" and environment.get("ITCH_DEV_MANUAL") == "true")
    if not (allowed_event
            and environment.get("GITHUB_REF") == "refs/heads/main"
            and environment.get("ITCH_DEV_ENABLED") == "true"):
        raise DevUploadError("Only opted-in scheduled or explicitly requested manual main builds may upload")
    if environment.get("ITCH_DEV_TARGET") != TARGET:
        raise DevUploadError("Development target is not explicitly configured")
    sha = environment.get("GITHUB_SHA", "")
    if not re.fullmatch(r"[0-9a-f]{40}", sha):
        raise DevUploadError("Invalid verified commit")
    key = environment.get("BUTLER_API_KEY", "")
    if not key.strip():
        raise DevUploadError("Missing development Butler key")
    if not butler.is_file() or butler.is_symlink():
        raise DevUploadError("Pinned butler is unavailable")
    if dist.is_symlink() or not dist.is_dir():
        raise DevUploadError("Missing staged archives")
    manifest_sha = verify_archives(dist)
    version = f"nightly-{sha[:12]}-{manifest_sha[:12]}"
    # All archives have passed integrity checks before the first external call.
    # Existing channels retain their visibility; the separately verified
    # restricted project is the access boundary. Butler rejects --hidden on
    # existing channels, so only newly created channels receive that flag.
    child_env = {"BUTLER_API_KEY": key, "PATH": environment.get("PATH", "/usr/bin:/bin"),
                 "HOME": environment.get("HOME", "/tmp")}
    known = existing_channels(butler, child_env, runner)
    for name, channel in CHANNELS.items():
        try:
            flags = ["--hidden"] if channel not in known else []
            runner([str(butler), "push", str(dist / name), f"{TARGET}:{channel}",
                    *flags, "--if-changed", "--userversion", version],
                   env=child_env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                   check=True, timeout=600)
        except (OSError, subprocess.SubprocessError):
            raise DevUploadError(f"Development upload failed: {channel}; check itch.io builds")
        print(f"Development channel {channel}: accepted or unchanged")
    print(f"All four development channels checked for {version}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--dist", type=Path, required=True)
    parser.add_argument("--butler", type=Path, required=True)
    args = parser.parse_args()
    try:
        upload(args.dist.absolute(), args.butler.absolute(), os.environ)
    except (DevUploadError, OSError, ValueError, BadZipFile) as error:
        # Report only the fixed safe message; never print credentials or raw CLI logs.
        print(str(error) if isinstance(error, DevUploadError) else "Archive validation failed",
              file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
