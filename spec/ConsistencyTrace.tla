------------------------ MODULE ConsistencyTrace ------------------------
(***************************************************************************)
(* Trace validation for the YouTD2 client-visible consistency spec:      *)
(* scope item seven, fifth slice. This module ties the Consistency       *)
(* design spec to the game through the trace lines the SimBus trace      *)
(* recorder writes to sim_trace.log.                                       *)
(*                                                                         *)
(* Unlike the other trace slices, there is no single process whose log   *)
(* holds the whole story: the host process logs the submitted, sealed    *)
(* and checksum lines, and every client process logs its own executed,   *)
(* lagging and outcome lines. Preprocessing therefore merges the lines   *)
(* of every process into one record sequence in the order the lines      *)
(* happened, mapping each player identifier the lines carry onto the     *)
(* client of the design spec with that roster position, and this module  *)
(* validates the merged records.                                           *)
(*                                                                         *)
(* Each trace step either consumes one record by running the             *)
(* Consistency action that record stands for, with assertions on the     *)
(* successor state the record implies, or it is the closing stutter.     *)
(* Validation succeeds when TLC, searching depth-first, finds a          *)
(* behavior that consumes every record and then stutters in the done     *)
(* step. A behavior that stops before the last record deadlocks, and     *)
(* TLC reports that deadlock as the validation failure; there is no      *)
(* counterexample trace to read in that case, the diagnosis is the       *)
(* last record consumed and the state it stopped in.                     *)
(*                                                                         *)
(* Deviations between the log and the design spec, enumerated in plain   *)
(* words from the code (src/singletons/trace_recorder.gd, sim_bus.gd,    *)
(* src/game_scene/game_client.gd, game_host.gd, src/player/team.gd):    *)
(*                                                                         *)
(* There is no observation line. A player looking at their screen is     *)
(* not an event the recorder writes, so the executed line of a client    *)
(* is composed in this module with the observation snapshot that the     *)
(* execution makes possible on that client, and the record asserts the   *)
(* executed count and the abstract state value of that snapshot. The     *)
(* outcome line is likewise composed with the outcome snapshot: the      *)
(* local outcome line fires right after the local team outcome signal    *)
(* and its handlers ran, which is the moment the observing client can    *)
(* first show that outcome. Outcome lines cover one finite-mode team.     *)
(* Each client can report that team's committed result once (END-01).    *)
(*                                                                         *)
(* A disconnect has no line of its own. The host state line that opens   *)
(* a lagging wait carries the lagging player identifiers, so            *)
(* preprocessing makes one waiting record per lagging client, and this   *)
(* module runs the disconnect of that client composed with the start     *)
(* of the wait in a single step. A wait that begins for several clients  *)
(* at once therefore consumes several waiting records, the first of      *)
(* which opens the wait and each later one is an asserting stutter       *)
(* that only adds its client to the frozen set; the sample trace has     *)
(* a single lagging client, so that stutter branch is not exercised      *)
(* by it. The lagging line a client receives carries player names,      *)
(* not identifiers, so preprocessing maps the names back to clients      *)
(* through the roster, and two players who share one name stay           *)
(* indistinguishable in a trace, exactly as they are on the screen.      *)
(* The host sends the lagging list when a wait starts, again while       *)
(* the wait lasts, and again when it ends, so a later lagging record     *)
(* for the same list is an asserting stutter in this module.             *)
(*                                                                         *)
(* The checksum line the host writes carries whether a mismatch was      *)
(* found, the desynced player identifiers, and the one client whose      *)
(* screen showed the indicator, or minus one when no screen did. This    *)
(* module asserts the mismatch flag and the authority screen against     *)
(* the design spec check, which notifies every undropped client on       *)
(* any mismatch; the code notifies only on the first detected            *)
(* mismatch, so a trace whose later mismatch is the one that matters     *)
(* does not validate in this slice. Divergence itself has no line: a     *)
(* client whose state silently gains the amount the checksum cannot     *)
(* see produces the same lines as an honest client, and a divergence     *)
(* the checksum can see is visible only through the mismatch flag of     *)
(* the next checksum line, with no step in this module that could        *)
(* have introduced it, so such a trace does not validate in this         *)
(* slice either.                                                           *)
(*                                                                         *)
(* No recorder line names a player drop or the drop view a client        *)
(* applied, so drop views are not validated in this slice, and a         *)
(* trace in which a drop happens between the records used here does      *)
(* not validate. Sealing is a host line and submission is a host         *)
(* line, so a client that submitted an action the host never received    *)
(* leaves no trace at all, which is the silent submission the design      *)
(* spec already records; this module validates only what reached the     *)
(* host. Chat text is not carried in any record, for the same reason     *)
(* the lockstep trace slice gives: an action record carries only the     *)
(* numeric action type, preprocessing maps every type onto the plain     *)
(* kind, and the pause effect a chat line can carry is not validated,     *)
(* while the executed record still asserts the pause state after the     *)
(* slot through the snapshot it is composed with.                         *)
(***************************************************************************)
EXTENDS Consistency, Sequences

CONSTANTS
    Trace,        \* sequence of preprocessed log records (see cfg)
    FirstClient,  \* the authority client of the sample traces below
    SecondClient  \* the other client of the sample traces below

ASSUME FirstClient \in Clients /\ FirstClient = Authority
ASSUME SecondClient \in Clients /\ SecondClient # FirstClient

VARIABLES
    ln,              \* number of log records consumed so far
    outcomeReporters \* clients that have emitted a local result line

consistencyVars == <<sealedAct, sealedLen, pendingAct, pendingLen,
          submitState, submittedBy, hostWaiting, execCount, diverged,
          divergedTick, frozen, actualDropped, knownDropped, lagView,
          ended, lastChecked, desyncSeen, sawMismatch, notified, obsTick,
          obsVal, obsPaused, obsDiv, obsEnd, hasObs>>

traceVars == <<sealedAct, sealedLen, pendingAct, pendingLen,
          submitState, submittedBy, hostWaiting, execCount, diverged,
          divergedTick, frozen, actualDropped, knownDropped, lagView,
          ended, lastChecked, desyncSeen, sawMismatch, notified, obsTick,
          obsVal, obsPaused, obsDiv, obsEnd, hasObs, ln, outcomeReporters>>

\* The record the next trace step must consume.
Line == Trace[ln + 1]

\* The next record is a log event of the given kind: every trace step
\* that consumes a record starts with this guard.
AtEvent(ev) == ln < Len(Trace) /\ Line.event = ev

TraceInit ==
    /\ Init
    /\ ln = 0
    /\ outcomeReporters = {}

\* An action the host appended to its current slot: the appended line,
\* running the submission branch that queues the action, and the
\* successor asserts the queue length the line reports after it.
IsActionAppended ==
    /\ AtEvent("action_appended")
    /\ Submit(Line.client, Line.action)
    /\ submitState'[Line.action] = "Pending"
    /\ pendingLen' = Line.value
    /\ ln' = ln + 1

\* An action the host dropped because it was waiting for lagging
\* players: the dropped line, running the submission branch that
\* silently drops the action, asserted against the state after it.
IsActionDropped ==
    /\ AtEvent("action_dropped")
    /\ Submit(Line.client, Line.action)
    /\ submitState'[Line.action] = "SilentlyDropped"
    /\ pendingLen' = Line.value
    /\ ln' = ln + 1

\* The host sealed its current slot: the sealed line, with the
\* sealed length after the sealing as the asserted value.
IsSlotSealed ==
    /\ AtEvent("slot_sealed")
    /\ Seal
    /\ sealedLen' = Line.value
    /\ ln' = ln + 1

\* A client executed the next sealed action: the executed line of
\* that client, composed with the observation snapshot the execution
\* makes possible there, per the header. The successor asserts the
\* executed count and the observed abstract value the record carries.
IsTickExecuted ==
    /\ AtEvent("tick_executed")
    /\ ~frozen[Line.client]
    /\ execCount[Line.client] < sealedLen
    /\ execCount' = [execCount EXCEPT
                        ![Line.client] = execCount[Line.client] + 1]
    /\ obsTick' = [obsTick EXCEPT
                        ![Line.client] = execCount[Line.client] + 1]
    /\ obsVal' = [obsVal EXCEPT
                        ![Line.client] =
                            ValueAfter(execCount[Line.client] + 1)
                            + IF diverged[Line.client] THEN 256 ELSE 0]
    /\ obsPaused' = [obsPaused EXCEPT
                        ![Line.client] =
                            PausedAfter(execCount[Line.client] + 1)]
    /\ obsDiv' = [obsDiv EXCEPT ![Line.client] = diverged[Line.client]]
    /\ obsEnd' = [obsEnd EXCEPT
                        ![Line.client] =
                            IF execCount[Line.client] + 1 = sealedLen
                            THEN ended
                            ELSE obsEnd[Line.client]]
    /\ hasObs' = [hasObs EXCEPT ![Line.client] = TRUE]
    /\ execCount'[Line.client] = Line.value
    /\ obsVal'[Line.client] = Line.obsValue
    /\ UNCHANGED <<sealedAct, sealedLen, pendingAct, pendingLen,
                   submitState, submittedBy, hostWaiting, diverged,
                   divergedTick, frozen, actualDropped, knownDropped,
                   lagView, ended, lastChecked, desyncSeen, sawMismatch,
                   notified>>
    /\ ln' = ln + 1

