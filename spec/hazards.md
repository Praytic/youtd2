# Gameplay hazards

A passing replay shows that recorded actions agree with a model.
The pilot asks whether the player can still finish a match and keep the
result. Review a change to either rule as a gameplay decision.

## Control structure

```mermaid
flowchart TD
    Team["Team"] -->|"Start wave"| Wave["Wave controller"]
    Wave -->|"Request creeps"| Spawn["Spawner and timer"]
    Spawn -->|"Spawn complete"| Wave
    Spawn -->|"Create creep"| World["Active creeps"]
    World -->|"Creep removed"| Wave
    World -->|"Portal damage"| Team
    Wave -->|"Wave complete"| Team
    Team -->|"Result and lives"| Client["Game client"]
    Client -->|"Advance timers"| Spawn
    Client -->|"Advance movement"| World
```

| Constraint | Player impact | Decision and feedback to examine |
| --- | --- | --- |
| END-01 | A defeat contradicts a victory. | Team must check its finished flag on a late leak. The monitor compares team signals, the local result and clock samples. |
| WAVE-01 | A match waits forever for a missing creep. | The one-shot timer expires. A spawn failure reaches the recorder. The controller still needs a way to recover or stop visibly. |

## Read the comparison

The Waves job runs the pilots after the normal replay. Its existing
artifact contains the raw traces and `hazards/comparison.json`. The
comparison names the revision, scenarios, added time and replay commands.
A pilot missing from the checkout is inconclusive. A timeout or tool error
cannot establish a gameplay failure. The advisory step does not block a
release.

Run both pilots locally from the repository root with a fresh directory.

```sh
python3 .github/verification/hazards.py --revision "$(git rev-parse HEAD)" \
    --jar "$TLA2TOOLS_JAR" --godot godot --output ../hazards
```

The pilot can become a required check once the rule has been reviewed,
a correct run passes, and the targeted fault produces a repeatable
violation. An isolated fault must not alter a release build.
