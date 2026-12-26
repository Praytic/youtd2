# WAVE-01. A failed spawn must have a way out

A player can lose the rest of a match if a wave waits for a creep that
can never spawn. The proposed rule is to recover or stop with a visible
explanation. The choice of response is still open.

The spawner receives a timeout. Its one-shot timer has already stopped.
If the scene is missing, the failure goes to SimBus. The wave controller
still expects the missing creep. Neither its completion signal nor a new
timeout follows. Another player can finish spawning in the meantime.

## Run the pilot

From the repository root, use a new output directory outside the checkout.

```sh
python3 .github/verification/wave_progress.py --godot godot \
    --jar "$TLA2TOOLS_JAR" --output ../wave-progress
```

The two players each have two creeps. The control uses available scenes.
The fault case replaces the second creep for player 1 with an air creep
whose scene the fixture omits. This is an injected fault. It says nothing
about which scenes ship with a release.

The fixture records both spawners and a reference timer. It applies three
active updates and pauses the timers for two more. These samples establish
that the timer stopped while the index and wave state stayed pending.
They do not set a gameplay deadline. The pilot exercises manual timers,
not network pause delivery.

[SpawnProgress](SpawnProgress.tla) starts at the last armed timeout for
each player. It uses the players with observed spawn failures as its
missing-scene set. Active updates continue and each continuously armed
timer eventually fires. No outside defeat, disconnect or asset reload
can end the wait in this model. It checks eventual spawn completion
without symmetry. A controlled abort would need a distinct observation
and a corresponding transition.

A finding requires both the recorded stall and a TLC cycle with no
armed timers and only player 2 complete. Inspect `report.json` and each
case's `sim_trace.log`, `SpawnProgress.cfg` and `tlc.log`. Exit 0 means
progress, 2 reports a finding, 3 means insufficient or conflicting
evidence and 1 means a tool failure. The existing Waves replay still
checks the original event sequence separately.