\* The host compared the checksums of one tick: the verified line,
\* running the design spec check, with the successor asserting the
\* covered prefix length and the mismatch outcome the line reports,
\* and the authority screen showing exactly that outcome.
IsChecksumsVerified ==
    /\ AtEvent("checksums_verified")
    /\ ChecksumCheck
    /\ lastChecked' = Line.value
    /\ sawMismatch' = sawMismatch \/ Line.flag
    /\ desyncSeen'[Authority] = desyncSeen[Authority] \/ Line.flag
    /\ ln' = ln + 1

\* The local team outcome a client observed: the outcome line,
\* composed with the outcome snapshot. The first client report commits
\* the result in the replay. Each later client reports the same result.
IsGameOutcome ==
    /\ AtEvent("game_outcome")
    /\ Line.client \notin outcomeReporters
    /\ Line.outcome \in {"won", "lost"}
    /\ sealedLen > 0
    /\ execCount[Line.client] = sealedLen
    /\ LET result == IF Line.outcome = "won" THEN "Won" ELSE "Lost"
       IN /\ Line.endedAfter = result
          /\ \/ CommitResult(result)
             \/ /\ ended = result
                /\ UNCHANGED ended
          /\ obsEnd' = [obsEnd EXCEPT ![Line.client] = result]
          /\ hasObs' = [hasObs EXCEPT ![Line.client] = TRUE]
    /\ UNCHANGED <<sealedAct, sealedLen, pendingAct, pendingLen,
                   submitState, submittedBy, hostWaiting, execCount,
                   diverged, divergedTick, frozen, actualDropped,
                   knownDropped, lagView, lastChecked, desyncSeen,
                   sawMismatch, notified, obsTick, obsVal, obsPaused,
                   obsDiv>>
    /\ outcomeReporters' = outcomeReporters \cup {Line.client}
    /\ ln' = ln + 1

