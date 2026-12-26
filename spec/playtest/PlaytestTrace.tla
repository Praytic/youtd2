----------------------- MODULE PlaytestTrace -----------------------
EXTENDS Naturals, Sequences

(*
Single-player, automatic waves. Only creeps registered by the spawner
count toward a wave. Child kills do not carry an identity in the log.
A final removal can synchronously trigger income, victory and a local
observation before the recorder sees the removal itself. Defeat starts
cleanup even if the spawner has not finished.

Each line has a kind, level and two numeric observations. Spawn reports
its index and total. Removal reports the remaining count and wave state.
Terminal lines report the outcome (1 = won, 2 = lost).
*)
CONSTANTS Trace, LastWave
VARIABLES pos, level, total, spawned, alive, paid, outcome, observed
vars == <<pos, level, total, spawned, alive, paid, outcome, observed>>
Line == Trace[pos + 1]
Complete == spawned = total /\ total > 0 /\ alive = 0 /\ paid

Init ==
    /\ pos = 0 /\ level = 0 /\ total = 0 /\ spawned = 0 /\ alive = 0
    /\ paid = FALSE /\ outcome = 0 /\ observed = FALSE

Start ==
    /\ Line.kind = "wave_started" /\ outcome = 0
    /\ level = 0 \/ Complete
    /\ Line.level = level + 1 /\ Line.level <= LastWave
    /\ level' = Line.level /\ total' = 0 /\ spawned' = 0 /\ paid' = FALSE
    /\ UNCHANGED <<alive, outcome, observed>>

Spawn ==
    /\ Line.kind = "creep_spawned" /\ outcome = 0 /\ ~paid
    /\ Line.a = spawned /\ spawned < Line.b
    /\ total = 0 \/ total = Line.b
    /\ total' = Line.b /\ spawned' = spawned + 1 /\ alive' = alive + 1
    /\ UNCHANGED <<level, paid, outcome, observed>>

Income ==
    /\ Line.kind = "wave_income_paid" /\ ~paid /\ outcome # 1
    /\ spawned = total /\ alive = 1
    /\ paid' = TRUE
    /\ UNCHANGED <<level, total, spawned, alive, outcome, observed>>

Remove ==
    /\ Line.kind = "creep_removed" /\ alive > 0
    /\ alive' = alive - 1 /\ Line.a = alive'
    /\ Line.b = (IF spawned < total THEN 1 ELSE IF alive' > 0 THEN 2 ELSE 3)
    /\ (Line.b = 3) => (paid \/ outcome = 2)
    /\ UNCHANGED <<level, total, spawned, paid, outcome, observed>>

Finish ==
    /\ Line.kind = "outcome" /\ outcome = 0
    /\ (Line.a = 1 /\ level = LastWave /\ paid /\ alive = 1)
       \/ (Line.a = 2 /\ alive > 0)
    /\ outcome' = Line.a
    /\ UNCHANGED <<level, total, spawned, alive, paid, observed>>

Observe ==
    /\ Line.kind = "local_game_outcome_observed"
    /\ ~observed /\ outcome # 0 /\ Line.a = outcome
    /\ observed' = TRUE
    /\ UNCHANGED <<level, total, spawned, alive, paid, outcome>>

Next ==
    \/ /\ pos < Len(Trace)
       /\ Start \/ (level > 0 /\ Line.level = level /\ (Spawn \/ Income \/ Remove \/ Finish \/ Observe))
       /\ pos' = pos + 1
    \/ /\ pos = Len(Trace) /\ observed /\ alive = 0
       /\ outcome = 2 \/ (outcome = 1 /\ Complete)
       /\ UNCHANGED vars

Spec == Init /\ [][Next]_vars
Accounting == alive <= spawned /\ spawned <= total /\ level <= LastWave
====================================================================
