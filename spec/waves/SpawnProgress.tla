------------------------- MODULE SpawnProgress -------------------------
EXTENDS Naturals

(*
WAVE-01. Each player has spawned one of two creeps. The last spawn
runs when a one-shot ManualTimer fires. It disarms before calling
CreepSpawner._spawn_next_creep. A missing scene returns without
advancing the index, notifying WaveSpawner or restarting the timer.

The scene set stays fixed. No player drops or external team defeat.
Pause can delay a timer but active updates must continue. No symmetry.
*)
CONSTANT Missing
Players == {1, 2}
VARIABLES armed, completed, pulse
vars == <<armed, completed, pulse>>

Init ==
    /\ armed = Players
    /\ completed = {}
    /\ pulse = FALSE

Timeout(p) ==
    /\ p \in armed
    /\ armed' = armed \ {p}
    /\ completed' = IF p \in Missing THEN completed ELSE completed \cup {p}
    /\ UNCHANGED pulse

\* The rest of the simulation can keep advancing with both timers stopped.
Update ==
    /\ pulse' = ~pulse
    /\ UNCHANGED <<armed, completed>>

Next == Update \/ (\E p \in Players : Timeout(p))
Spec ==
    /\ Init /\ [][Next]_vars
    /\ WF_vars(Update)
    /\ \A p \in Players : WF_vars(Timeout(p))

\* The current spawner has no controlled abort transition.
WaveProgress == <>(completed = Players)
========================================================================