\* The host began waiting for lagging players: the host state line,
\* running the disconnect of the lagging client the record names
\* composed with the start of the wait, per the header. A later
\* waiting record of the same wait only adds its client to the
\* frozen set, as an asserting stutter on the wait itself.
IsHostWaiting ==
    /\ AtEvent("host_waiting")
    /\ \/ /\ ~hostWaiting
          /\ ~frozen[Line.client]
          /\ frozen' = [frozen EXCEPT ![Line.client] = TRUE]
          /\ hostWaiting' = TRUE
       \/ /\ hostWaiting
          /\ ~frozen[Line.client]
          /\ frozen' = [frozen EXCEPT ![Line.client] = TRUE]
          /\ UNCHANGED hostWaiting
    /\ Line.members = {c \in Clients : frozen[c] \/ c = Line.client}
    /\ UNCHANGED <<sealedAct, sealedLen, pendingAct, pendingLen,
                   submitState, submittedBy, execCount, diverged,
                   divergedTick, actualDropped, knownDropped, lagView,
                   ended, lastChecked, desyncSeen, sawMismatch, notified,
                   obsTick, obsVal, obsPaused, obsDiv, obsEnd, hasObs>>
    /\ ln' = ln + 1

\* The host stopped waiting: the host state line for the resume.
IsHostResumed ==
    /\ AtEvent("host_resumed")
    /\ HostWaitStop
    /\ hostWaiting' = Line.flag
    /\ ln' = ln + 1

\* A client received the lagging player list: the received line,
\* running the broadcast that sets every receiving client at once,
\* or, for a repeated send of a list the client already holds, an
\* asserting stutter, per the header. The successor asserts the
\* receiving client holds exactly the list the line carries, with
\* the names already mapped back to clients by preprocessing.
IsLaggingReceived ==
    /\ AtEvent("lagging_received")
    /\ \/ /\ BroadcastLagging
          /\ lagView'[Line.client] = Line.members
       \/ /\ lagView[Line.client] = Line.members
          /\ UNCHANGED consistencyVars
    /\ ln' = ln + 1

