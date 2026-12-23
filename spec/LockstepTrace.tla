------------------------- MODULE LockstepTrace -------------------------
(***************************************************************************)
(* Trace validation for the YouTD2 lockstep core: scope item 7, first      *)
(* slice. This module ties the Lockstep design spec to the game through    *)
(* the trace lines the SimBus trace recorder writes to sim_trace.log.      *)
(*                                                                         *)
(* A trace file is one process's log. This slice validates the host        *)
(* process's log, because the host and the host player's own client run    *)
(* in that one process, so the host events (actions appended or dropped,   *)
(* timeslots sealed, batches delivered, pings acked, host state changes)   *)
(* and the local client's events (batches received, turn ticks executed,   *)
(* checksums sent) all land in the same file, in the order they happened.  *)
(* The client whose log this is must be named before validation, as the    *)
(* constant TraceClient, and preprocessing maps the numeric player ids in  *)
(* the log to the client names of the Lockstep spec.                       *)
(*                                                                         *)
(* Each trace step either consumes one log line by running the Lockstep    *)
(* action that line records, with assertions on the successor state the    *)
(* line implies, or it is a silent step for work the log does not record   *)
(* (see the deviations below). Validation succeeds when TLC, searching     *)
(* depth-first, finds a behavior that consumes every line and then         *)
(* stutters in the done step. A behavior that stops before the last line   *)
(* deadlocks, and TLC reports that deadlock as the validation failure;     *)
(* there is no counterexample trace to read in that case, the diagnosis    *)
(* is the last line consumed and the state it stopped in.                  *)
(*                                                                         *)
(* Deviations between the log and the design spec, enumerated in plain     *)
(* words from the code (src/game_scene/trace_recorder.gd, sim_bus.gd,      *)
(* game_host.gd, game_client.gd):                                          *)
(*                                                                         *)
(* The log carries no action identifier. Actions have no sequence or       *)
(* deduplication id in the game either, so preprocessing assigns each      *)
(* appended or dropped action the next free identifier in log order, and   *)
(* this module carries that assignment in its nextId variable. Two log     *)
(* lines that swap two actions therefore validate against a different      *)
(* sealed order than the game executed, which is exactly what the          *)
(* negative config in this slice checks.                                   *)
(*                                                                         *)
(* The log carries only the numeric action type. Every type maps to the    *)
(* Normal kind of the design spec here, because the one type with a        *)
(* lockstep-visible effect, a chat action carrying a pause or unpause      *)
(* command in its text, does not log that text, and the log is limited     *)
(* to constant-space values by design. Pause effects are therefore not     *)
(* validated by this slice; the executed line's paused flag is still       *)
(* asserted, and in a log where no chat action pauses, as in the sample    *)
(* trace in the config, that assertion is exact.                           *)
(*                                                                         *)
(* One spec delivery is two log lines. The host process logs a batch as    *)
(* delivered when it sends it, and the local client logs the same batch    *)
(* as received when it buffers it. The design spec has the one             *)
(* DeliverSlots action, so the delivered line runs it and the received     *)
(* line is an asserting stutter step that checks the batch is exactly      *)
(* what the client holds as its last received batch.                       *)
(*                                                                         *)
(* The executed-tick line and the checksum line are one spec step. The     *)
(* client sends its checksum inside the same tick that executes the        *)
(* slot, after the executed line is written and before the tick counter    *)
(* advances. The design spec's ClientTick is that whole tick, so the       *)
(* executed line runs it and the checksum line is an asserting stutter     *)
(* step that checks it names the tick just executed. The checksum value    *)
(* itself is not spec state and is not checked here.                       *)
(*                                                                         *)
(* The end of the match is one line. The client logs the first tick whose  *)
(* simulation update is skipped because the game is over, after that       *)
(* tick's executed and checksum lines if it has them. It is an asserting   *)
(* stutter step after the ClientTick which was stopped, and the traced     *)
(* client can not tick again before the line is consumed, so a missing, an *)
(* early or a late line fails. The outcome of each team is not derived     *)
(* here: the Waves trace validates the win and loss lines, and             *)
(* preprocessing gives this module the number of updates after which each  *)
(* team finished and ran out of lives, as the constant MatchEndings.       *)
(*                                                                         *)
(* Host and client ticks between turn ticks are not logged at all, and     *)
(* no other client's steps are logged in this process's file. Silent       *)
(* steps cover exactly those: host ticks on non-turn ticks, free-run       *)
(* client ticks for the traced client, and any tick, delivery or ack       *)
(* for the other clients. A turn tick of the traced client is never a      *)
(* silent step, because the log does record it; letting it pass silently   *)
(* would let validation skip the very lines it exists to check.            *)
(*                                                                         *)
(* The host state line carries the lagging player list, which the design   *)
(* spec abstracts away inside its host start and stop actions, so this     *)
(* module checks only the new host state value and the host tick, not      *)
(* the list. The delivered line's batch is checked against the host's      *)
(* whole unacknowledged queue for that player, because that is what the    *)
(* host resends each frame; the acked line's batch is checked against      *)
(* the receiving client's last received batch, because that is what its    *)
(* ping carries.                                                           *)
(***************************************************************************)
EXTENDS Lockstep

CONSTANTS
    Trace,        \* sequence of preprocessed log lines (records, see cfg)
    TraceClient,  \* the client whose process wrote the log
    OtherClient   \* the second client of the sample traces below

ASSUME TraceClient \in Clients
ASSUME OtherClient \in Clients
ASSUME TraceClient # OtherClient

VARIABLES
    ln,      \* number of log lines consumed so far
    nextId   \* next sequential action identifier assigned in preprocessing

traceVars == <<hostRunning, hostTick, inProgress, sealedTicks, sealed,
               sendQueue, clientTick, buffered, lastReceived, applied,
               paused, updates, ending, ticksAfterWin, submitted, dropped,
               ln, nextId>>

lockstepVars == <<hostRunning, hostTick, inProgress, sealedTicks, sealed,
                  sendQueue, clientTick, buffered, lastReceived, applied,
                  paused, updates, ending, ticksAfterWin, submitted, dropped>>

\* The line the next trace step must consume.
Line == Trace[ln + 1]

\* The next line is a log event of the given kind: every trace step
\* that consumes a line starts with this guard.
AtEvent(ev) == ln < Len(Trace) /\ Line.event = ev

\* The shared body of the two action lines: the line names the host
\* tick and the in-progress slot length at receipt, the design spec's
\* submit step runs with the next sequential identifier, and the
\* identifier and the line counter both advance.
SubmitLine ==
    /\ Line.tick = hostTick
    /\ Line.slotLength = Len(inProgress)
    /\ Submit(Line.player, nextId, "Normal")
    /\ nextId' = nextId + 1
    /\ ln' = ln + 1

\* The actions a log line names, as a sequence of player and numeric type
\* pairs, match a spec action sequence when they have the same length and
\* every entry names the action's player; every numeric type maps to the
\* Normal kind, per the header.
ActionsMatch(specSeq, lineSeq) ==
    /\ Len(specSeq) = Len(lineSeq)
    /\ \A i \in 1..Len(specSeq) : specSeq[i].player = lineSeq[i].player

\* The traced client's last tick was stopped by game over, and whether
\* the log line for that is already consumed.
StopIsDue ==
    StoppedByGameOver(updates[TraceClient], ticksAfterWin[TraceClient])
StopIsLogged == \E i \in 1..ln : Trace[i].event = "simulation_stopped"

TraceInit ==
    /\ Init
    /\ ln = 0
    /\ nextId = 1

\* A client action reaches the host while it runs and is appended to the
\* in-progress slot. The line's slot length is the slot size before the
\* append, and its tick is the host tick at receipt.
IsActionAppended ==
    /\ AtEvent("action_appended")
    /\ SubmitLine

\* A client action reaches the host while it waits for lagging players
\* and is silently dropped. The line also carries the waiting host state
\* value, which is 1 in the game's host state enumeration, the running
\* value being 0.
IsActionDropped ==
    /\ AtEvent("action_dropped")
    /\ Line.hostState = 1
    /\ SubmitLine

\* The host changes state: the running value 0 runs the design spec's
\* host start action, the waiting value 1 runs its host stop action.
IsHostStateChanged ==
    /\ AtEvent("host_state_changed")
    /\ Line.tick = hostTick
    /\ \/ /\ Line.hostState = 0
          /\ HostStart
       \/ /\ Line.hostState = 1
          /\ HostStop
    /\ UNCHANGED nextId
    /\ ln' = ln + 1

\* The host seals the in-progress slot at a turn tick. The line names
\* that tick and the slot's actions in order, which must be exactly the
\* in-progress slot, and the design spec's host tick step does the seal
\* and the tick advance together.
IsTimeslotSealed ==
    /\ AtEvent("timeslot_sealed")
    /\ Line.tick = hostTick
    /\ Line.count = Len(inProgress)
    /\ ActionsMatch(inProgress, Line.actions)
    /\ HostTick
    /\ UNCHANGED nextId
    /\ ln' = ln + 1

\* The host sends a batch to one player. The batch must be the whole
\* unacknowledged queue for that player, and the design spec's delivery
\* action buffers it on that player's client.
IsTimeslotsDelivered ==
    /\ AtEvent("timeslots_delivered")
    /\ Line.tick = hostTick
    /\ Line.batch = sendQueue[Line.player]
    /\ DeliverSlots(Line.player)
    /\ UNCHANGED nextId
    /\ ln' = ln + 1

\* The local client receives the batch the host just delivered. This is
\* the same spec delivery as the delivered line, so this step changes no
\* spec state and only asserts that the batch is the client's last
\* received batch, that every still-relevant tick of it is buffered, and
\* that the line's tick is the client's own current tick.
IsTimeslotsReceived ==
    /\ AtEvent("timeslots_received")
    /\ Line.player = TraceClient
    /\ Line.tick = clientTick[TraceClient]
    /\ Line.batch = lastReceived[TraceClient]
    /\ {t \in Line.batch : t >= clientTick[TraceClient]} \subseteq
           buffered[TraceClient]
    /\ UNCHANGED <<lockstepVars, nextId>>
    /\ ln' = ln + 1

\* A client's ping ack reaches the host. The acked batch must be that
\* client's last received batch, which is the list its ping carries, and
\* the design spec's ack action erases those ticks from its queue.
IsTimeslotsAcked ==
    /\ AtEvent("timeslots_acked")
    /\ Line.tick = hostTick
    /\ Line.batch = lastReceived[Line.player]
    /\ ClientAck(Line.player)
    /\ UNCHANGED nextId
    /\ ln' = ln + 1

\* The traced client executes one turn tick. The line names the tick,
\* the slot's actions in order and the pause flag after the slot; all
\* three must match the sealed slot and the design spec's client tick
\* step, which this line runs.
IsTickExecuted ==
    /\ AtEvent("tick_executed")
    /\ Line.tick = clientTick[TraceClient]
    /\ IsTurnTick(Line.tick)
    /\ Line.count = Len(sealed[Line.tick])
    /\ ActionsMatch(sealed[Line.tick], Line.actions)
    /\ Line.paused = PauseAfter(sealed[Line.tick], paused[TraceClient])
    /\ StopIsDue => StopIsLogged
    /\ ClientTick(TraceClient)
    /\ UNCHANGED nextId
    /\ ln' = ln + 1

\* The traced client sends its checksum inside the tick it just
\* executed. That is part of the same spec step as the executed line, so
\* this step changes no spec state and only asserts the line names the
\* tick just executed.
IsChecksumSent ==
    /\ AtEvent("checksum_sent")
    /\ clientTick[TraceClient] >= 1
    /\ Line.tick = clientTick[TraceClient] - 1
    /\ UNCHANGED <<lockstepVars, nextId>>
    /\ ln' = ln + 1

\* The traced client skipped a simulation update because the game is
\* over. The line comes once, for the first such tick. The design spec's
\* client tick already ran, so this step changes no spec state and only
\* asserts that the tick was stopped and how many updates a win got.
IsSimulationStopped ==
    /\ AtEvent("simulation_stopped")
    /\ StopIsDue
    /\ ~StopIsLogged
    /\ Line.tick = clientTick[TraceClient] - 1
    /\ Line.count = IF AnyTeamHasLives(updates[TraceClient])
                    THEN WinGraceTicks
                    ELSE ticksAfterWin[TraceClient]
    /\ UNCHANGED <<lockstepVars, nextId>>
    /\ ln' = ln + 1

\* Silent steps: work this process's log does not record, per the
\* header. None of them consumes a line or assigns an identifier. Each
\* silent step is bounded by the lines still to come, so it can never
\* overtake a line and make that line unconsumable: without the bounds,
\* a host that silently ticked past the tick a delivered line names
\* would strand the behavior in a dead state that is not a validation
\* failure, only a bad silent choice, and TLC would report it as one.
HostEvents == {"action_appended", "action_dropped", "host_state_changed",
               "timeslot_sealed", "timeslots_delivered", "timeslots_acked"}

RECURSIVE NextHostBound(_)
NextHostBound(i) ==
    IF i > Len(Trace)
    THEN MaxTick + 1
    ELSE IF Trace[i].event \in HostEvents
         THEN Trace[i].tick
         ELSE NextHostBound(i + 1)

RECURSIVE NextClientBound(_)
NextClientBound(i) ==
    IF i > Len(Trace)
    THEN MaxTick + 1
    ELSE IF Trace[i].event \in {"tick_executed", "timeslots_received"}
         THEN Trace[i].tick
         ELSE IF Trace[i].event \in {"checksum_sent", "simulation_stopped"}
              THEN Trace[i].tick + 1
              ELSE NextClientBound(i + 1)

RECURSIVE FutureDeliveryFor(_, _)
FutureDeliveryFor(i, c) ==
    /\ i <= Len(Trace)
    /\ \/ /\ Trace[i].player = c
          /\ Trace[i].event \in {"timeslots_delivered", "timeslots_acked",
                                 "timeslots_received"}
       \/ FutureDeliveryFor(i + 1, c)

SilentHostTick ==
    /\ hostTick <= MaxTick
    /\ ~IsTurnTick(hostTick)
    /\ hostTick < NextHostBound(ln + 1)
    /\ HostTick
    /\ UNCHANGED <<ln, nextId>>

SilentClientTick ==
    /\ \E c \in Clients :
           /\ ClientTick(c)
           /\ (c # TraceClient \/ ~IsTurnTick(clientTick[c]))
           /\ (c # TraceClient \/ clientTick[c] < NextClientBound(ln + 1))
           /\ (c # TraceClient \/ (StopIsDue => StopIsLogged))
    /\ UNCHANGED <<ln, nextId>>

SilentDeliver ==
    /\ \E c \in Clients :
           /\ c # TraceClient
           /\ ~FutureDeliveryFor(ln + 1, c)
           /\ DeliverSlots(c)
    /\ UNCHANGED <<ln, nextId>>

SilentAck ==
    /\ \E c \in Clients :
           /\ c # TraceClient
           /\ ~FutureDeliveryFor(ln + 1, c)
           /\ ClientAck(c)
    /\ UNCHANGED <<ln, nextId>>

\* Once every line is consumed the behavior stutters here. A behavior
\* that can take no step before this point is a deadlock, which is how
\* TLC reports that the trace does not validate.
TraceDone ==
    /\ ln = Len(Trace)
    /\ UNCHANGED traceVars

TraceNext ==
    \/ IsActionAppended
    \/ IsActionDropped
    \/ IsHostStateChanged
    \/ IsTimeslotSealed
    \/ IsTimeslotsDelivered
    \/ IsTimeslotsReceived
    \/ IsTimeslotsAcked
    \/ IsTickExecuted
    \/ IsChecksumSent
    \/ IsSimulationStopped
    \/ SilentHostTick
    \/ SilentClientTick
    \/ SilentDeliver
    \/ SilentAck
    \/ TraceDone

TraceSpec == TraceInit /\ [][TraceNext]_traceVars

TraceTypeOK ==
    /\ TypeOK
    /\ ln \in 0..Len(Trace)
    /\ nextId \in 1..(MaxActionId + 1)
    /\ nextId - 1 = Cardinality(submitted)

(***************************************************************************)
(* Sample traces. SampleTrace is a preprocessed host-process log in the    *)
(* recorder's line format, one record per line, every record carrying      *)
(* every field (fields a line does not use hold a dummy value). The run    *)
(* it records: the host starts, two actions are appended and sealed at     *)
(* tick 0, the batch is delivered to and received by the host's own        *)
(* client, that client executes the slot and sends its checksum, its ack   *)
(* reaches the host, the host then waits for a lagging player, and one     *)
(* further action is dropped while it waits. SwappedTrace is the same      *)
(* log with the two actions of the executed line swapped, which no         *)
(* behavior of the design spec can produce, so its config must fail.       *)
(***************************************************************************)
SampleTrace ==
    << [event |-> "host_state_changed", tick |-> 0, player |-> TraceClient, actionType |-> 0, slotLength |-> 0, hostState |-> 0, count |-> 0, actions |-> <<>>, batch |-> {}, paused |-> FALSE],
       [event |-> "action_appended", tick |-> 0, player |-> TraceClient, actionType |-> 5, slotLength |-> 0, hostState |-> 0, count |-> 0, actions |-> <<>>, batch |-> {}, paused |-> FALSE],
       [event |-> "action_appended", tick |-> 0, player |-> OtherClient, actionType |-> 2, slotLength |-> 1, hostState |-> 0, count |-> 0, actions |-> <<>>, batch |-> {}, paused |-> FALSE],
       [event |-> "timeslot_sealed", tick |-> 0, player |-> TraceClient, actionType |-> 0, slotLength |-> 0, hostState |-> 0, count |-> 2, actions |-> <<[player |-> TraceClient, type |-> 5], [player |-> OtherClient, type |-> 2]>>, batch |-> {}, paused |-> FALSE],
       [event |-> "timeslots_delivered", tick |-> 1, player |-> TraceClient, actionType |-> 0, slotLength |-> 0, hostState |-> 0, count |-> 0, actions |-> <<>>, batch |-> {0}, paused |-> FALSE],
       [event |-> "timeslots_received", tick |-> 0, player |-> TraceClient, actionType |-> 0, slotLength |-> 0, hostState |-> 0, count |-> 0, actions |-> <<>>, batch |-> {0}, paused |-> FALSE],
       [event |-> "tick_executed", tick |-> 0, player |-> TraceClient, actionType |-> 0, slotLength |-> 0, hostState |-> 0, count |-> 2, actions |-> <<[player |-> TraceClient, type |-> 5], [player |-> OtherClient, type |-> 2]>>, batch |-> {}, paused |-> FALSE],
       [event |-> "checksum_sent", tick |-> 0, player |-> TraceClient, actionType |-> 0, slotLength |-> 0, hostState |-> 0, count |-> 0, actions |-> <<>>, batch |-> {}, paused |-> FALSE],
       [event |-> "timeslots_acked", tick |-> 1, player |-> TraceClient, actionType |-> 0, slotLength |-> 0, hostState |-> 0, count |-> 0, actions |-> <<>>, batch |-> {0}, paused |-> FALSE],
       [event |-> "host_state_changed", tick |-> 1, player |-> TraceClient, actionType |-> 0, slotLength |-> 0, hostState |-> 1, count |-> 0, actions |-> <<>>, batch |-> {}, paused |-> FALSE],
       [event |-> "action_dropped", tick |-> 1, player |-> OtherClient, actionType |-> 5, slotLength |-> 0, hostState |-> 1, count |-> 0, actions |-> <<>>, batch |-> {}, paused |-> FALSE] >>

SwappedTrace ==
    [SampleTrace EXCEPT ![7] =
        [SampleTrace[7] EXCEPT !.actions =
            <<[player |-> OtherClient, type |-> 2],
              [player |-> TraceClient, type |-> 5]>>]]

(***************************************************************************)
(* Traces of a finished match. The only team wins with the update of tick  *)
(* 0, one more update is left for the fireworks at tick 1 (WinGraceTicks   *)
(* is 1 in these configs), and tick 2 is the first one without an update.  *)
(* The turn tick 3 still executes its slot. LateStopTrace is the same log  *)
(* with the stop one tick later than the design spec allows, so its config *)
(* must fail.                                                              *)
(***************************************************************************)
WinAtFirstUpdate == {[t \in Teams |-> [finish |-> 1, noLives |-> Never]]}

LineDefaults ==
    [event |-> "", tick |-> 0, player |-> TraceClient, actionType |-> 0,
     slotLength |-> 0, hostState |-> 0, count |-> 0, actions |-> <<>>,
     batch |-> {}, paused |-> FALSE]

GameOverTrace ==
    << [LineDefaults EXCEPT !.event = "host_state_changed"],
       [LineDefaults EXCEPT !.event = "timeslot_sealed"],
       [LineDefaults EXCEPT !.event = "timeslots_delivered", !.tick = 1, !.batch = {0}],
       [LineDefaults EXCEPT !.event = "timeslots_received", !.batch = {0}],
       [LineDefaults EXCEPT !.event = "tick_executed"],
       [LineDefaults EXCEPT !.event = "checksum_sent"],
       [LineDefaults EXCEPT !.event = "simulation_stopped", !.tick = 2, !.count = 1],
       [LineDefaults EXCEPT !.event = "timeslot_sealed", !.tick = 3],
       [LineDefaults EXCEPT !.event = "timeslots_delivered", !.tick = 4, !.batch = {0, 3}],
       [LineDefaults EXCEPT !.event = "timeslots_received", !.tick = 3, !.batch = {0, 3}],
       [LineDefaults EXCEPT !.event = "tick_executed", !.tick = 3] >>

LateStopTrace == [GameOverTrace EXCEPT ![7].tick = 3]

=============================================================================
