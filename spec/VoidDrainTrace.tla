------------------------- MODULE VoidDrainTrace -------------------------
(* Each record is one finished production periodic callback, containing *)
(* the actual level and experience both before and after that callback. *)
(* A gap between records may contain external XP effects.               *)
EXTENDS VoidDrain, Sequences

CONSTANT Trace
VARIABLE ln
vars == <<observed, ln>>

Line == Trace[ln + 1]
TraceInit == Init /\ ln = 0
Consume ==
    /\ ln < Len(Trace)
    /\ Drain(Line.tier, Line.levelBefore, Line.expBefore)
    /\ observed' = Line
    /\ ln' = ln + 1
Done == ln = Len(Trace) /\ UNCHANGED vars
TraceNext == Consume \/ Done
TraceSpec == TraceInit /\ [][TraceNext]_vars
TraceTypeOK == TypeOK /\ ln \in 0..Len(Trace)

SampleTrace ==
    << Record(1, 1, 1209, 1209),
       Record(1, 1, 1211, 1200),
       Record(2, 1, 2200, 2166),
       Record(1, 25, 58000, 58000),
       Record(2, 26, 62200, 61200) >>
BadTrace == [SampleTrace EXCEPT ![4].expAfter = 57999]
====
