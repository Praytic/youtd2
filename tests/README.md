# Gameplay scenarios

Run these commands from the game root with Python 3.10 or later and Godot 4.3 on your path.
Use `--godot /path/to/godot` to choose the executable. The runner uses the Python standard library.

```sh
python3 tests/run.py
python3 tests/run.py timers/one_shot
```

Each JSON file under `tests/` defines a case. Its path without `tests/` or `.json` is its ID.
The runner starts a fresh headless Godot process for each case and discards the temporary project.
The game editor and exports ignore this folder through `.gdignore`.

## Add a regression case

1. Copy [the one-shot case](timers/one_shot.json) to `tests/timers/paused_expiry.json`.
2. Set the timer duration to one second. Pause it for two seconds, then resume it for one second.
3. Check for zero timeouts during the pause and one timeout after it ends.
4. Run `python3 tests/run.py timers/paused_expiry`. A useful regression case fails before the fix and passes after it.

```json
{
  "source": "src/game_scene/manual_timer.gd",
  "driver": "tests/drivers/manual_timer.gd",
  "given": {"duration": 1, "one_shot": true},
  "steps": [
    {"paused": true, "delta": 2, "expect": {"remaining": 1, "timeouts": 0}},
    {"paused": false, "delta": 1, "expect": {"stopped": true, "timeouts": 1}}
  ]
}
```

## Test another feature

For a new subject, add a GDScript driver under `tests/drivers/`. Start with the [clock driver](drivers/game_time.gd).
Its `run(subject, scenario)` function receives the actual production script and the decoded case.
Call the production methods and return one dictionary of observed values per step. Free any nodes you create.
The runner compares each field in `expect` with the corresponding snapshot. Numeric comparisons allow an absolute error of 0.000001.

The temporary project contains `src/`, `data/`, `tests/` and the production UID tracker.
It skips the editor import and the full game's autoloads. Load dependencies by path or register a small dependency
in `tests/project.godot`. Keep asset-dependent scenes in the full-game playtest.
Use lowercase letters, digits, `_` and `-` for scenario names. Only run changes you trust locally.

## Web startup regression

Run `python3 tests/web/test_web_startup.py` with Python 3.10 or later and Node.js 18 or later on your path.
This standalone test executes the startup script in `build/web/full-size.html` against a mock browser DOM and engine.
It tests startup, retry and error handling without a Godot export or a real browser.
The gameplay scenario runner does not run this test. The private harness must invoke it separately to include it in CI.

## Diagnose a check

Open **Verification** on the PR. A scenario annotation names the first failing step, the field, expected and observed values, and the single-case command.
For a load error, rerun that command to see the Godot diagnostic. A failed driver, a missing assertion or an empty suite also fails CI.

The **vale** check annotates writing errors. A Peontic coverage warning asks maintainers to review a model and does not block the PR.
For a private replay or model failure, open the linked job and share its name and the PR commit with a maintainer.
Include the intended behavior and a small public case if possible. Maintainers can rerun that revision with detailed traces.
