------------------------- MODULE RegenerationTrace ------------------------
(* Each record captures one invocation of the ordinary regeneration buff *)
(* on_create. Replay requires the observed post-application bonus, not   *)
(* a value recomputed by the trace converter. The fixture visits seven   *)
(* separate creep sizes and includes nonzero prior bonuses.             *)
EXTENDS Regeneration, Sequences

CONSTANT Trace
VARIABLE ln

traceVars == <<size, hp, prior, bonus, ln>>

TraceInit == Init /\ ln = 0
Line == Trace[ln + 1]

Consume ==
    /\ ln < Len(Trace)
    /\ Apply(Line.size, Line.hp, Line.prior)
    /\ bonus' = Line.bonus
    /\ ln' = ln + 1

Done == ln = Len(Trace) /\ UNCHANGED traceVars
TraceNext == Consume \/ Done
TraceSpec == TraceInit /\ [][TraceNext]_traceVars
TraceTypeOK == TypeOK /\ ln \in 0..Len(Trace)

SampleTrace == <<
    [size |-> 0, hp |-> 10000, prior |-> 0, bonus |-> 500],
    [size |-> 1, hp |-> 20000, prior |-> 10, bonus |-> 10],
    [size |-> 2, hp |-> 10000, prior |-> -5, bonus |-> 245],
    [size |-> 3, hp |-> 20000, prior |-> 0, bonus |-> 570],
    [size |-> 4, hp |-> 10000, prior |-> 10, bonus |-> 230],
    [size |-> 5, hp |-> 20000, prior |-> -5, bonus |-> 135],
    [size |-> 6, hp |-> 10000, prior |-> 10, bonus |-> 10]
>>

\* A challenge mass incorrectly receives regeneration; reject record 2.
BadTrace == [SampleTrace EXCEPT ![2].bonus = 1010]
=============================================================================
