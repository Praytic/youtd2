# END-01. A finite match has one final result per team

A player who wins must keep that result even if an earlier creep reaches
the portal during the fireworks. A second result can contradict what
the player just saw. This rule covers finite matches. A Neverending
victory is a milestone and play continues.

## Control and feedback

Team decides victory from final wave completion for all players.
A later portal hit changes lives. Team checks its finished flag before
announcing defeat. GameClient also uses remaining lives to decide when
to stop updates. A late hit can cut the fireworks short.

| Decision | Evidence |
| --- | --- |
| Keep the first result | Observe the team signals and the local player's result. Check that they agree. |
| Allow the portal hit | Check the earlier creep's removal, damage and change to zero lives. |
| Stop gameplay | Compare the game clock across a pause and two more turns after the first skipped update. Transport ticks can continue. |

## Run the pilot

Use a fresh output directory outside the checkout.

```sh
python3 .github/verification/end_scenario.py --godot godot --output ../end-01
```

The fixture uses one player, two waves and seed 21. It drives the
production wave, portal, team and client methods in a small Godot world.
The first case wins with one earlier creep alive. The control loses
before winning. A third run removes the finished guard only from a
temporary copy. The monitor must catch a second local result and
confirm both team signals in that run.

Each case saves raw events and clock samples. The top-level
`report.json` distinguishes success, a duplicate result, insufficient
evidence and a tool error. Only the injected duplicate is expected.
The scene supplies empty turns and no towers. It does not exercise
network transport, rendering or saving rewards.

With the normal nightly assets available, run the optional full match
from the repository root.

```sh
python3 .github/verification/playtest.py --observe-stop --godot "$(command -v godot)" \
    --jar "$TLA2TOOLS_JAR" --output ../end-01-playtest
```

Pass the engine path, such as `/usr/local/bin/godot`, to the full match.
The extended run waits through shutdown and records the game clock.
A defeat only exercises the loss path. A normal victory can finish
without a late leak. The isolated fixture forces that case.

## Model limits

Waves checks mutual exclusion and stability. Its late leak replay
requires a win both before and after the last life is lost. Consistency
checks observations on a single team. A conflicting second client
report must fail at record 7. Lockstep still checks the timing of the
first skipped update. Economy models only defeat and cannot determine
whether a finished team won.
