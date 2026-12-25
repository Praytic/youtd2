------------------------ MODULE ArcaneBookTrace ----------------------
(***************************************************************************)
(* Replay the Arcane Book award effect from actual before/after balances.  *)
(* The single-owner smoke case consumes three distinct items in order,     *)
(* starting at Cap - 11. The first adds eight, the second reaches the cap, *)
(* and the third is consumed at the cap. Every record must be consumed.    *)
(* The converter also checks the two auxiliary balance_clamped records.   *)
(***************************************************************************)
EXTENDS ArcaneBook, Sequences

CONSTANT Trace
VARIABLE ln

traceVars == <<initialTomes, tomes, used, ln>>

TraceInit ==
    /\ Init
    /\ initialTomes = Cap - 11
    /\ ln = 0

ConsumeLine ==
    /\ ln < Len(Trace)
    /\ Trace[ln + 1].before = tomes
    /\ Consume
    /\ Trace[ln + 1].after = tomes'
    /\ ln' = ln + 1

TraceDone ==
    /\ ln = Len(Trace)
    /\ used = Calls
    /\ UNCHANGED traceVars

TraceSpec == TraceInit /\ [][ConsumeLine \/ TraceDone]_traceVars

TraceTypeOK ==
    /\ TypeOK
    /\ ln \in 0..Len(Trace)
    /\ ln = used

SampleTrace ==
    <<[before |-> 999988, after |-> 999996],
      [before |-> 999996, after |-> 999999],
      [before |-> 999999, after |-> 999999]>>

BadTrace == [SampleTrace EXCEPT ![1].after = 999995]

=====================================================================
