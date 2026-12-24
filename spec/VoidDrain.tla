------------------------- MODULE VoidDrain -------------------------
(* Void Drake's one-second experience drain, both tiers.              *)
(* src/towers/tower_behaviors/void_drake.gd: periodic                 *)
(* src/unit/unit.gd: remove_exp_flat, _change_experience              *)
(* src/singletons/experience.gd and data/exp_for_level.csv            *)
(*                                                                    *)
(* Experience is stored in integer centiunits. The drain is capped   *)
(* at the current level's minimum experience, then skipped below    *)
(* 0.1 experience, and at level 25 (NOT the player's maximum level). *)
(* This slice excludes silence, creation/replacement XP removal,     *)
(* trigger scheduling and external XP gains.                         *)
(*                                                                    *)
(* Float arithmetic at exact threshold/half-cent ties may choose    *)
(* either adjacent integer outcome. Away from these two boundaries  *)
(* the centiunit change must match the rational formula exactly.     *)
EXTENDS Naturals, Integers, Sequences

VARIABLES observed

Floors == <<0,12,24,37,51,66,82,99,117,136,156,177,199,222,246,
            271,297,324,352,381,411,442,474,507,541,576,612,649,687,726,766>>
Floor(level) == 100 * Floors[level + 1]
Rate(tier, level) == IF tier = 1 THEN 100 + 2 * level ELSE 150 + 3 * level
Min(a, b) == IF a <= b THEN a ELSE b

\* Units: numerator of loss in centiunits over 10000.
RawLoss(tier, level, before) ==
    Min(before * Rate(tier, level), (before - Floor(level)) * 10000)

Losses(tier, level, before) ==
    LET raw == RawLoss(tier, level, before)
        whole == raw \div 10000
        fraction == raw % 10000
    IN IF level = 25 \/ raw < 100000 THEN {0}
       ELSE IF raw = 100000 THEN {0, 10}
       ELSE IF fraction = 5000 THEN {whole, whole + 1}
       ELSE {IF fraction < 5000 THEN whole ELSE whole + 1}

Record(tier, level, before, after) ==
    [tier |-> tier, levelBefore |-> level, floorExp |-> Floors[level + 1],
     expBefore |-> before, expAfter |-> after, levelAfter |-> level]

InitialRecord == Record(1, 0, 0, 0)
Init == observed = InitialRecord

ValidInput(tier, level, before) ==
    /\ tier \in 1..2
    /\ level \in 0..30
    /\ before \in Nat
    /\ before >= Floor(level)

Drain(tier, level, before) ==
    /\ ValidInput(tier, level, before)
    /\ \E loss \in Losses(tier, level, before):
        observed' = Record(tier, level, before, before - loss)

\* The design check spans both tiers, all levels, and samples at,
\* below and above the threshold, plus uncapped percentage drains.
\* Each input represents a periodic callback after arbitrary external
\* experience updates. The replay independently binds each invocation.
Next ==
    \E tier \in 1..2, level \in 0..30, offset \in {0, 1, 9, 10, 11, 100, 800, 1000}:
        Drain(tier, level, Floor(level) + offset)

Spec == Init /\ [][Next]_observed

TypeOK ==
    /\ observed.tier \in 1..2
    /\ observed.levelBefore \in 0..30
    /\ observed.expBefore \in Nat
    /\ observed.expAfter \in Nat
    /\ observed.levelAfter \in 0..30

NoLevelLossInv ==
    /\ observed.expAfter >= Floor(observed.levelBefore)
    /\ observed.levelAfter = observed.levelBefore

NonIncreasingInv == observed.expAfter <= observed.expBefore
Level25ProtectedInv ==
    observed.levelBefore = 25 => observed.expAfter = observed.expBefore
ThresholdInv ==
    RawLoss(observed.tier, observed.levelBefore, observed.expBefore) < 100000
    => observed.expAfter = observed.expBefore
====
