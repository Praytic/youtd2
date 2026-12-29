#!/usr/bin/env python3
"""Publish already verified archives to the separate itch.io development project."""

import argparse
import hashlib
import os
from pathlib import Path
import re
import subprocess
import sys
from zipfile import BadZipFile, ZipFile

TARGET = "praytic/youtd2-dev"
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


def upload(dist, butler, environment, runner=subprocess.run):
    if not (environment.get("GITHUB_EVENT_NAME") == "schedule"
            and environment.get("GITHUB_REF") == "refs/heads/main"
            and environment.get("ITCH_DEV_ENABLED") == "true"):
        raise DevUploadError("Only opted-in scheduled main builds may upload")
    if environment.get("ITCH_DEV_TARGET") != TARGET:
        raise DevUploadError("Development target is not explicitly configured")
    sha = environment.get("GITHUB_SHA", "")
    if not re.fullmatch(r"[0-9a-f]{40}", sha):
        raise DevUploadError("Invalid verified commit")
    key = environment.get("BUTLER_API_KEY", "")
    if not key.strip():
        raise DevUploadError("Missing itch-dev environment secret")
    if not butler.is_file() or butler.is_symlink():
        raise DevUploadError("Pinned butler is unavailable")
    if dist.is_symlink() or not dist.is_dir():
        raise DevUploadError("Missing staged archives")
    manifest_sha = verify_archives(dist)
    version = f"nightly-{sha[:12]}-{manifest_sha[:12]}"
    # All archives have passed integrity checks before the first external call.
    # Existing channels retain their visibility; the separate target must
    # remain restricted/private. The --hidden flag protects new channels.
    child_env = {"BUTLER_API_KEY": key, "PATH": environment.get("PATH", "/usr/bin:/bin"),
                 "HOME": environment.get("HOME", "/tmp")}
    for name, channel in CHANNELS.items():
        try:
            runner([str(butler), "push", str(dist / name), f"{TARGET}:{channel}",
                    "--hidden", "--if-changed", "--userversion", version],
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
