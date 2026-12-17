#!/bin/sh
# One-time setup for the YouTD2 GDScript style gate.
#
# Usage: sh tools/setup_hooks.sh
#
# Points git at the committed hooks in .githooks/ and verifies that the
# gdstyle linter is available. Safe to re-run.

set -eu

cd "$(git rev-parse --show-toplevel)"

git config core.hooksPath .githooks
chmod +x .githooks/pre-commit
echo "git hooks path set to .githooks/"

if command -v "${GDSTYLE:-gdstyle}" >/dev/null 2>&1; then
	"${GDSTYLE:-gdstyle}" --version
	echo "gdstyle found — the pre-commit style gate is active."
else
	echo "WARNING: gdstyle not found on PATH." >&2
	echo "Install it from https://github.com/atelico/gdstyle/releases" >&2
	echo "(or set GDSTYLE=/path/to/gdstyle). Commits that touch .gd files" >&2
	echo "will be blocked until the linter is available." >&2
	exit 1
fi