\* Once every record is consumed the behavior stutters here. A
\* behavior that can take no step before this point is a deadlock,
\* which is how TLC reports that the trace does not validate.
TraceDone ==
    /\ ln = Len(Trace)
    /\ UNCHANGED traceVars

TraceNext ==
    \/ IsGameOutcome
    \/ TraceDone
    \/ /\ UNCHANGED outcomeReporters
       /\ \/ IsActionAppended
          \/ IsActionDropped
          \/ IsSlotSealed
          \/ IsTickExecuted
          \/ IsChecksumsVerified
          \/ IsHostWaiting
          \/ IsHostResumed
          \/ IsLaggingReceived

TraceSpec == TraceInit /\ [][TraceNext]_traceVars

TraceTypeOK ==
    /\ TypeOK
    /\ ln \in 0..Len(Trace)
    /\ outcomeReporters \subseteq Clients

(***************************************************************************)
(* Sample traces. SampleTrace is a preprocessed merged log in the        *)
(* recorder's line format, one record per step, every record carrying    *)
(* every field (fields a record does not use hold a dummy value). The     *)
(* run it records: the authority client submits a plain action and the   *)
(* host appends and seals it; both clients execute it and observe the    *)
(* same value; the host compares the checksums of that tick and finds    *)
(* no mismatch; both clients observe their team win the game;            *)
(* then the other client stops executing, the host begins waiting for    *)
(* it, the authority client receives the lagging list naming it, and     *)
(* an action the authority client submits during the wait is silently    *)
(* dropped by the host and never appears anywhere. BadTrace is the       *)
(* same log with the outcome after the win record changed from a win     *)
(* to a loss, which no behavior of the design spec can produce from      *)
(* a win line. LateLossTrace has the second client report a loss after    *)
(* the first client observed victory. Both traces must fail.             *)
(***************************************************************************)
SampleTrace ==
    << [event |-> "action_appended", client |-> FirstClient, action |-> 1, value |-> 1, flag |-> FALSE, members |-> {}, obsValue |-> 0, outcome |-> "", endedAfter |-> ""],
       [event |-> "slot_sealed", client |-> FirstClient, action |-> 0, value |-> 1, flag |-> FALSE, members |-> {}, obsValue |-> 0, outcome |-> "", endedAfter |-> ""],
       [event |-> "tick_executed", client |-> FirstClient, action |-> 0, value |-> 1, flag |-> FALSE, members |-> {}, obsValue |-> 1, outcome |-> "", endedAfter |-> ""],
       [event |-> "tick_executed", client |-> SecondClient, action |-> 0, value |-> 1, flag |-> FALSE, members |-> {}, obsValue |-> 1, outcome |-> "", endedAfter |-> ""],
       [event |-> "checksums_verified", client |-> FirstClient, action |-> 0, value |-> 1, flag |-> FALSE, members |-> {}, obsValue |-> 0, outcome |-> "", endedAfter |-> ""],
       [event |-> "game_outcome", client |-> FirstClient, action |-> 0, value |-> 0, flag |-> TRUE, members |-> {}, obsValue |-> 0, outcome |-> "won", endedAfter |-> "Won"],
       [event |-> "game_outcome", client |-> SecondClient, action |-> 0, value |-> 0, flag |-> TRUE, members |-> {}, obsValue |-> 0, outcome |-> "won", endedAfter |-> "Won"],
       [event |-> "host_waiting", client |-> SecondClient, action |-> 0, value |-> 0, flag |-> TRUE, members |-> {SecondClient}, obsValue |-> 0, outcome |-> "", endedAfter |-> ""],
       [event |-> "lagging_received", client |-> FirstClient, action |-> 0, value |-> 0, flag |-> FALSE, members |-> {SecondClient}, obsValue |-> 0, outcome |-> "", endedAfter |-> ""],
       [event |-> "action_dropped", client |-> FirstClient, action |-> 2, value |-> 0, flag |-> TRUE, members |-> {}, obsValue |-> 0, outcome |-> "", endedAfter |-> ""] >>

BadTrace ==
    [SampleTrace EXCEPT ![6] =
        [SampleTrace[6] EXCEPT !.endedAfter = "Lost"]]

LateLossTrace ==
    [SampleTrace EXCEPT ![7] =
        [SampleTrace[7] EXCEPT !.outcome = "lost", !.endedAfter = "Lost"]]

=============================================================================
