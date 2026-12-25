------------------------- MODULE ArcaneBook -------------------------
(***************************************************************************)
(* Arcane Book of Power (item 2006): src/items/item_behaviors/              *)
(* arcane_book_of_power.gd calls Player.add_tomes(8); player.gd clamps       *)
(* the balance to MAX_KNOWLEDGE_TOMES. This slice covers only the award     *)
(* effect for sequential consume calls on one owner, not ownership checks, *)
(* item destruction, drops, or other sources of tomes. The bounded initial *)
(* values include zero, below the cap by more than one award, close to the *)
(* cap, and at the cap. At most three calls run; the balance uses real game *)
(* units, not a scaled cap.                                                *)
(***************************************************************************)
EXTENDS Naturals

CONSTANTS Cap, Calls
VARIABLES initialTomes, tomes, used

vars == <<initialTomes, tomes, used>>

Award == 8
InitialBalances == {0, Cap - 11, Cap - 3, Cap}

Capped(n) == IF n > Cap THEN Cap ELSE n

Init ==
    /\ initialTomes \in InitialBalances
    /\ tomes = initialTomes
    /\ used = 0

Consume ==
    /\ used < Calls
    /\ tomes' = Capped(tomes + Award)
    /\ used' = used + 1
    /\ UNCHANGED initialTomes

Done ==
    /\ used = Calls
    /\ UNCHANGED vars

Spec == Init /\ [][Consume \/ Done]_vars

TypeOK ==
    /\ initialTomes \in InitialBalances
    /\ tomes \in 0..Cap
    /\ used \in 0..Calls

AwardTotalInv == tomes = Capped(initialTomes + used * Award)

=====================================================================
