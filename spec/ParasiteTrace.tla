------------------------- MODULE ParasiteTrace --------------------------
EXTENDS Parasite
CONSTANT Trace
VARIABLE ln

\* Each six-record segment starts with a fresh target. The adapter pins
\* all inputs. Only a complete segment may take the terminal self-loop.
Observe(c, t, n, count, before) ==
    [input |-> c, sec |-> t, nature |-> n, strikes |-> count, seen |-> before]
SampleTrace ==
    LET c == Case(1, 1, 25, 6)
    IN <<Observe(c, 0, 10255, 0, 0), Observe(c, 1, 10630, 0, 0),
         Observe(c, 2, 10630, 0, 0), Observe(c, 3, 10375, 1, 10630),
         Observe(c, 4, 10000, 2, 10375), Observe(c, 5, 10000, 2, 10375)>>
\* A visual refresh must not collapse the two independently timed bonuses.
BadTrace == [SampleTrace EXCEPT ![4].nature = 10000]

TraceInit == /\ ln = 0
             /\ scenario = Trace[1].input
             /\ state = Initial
Consume ==
    /\ ln < Len(Trace)
    /\ LET r == Trace[ln+1]
           reset == state.sec = 5
           after == Advance(r.input, IF reset THEN Initial ELSE state)
       IN /\ reset \/ r.input = scenario
          /\ r = Observe(r.input, after.sec, after.nature, after.strikes, after.seen)
          /\ scenario' = r.input
          /\ state' = after
    /\ ln' = ln + 1
traceVars == <<ln, scenario, state>>
TraceNext == Consume \/ (ln = Len(Trace) /\ state.sec = 5 /\ UNCHANGED traceVars)
TraceSpec == TraceInit /\ [][TraceNext]_traceVars
=============================================================================
