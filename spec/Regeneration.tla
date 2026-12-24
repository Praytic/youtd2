--------------------------- MODULE Regeneration ---------------------------
(* Ordinary creep regeneration adds a flat HP regeneration bonus on buff *)
(* creation. The formula uses overall maximum health, not current HP.   *)
(* The actual size includes challenge variants, whose ratio is zero.    *)
(*                                                                      *)
(* Source: src/creeps/special_buffs/creep_regeneration.gd,               *)
(* src/creeps/creep.gd, src/enums/creep_size.gd, src/unit/unit.gd.         *)
(* The ratio table below uses ten-thousandths to avoid floating-point    *)
(* arithmetic. Bounded scenarios use health values divisible by 10000  *)
(* for exact integral increments and a range of prior flat bonuses.     *)
(* Continuous healing, other modifiers, expiration and the separate     *)
(* Xtreme regeneration special are outside this slice.                  *)

EXTENDS Integers

CONSTANTS HealthValues, PriorBonuses
FixturePriorBonuses == {-5, 0, 10}

Sizes == 0..6
ChallengeSizes == {1, 6}

\* CreepSize.enm order: mass, challenge mass, normal, air, champion,
\* boss, challenge boss.
Ratio == [s \in Sizes |-> CASE s = 0 -> 500
                              [] s = 2 -> 250
                              [] s = 3 -> 285
                              [] s = 4 -> 220
                              [] s = 5 -> 70
                              [] OTHER -> 0]
Increment(s,h) == (h * Ratio[s]) \div 10000

VARIABLES size, hp, prior, bonus

vars == <<size, hp, prior, bonus>>

Init ==
    /\ size = 1
    /\ hp \in HealthValues
    /\ prior \in PriorBonuses
    /\ bonus = prior

Apply(s,h,b) ==
    /\ s \in Sizes
    /\ h \in HealthValues
    /\ b \in PriorBonuses
    /\ size' = s
    /\ hp' = h
    /\ prior' = b
    /\ bonus' = b + Increment(s,h)

Next ==
    \E s \in Sizes, h \in HealthValues, b \in PriorBonuses : Apply(s,h,b)

Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ size \in Sizes
    /\ hp \in HealthValues
    /\ prior \in PriorBonuses
    /\ bonus \in Int

AdditiveBonusInv == bonus = prior + Increment(size,hp)
ChallengeNoBonusInv == size \in ChallengeSizes => bonus = prior
NonnegativeIncrementInv == bonus >= prior
=============================================================================
