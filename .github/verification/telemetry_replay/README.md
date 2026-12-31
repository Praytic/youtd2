# Reproduce a synthetic solo turn sequence

This local experiment runs Godot 4.3 stable official (77dcf97d8) twice with fresh profiles.
It uses game code from Git HEAD, the local pre-import assets and disposable verification hooks.
It never installs a runtime recorder in the game, starts PlaytestBot, or contacts BigQuery or Sentry.

## Run on Linux

Use Python 3.11 or later. The optional helper creates a new detached worktree with blank textures,
a local font, silent audio and offline configuration. It needs Godot on PATH, Fontconfig and
GStreamer with the Vorbis, Ogg and WAV plugins. The paths below must be new. If you already have
the game assets, skip the first two lines and run the remaining commands in your checkout.

```sh
bash .github/verification/telemetry_replay/fixture_assets.sh ../youtd2-replay-fixture
cd ../youtd2-replay-fixture
python3 .github/verification/telemetry_replay.py --godot "$(command -v godot)" --output /tmp/youtd2-record
python3 .github/verification/telemetry_contract.py /tmp/youtd2-record/match.json
python3 .github/verification/telemetry_replay.py --godot "$(command -v godot)" --output /tmp/youtd2-check --replay /tmp/youtd2-record/match.json
```

Reuse the same asset directory when checking a saved recording. Locally generated audio and
fonts can vary between runs. Do not use this worktree for exports or for performance estimates.

## What to check

The driver watches the host queue when a turn is sealed. It keeps only builder selection,
enabled wisdom IDs, ready, pause and unpause. It injects a plain chat canary and checks the
clock during pause. The local ingest model stores typed rows, rejects conflicting retries
and rebuilds the replay input from the manifest, actions and checkpoint tables. The second
process suppresses the host and the automatically generated wisdom command. It feeds the real
GameClient one turn per tick, including empty turns.

The expected result is five retained commands and 181 matching state projections at ticks 0–180.
Change the second command's wisdom IDs from [1, 7] to [0, 1, 7] in a separate copy of the
recording and replay it. The first divergence should be tick 2. Truncation, missing checkpoints
and mismatched builds or assets must fail. Only successful runs write a match file.

Completion refers to this six-second observation window. The hashes cover selected state,
including the synchronized RNG, running game clock, economy, builder and wisdom effects,
team, wave, selected timers, creeps and towers. Full matches, general gameplay actions,
multiplayer and cross-platform determinism remain unverified.

The sibling telemetry_sql directory contains proposed GoogleSQL table definitions and bounded
queries. The CLI reports wire bytes and estimates logical bytes using BigQuery field widths.
It exercises one in-process retry. This model has no persistent storage or cloud credentials.

```sh
python3 -m unittest discover -s .github/verification -p 'test_telemetry*.py'
```
