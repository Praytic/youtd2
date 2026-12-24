----------------------------- MODULE Multicrit -----------------------------
EXTENDS Integers, FiniteSets

(* Unit._calc_attack_multicrit_from_crit_count() calculates the attack
 * damage multiplier after a crit count has already been determined.
 * Each crit contributes only the excess over normal damage; contributions
 * add rather than multiply. The result has a floor of zero because the
 * caller can supply a negative bonus damage.
 * This bounded model uses exact quarters of a multiplier (normal = 4).
 * The model does not select crit counts, calculate chance, or deal damage.
 * Multipliers in the real game need not be multiples of one quarter.
 *)

CONSTANT MaxCrits, MinDamage, MaxDamage
VARIABLES count, critDamage, ratio

vars == <<count, critDamage, ratio>>
DamageDomain == MinDamage..MaxDamage
CountDomain == 0..MaxCrits

Resolve(c, d) ==
    /\ count' = c
    /\ critDamage' = d
    /\ LET raw == 4 + c * (d - 4)
       IN ratio' = IF raw < 0 THEN 0 ELSE raw

Init == /\ count = 0
        /\ critDamage = 4
        /\ ratio = 4

Next == \E c \in CountDomain, d \in DamageDomain : Resolve(c, d)
Spec == Init /\ [][Next]_vars

TypeOK == /\ count \in CountDomain
          /\ critDamage \in DamageDomain
          /\ ratio \in 0..(4 + MaxCrits * (MaxDamage - 4))

NonnegativeInv == ratio >= 0
NoCritInv == count = 0 => ratio = 4
AdditiveInv == ratio > 0 => ratio - 4 = count * (critDamage - 4)
ZeroFloorInv == (ratio = 0) <=> (count * (4 - critDamage) >= 4)
=============================================================================
