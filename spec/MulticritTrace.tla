--------------------------- MODULE MulticritTrace ---------------------------
EXTENDS Multicrit, Sequences

(* Every recorder line corresponds to one calculation. The fresh fixture
 * calls the production helper directly on one unit, with a fixed series
 * of exact quarter-unit inputs. Preprocessing checks the unit and inputs,
 * and passes the observed ratio without clipping or rounding. No silent
 * step is needed. A mismatch deadlocks at the offending record.
 *)

CONSTANT Trace
VARIABLE ln
traceVars == <<count, critDamage, ratio, ln>>

TraceInit == Init /\ ln = 0
Line == Trace[ln + 1]
Consume ==
    /\ ln < Len(Trace)
    /\ Line.count \in CountDomain
    /\ Line.critDamage \in DamageDomain
    /\ Resolve(Line.count, Line.critDamage)
    /\ ratio' = Line.ratio
    /\ ln' = ln + 1
Done == ln = Len(Trace) /\ UNCHANGED traceVars
TraceNext == Consume \/ Done
TraceSpec == TraceInit /\ [][TraceNext]_traceVars
TraceTypeOK == TypeOK /\ ln \in 0..Len(Trace)

SampleTrace ==
    <<[count |-> 0, critDamage |-> 6, ratio |-> 4],
      [count |-> 1, critDamage |-> 6, ratio |-> 6],
      [count |-> 3, critDamage |-> 6, ratio |-> 10],
      [count |-> 2, critDamage |-> 7, ratio |-> 10],
      [count |-> 3, critDamage |-> 3, ratio |-> 1],
      [count |-> 4, critDamage |-> 2, ratio |-> 0]>>

BadTrace == [SampleTrace EXCEPT ![3].ratio = 13]
=============================================================================
