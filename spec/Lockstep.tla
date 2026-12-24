--------------------------- MODULE Lockstep ---------------------------
(***************************************************************************)
(* YouTD2 deterministic lockstep core: scope item 1.   *)
(*                                                                         *)
(* Source inventory (clone at 0c5aeb8, read 2026-12-17):                    *)
(*   src/game_scene/game_host.gd   - host seals actions into timeslots     *)
(*   src/game_scene/game_client.gd - clients execute timeslots and tick    *)
(*   src/actions/action.gd         - serialized action Dictionary shape    *)
(*   src/singletons/utils.gd       - get_turn_length, uid sorting          *)
(*   src/singletons/globals.gd     - update ticks per physics tick         *)
(*   src/singletons/constants.gd   - MAX_UPDATE_TICKS_PER_PHYSICS_TICK=20   *)
(*                                                                         *)
(* Textbook model: deterministic lockstep (host-sequenced input delay).    *)
(* Every client applies the same totally ordered action sequence at the    *)
(* same tick, so a deterministic simulation step yields identical state    *)
(* on every client (desync safety).                                        *)
(*                                                                         *)
(* Deviations from the textbook model, enumerated from the code:           *)
(* Turn length is 3 ticks in multiplayer, 1 in singleplayer *)
(*      (Utils.get_turn_length). A timeslot exists only for ticks with     *)
(*      tick % turn_length = 0; clients free-run the ticks in between      *)
(*      with no slot and no host contact.                                  *)
(* The host has its own tick, independent of any client tick. It *)
(*      seals the in-progress slot at the START of a turn tick, labels it  *)
(*      with that tick, then increments. Actions arriving after a seal     *)
(*      wait for the next turn tick.                                       *)
(* Total order is host arrival order. Actions carry no client *)
(*      timestamp, sequence number, or deduplication id (Action.Field      *)
(*      has none). Exactly-once rests entirely on reliable RPC delivery,   *)
(*      the client skipping slots with tick < current_tick, and erasing    *)
(*      a buffered slot when it executes it.                                *)
(* The host stamps PLAYER_ID onto each action from the RPC sender, *)
(*      overwriting any client-supplied value.                             *)
(* Actions received while the host is WAITING_FOR_LAGGING_PLAYERS *)
(*      (the initial state, and whenever a player lags > 3000 ms) are      *)
(*      silently dropped, not queued. The sender gets no acknowledgement   *)
(*      or retry at the action layer. Modeled here as `dropped`.           *)
(* While waiting, the host neither ticks nor sends timeslots. An *)
(*      alive-check timer resumes it when no player is lagging. Lag        *)
(*      detection itself (wall-clock) is abstracted as HostStart/HostStop. *)
(* The host resends the whole unacknowledged send queue to each *)
(*      player on every physics frame. A client's ack (piggybacked on      *)
(*      its periodic ping) lists only the keys of the LAST batch it        *)
(*      received: receive_timeslots overwrites _last_received_timeslot_    *)
(*      list instead of accumulating. Earlier ticks stay unacked until a   *)
(*      later batch (which resends them) is acked.                         *)
(* receive_timeslots skips ticks older than the client's current *)
(*      tick and overwrites any buffered future slot for the same tick.    *)
(*      The host never reseals a tick, so the overwritten content is       *)
(*      identical; the spec relies on that.                                *)
(* Pacing only, abstracted away: client timeslot-buffer sizing from *)
(*      ping, fast-forward when the buffer is too big, game-speed         *)
(*      multipliers, and the per-physics-frame tick caps. Note the client  *)
(*      cap check is `ticks_during_this_process > MAX` before ticking,    *)
(*      so it permits MAX+1 = 21 ticks per frame, while the host caps at   *)
(*      exactly min(speed, MAX). Neither affects ordering.                 *)
(* Pause is itself an action (chat /pause). Slot actions still *)
(*      execute while paused and the tick still advances; only             *)
(*      _update_state is skipped. An unpause in a slot resumes the         *)
(*      update in that same tick. Modeled via Pause/Unpause action kinds   *)
(*      and the `updates` counter.                                         *)
(* The end of the match is a second reason to skip _update_state   *)
(*      (GameClient._game_is_stopped_by_game_over). Slot actions still     *)
(*      execute and the tick still advances, exactly as for a pause,       *)
(*      except that manual casts do nothing. What an action does to the    *)
(*      simulation is not modeled, so that exception is not visible here.  *)
(*      Updates stop once every team has finished: at once if no team      *)
(*      has lives left, otherwise after TICKS_BEFORE_STOP_AFTER_WIN more   *)
(*      updates, which are left for the fireworks. The client counts       *)
(*      those updates itself, and the count does not advance while         *)
(*      paused. A team which won can still lose its lives during them,     *)
(*      because a win does not remove creeps, and that stops the updates   *)
(*      early. Team outcomes are part of the simulation state, so they     *)
(*      are abstracted as `ending`: the update after which each team       *)
(*      finishes and the update after which it has no lives. A win in      *)
(*      neverending mode does not finish the team, so such a match only    *)
(*      has endings where both are the same update. The ending depends     *)
(*      only on the update count here; that an action may change it is     *)
(*      abstracted away, because all clients apply the same actions.       *)
(* Desync checksums are sent every 90 ticks (30 * turn length), *)
(*      computed after executing that tick's slot but before               *)
(*      _update_state. Detection only; not modeled as state. See README    *)
(*      for the single-byte truncation observation in the checksum.       *)
(* _execute_action silently does nothing for action types with no *)
(*      match arm (NONE, SET_PLAYER_NAME), for IDLE, and when the          *)
(*      stamped player_id resolves to no player.                           *)
(* _update_state order is manual timers, creeps, projectiles, *)
(*      towers, each sorted by uid in multiplayer only                    *)
(*      (sort_objects_for_multiplayer is a no-op in singleplayer); nodes   *)
(*      removed mid-iteration are skipped. The spec abstracts the whole    *)
(*      simulation step as a deterministic function of (applied actions,    *)
(*      tick, paused); proving that function deterministic in code is      *)
(*      out of scope for this slice and is what checksums police.          *)
(* No host migration. The host is peer 1, also the checksum *)
(*      authority. _save_timeslot enqueues slots for ALL players          *)
(*      (including dropped) but sends only to undropped players; player    *)
(*      dropping is scope item 5 and not modeled yet.                      *)
(***************************************************************************)
EXTENDS Naturals, Sequences, FiniteSets, TLC

CONSTANTS
    Clients,       \* set of client/player identifiers (host is also a client)
    TurnLength,    \* 3 multiplayer, 1 singleplayer
    MaxTick,       \* bound for TLC: last tick modeled
    MaxActionId,   \* bound for TLC: action ids are 1..MaxActionId
    Teams,         \* set of team identifiers
    WinGraceTicks, \* TICKS_BEFORE_STOP_AFTER_WIN, scaled down from 180
    MatchEndings   \* endings to check: NoEnding or AllEndings, see below

ASSUME TurnLength >= 1
ASSUME MaxTick >= 0
ASSUME Clients # {}
ASSUME Teams # {}
ASSUME WinGraceTicks >= 0

\* An action as the host sees it after stamping. `kind` abstracts
\* Action.Type; only Pause/Unpause have lockstep-visible effects,
\* everything else is Normal. IDLE / unmatched types are Normal
\* no-ops from the simulation's point of view.
ActionKinds == {"Normal", "Pause", "Unpause"}
Actions == [id: 1..MaxActionId, player: Clients, kind: ActionKinds]

IsTurnTick(t) == t % TurnLength = 0
TurnTicks == {t \in 0..MaxTick : IsTurnTick(t)}

\* How the match ends for one team, in completed simulation updates:
\* finish is the update which finishes the team, noLives is the update
\* which takes its last lives. Equal for a loss; noLives comes later for
\* a team which wins and then leaks, and is Never for a clean win.
Never == MaxTick + 2
TeamEndings == {e \in [finish: 1..Never, noLives: 1..Never] :
                    e.finish <= e.noLives}
AllEndings == [Teams -> TeamEndings]
NoEnding == {[t \in Teams |-> [finish |-> Never, noLives |-> Never]]}

VARIABLES
    hostRunning,   \* BOOLEAN: host state RUNNING vs WAITING
    hostTick,      \* host's own next tick to process
    inProgress,    \* sequence of actions collected for the next slot
    sealedTicks,   \* set of ticks whose slot the host has sealed
    sealed,        \* sealed[t]: the slot (sequence of actions) for tick t
    sendQueue,     \* sendQueue[c]: ticks sent to c, not yet acked
    clientTick,    \* clientTick[c]: next tick c will process
    buffered,      \* buffered[c]: slot ticks c holds in _timeslot_map
    lastReceived,  \* lastReceived[c]: keys of last batch received
    applied,       \* applied[c]: sequence of actions c has executed
    paused,        \* paused[c]: _paused_by_host
    updates,       \* updates[c]: count of simulation updates which ran
    ending,        \* ending[t]: how the match ends for team t, fixed
    ticksAfterWin, \* ticksAfterWin[c]: _ticks_after_game_over
    submitted,     \* set of action ids ever submitted (bound bookkeeping)
    dropped        \* set of action ids dropped while host waiting

vars == <<hostRunning, hostTick, inProgress, sealedTicks, sealed,
          sendQueue, clientTick, buffered, lastReceived, applied,
          paused, updates, ending, ticksAfterWin, submitted, dropped>>

\* Match end state, changed only by client ticks.
matchEndVars == <<ending, ticksAfterWin>>

\* Message transit is abstracted away: a slot batch is a snapshot of
\* sendQueue[c] and an ack is a snapshot of lastReceived[c], so modeling
\* delivery/ack as acting on the current snapshot over-approximates the
\* subsets that can arrive (reliable RPC: delay and resend duplication,
\* never loss). Safety here is monotone in that abstraction;
\* ack timing affects only resend persistence, not what executes.

\* Pause state after executing a whole slot, starting from `init`.
RECURSIVE PauseAfter(_, _)
PauseAfter(seq, init) ==
    IF seq = <<>>
    THEN init
    ELSE PauseAfter(Tail(seq),
                    CASE Head(seq).kind = "Pause"   -> TRUE
                      [] Head(seq).kind = "Unpause" -> FALSE
                      [] OTHER                      -> init)

\* Team state after n simulation updates.
AllTeamsFinished(n) == \A t \in Teams : ending[t].finish <= n
AnyTeamHasLives(n) == \E t \in Teams : n < ending[t].noLives

\* _game_is_stopped_by_game_over after n updates, of which `ticks` ran
\* after a win.
StoppedByGameOver(n, ticks) ==
    /\ AllTeamsFinished(n)
    /\ AnyTeamHasLives(n) => ticks >= WinGraceTicks

\* Concatenation of sealed slots for turn ticks < n, in tick order.
\* This is the one true action sequence every client must reproduce.
RECURSIVE ConcatUpTo(_)
ConcatUpTo(n) ==
    IF n = 0
    THEN <<>>
    ELSE ConcatUpTo(n - 1) \o
         (IF (n - 1) \in sealedTicks THEN sealed[n - 1] ELSE <<>>)

IsPrefix(a, b) ==
    /\ Len(a) <= Len(b)
    /\ \A i \in 1..Len(a) : a[i] = b[i]

IdsOf(seq) == {seq[i].id : i \in 1..Len(seq)}

Init ==
    /\ hostRunning = FALSE          \* initial WAITING state
    /\ hostTick = 0
    /\ inProgress = <<>>
    /\ sealedTicks = {}
    /\ sealed = [t \in 0..MaxTick |-> <<>>]
    /\ sendQueue = [c \in Clients |-> {}]
    /\ clientTick = [c \in Clients |-> 0]
    /\ buffered = [c \in Clients |-> {}]
    /\ lastReceived = [c \in Clients |-> {}]
    /\ applied = [c \in Clients |-> <<>>]
    /\ paused = [c \in Clients |-> FALSE]
    /\ updates = [c \in Clients |-> 0]
    /\ ending \in MatchEndings
    /\ ticksAfterWin = [c \in Clients |-> 0]
    /\ submitted = {}
    /\ dropped = {}

\* A client sends an action; the host stamps the player id and
\* either appends it to the in-progress slot in arrival order
\* or silently drops it while waiting.
Submit(c, id, kind) ==
    /\ id \notin submitted
    /\ submitted' = submitted \cup {id}
    /\ IF hostRunning
       THEN /\ inProgress' = Append(inProgress,
                                    [id |-> id, player |-> c, kind |-> kind])
            /\ UNCHANGED dropped
       ELSE /\ dropped' = dropped \cup {id}
            /\ UNCHANGED inProgress
    /\ UNCHANGED <<hostRunning, hostTick, sealedTicks, sealed, sendQueue,
                   clientTick, buffered, lastReceived, applied, paused,
                   updates,
                   matchEndVars>>

\* Host state transition: nothing else changes.
SetHostRunning(running) ==
    /\ hostRunning = ~running
    /\ hostRunning' = running
    /\ UNCHANGED <<hostTick, inProgress, sealedTicks, sealed, sendQueue,
                   clientTick, buffered, lastReceived, applied, paused,
                   updates, submitted, dropped,
                   matchEndVars>>

\* Alive-check timer finds nobody lagging.
HostStart == SetHostRunning(TRUE)

\* A player crosses the lag threshold; host pauses turns.
HostStop == SetHostRunning(FALSE)

\* One host tick: seal first if this is a turn tick, then increment.
\* Sealed slots enter every player's send queue.
HostTick ==
    /\ hostRunning
    /\ hostTick <= MaxTick
    /\ IF IsTurnTick(hostTick)
       THEN /\ sealedTicks' = sealedTicks \cup {hostTick}
            /\ sealed' = [sealed EXCEPT ![hostTick] = inProgress]
            /\ inProgress' = <<>>
            /\ sendQueue' = [c \in Clients |->
                                 sendQueue[c] \cup {hostTick}]
       ELSE UNCHANGED <<sealedTicks, sealed, inProgress, sendQueue>>
    /\ hostTick' = hostTick + 1
    /\ UNCHANGED <<hostRunning, clientTick, buffered, lastReceived,
                   applied, paused, updates, submitted, dropped,
                   matchEndVars>>

\* Client receives a batch: the host (re)sends the whole unacked queue
\* Old ticks are skipped, future slots buffered (overwrite),
\* and lastReceived is replaced wholesale. Receiving the same
\* batch again is the resend duplication the client must absorb; a
\* delivery that would change nothing is abstracted away.
DeliverSlots(c) ==
    /\ hostRunning
    /\ sendQueue[c] # {}
    /\ \/ lastReceived[c] # sendQueue[c]
       \/ \E t \in sendQueue[c] :
              t >= clientTick[c] /\ t \notin buffered[c]
    /\ buffered' = [buffered EXCEPT
                        ![c] = buffered[c] \cup
                            {t \in sendQueue[c] : t >= clientTick[c]}]
    /\ lastReceived' = [lastReceived EXCEPT ![c] = sendQueue[c]]
    /\ UNCHANGED <<hostRunning, hostTick, inProgress, sealedTicks, sealed,
                   sendQueue, clientTick, applied, paused, updates,
                   submitted, dropped,
                   matchEndVars>>

\* Periodic ping ack reaches the host, which erases the acked ticks
\* from that player's queue. receive_ping has no host-state guard,
\* so acks are processed even while the host waits for lagging players.
ClientAck(c) ==
    /\ lastReceived[c] \cap sendQueue[c] # {}
    /\ sendQueue' = [sendQueue EXCEPT
                         ![c] = sendQueue[c] \ lastReceived[c]]
    /\ UNCHANGED <<hostRunning, hostTick, inProgress, sealedTicks, sealed,
                   clientTick, buffered, lastReceived, applied, paused,
                   updates, submitted, dropped,
                   matchEndVars>>

\* One client tick. Turn ticks require and consume the buffered slot,
\* executing its actions in order before the simulation update;
\* other ticks free-run. A client without its slot simply does not tick.
ClientTick(c) ==
    /\ clientTick[c] <= MaxTick
    /\ LET t == clientTick[c]
           isTurn == IsTurnTick(t)
           newPaused == IF isTurn
                        THEN PauseAfter(sealed[t], paused[c])
                        ELSE paused[c]
           skipsUpdate == \/ newPaused
                          \/ StoppedByGameOver(updates[c], ticksAfterWin[c])
           countsWinTicks == /\ ~skipsUpdate
                             /\ AllTeamsFinished(updates[c])
                             /\ AnyTeamHasLives(updates[c])
           newWinTicks == IF countsWinTicks
                          THEN ticksAfterWin[c] + 1
                          ELSE ticksAfterWin[c]
       IN  /\ isTurn => t \in buffered[c]
           /\ buffered' = [buffered EXCEPT
                               ![c] = IF isTurn
                                      THEN buffered[c] \ {t}
                                      ELSE buffered[c]]
           /\ applied' = [applied EXCEPT
                              ![c] = IF isTurn
                                     THEN applied[c] \o sealed[t]
                                     ELSE applied[c]]
           /\ paused' = [paused EXCEPT ![c] = newPaused]
           /\ updates' = [updates EXCEPT
                              ![c] = IF skipsUpdate
                                     THEN updates[c]
                                     ELSE updates[c] + 1]
           /\ ticksAfterWin' = [ticksAfterWin EXCEPT ![c] = newWinTicks]
           /\ clientTick' = [clientTick EXCEPT ![c] = t + 1]
    /\ UNCHANGED <<hostRunning, hostTick, inProgress, sealedTicks, sealed,
                   sendQueue, lastReceived, submitted, dropped, ending>>

Next ==
    \/ \E c \in Clients, id \in 1..MaxActionId, k \in ActionKinds :
           Submit(c, id, k)
    \/ HostStart
    \/ HostStop
    \/ HostTick
    \/ \E c \in Clients : DeliverSlots(c)
    \/ \E c \in Clients : ClientAck(c)
    \/ \E c \in Clients : ClientTick(c)

Spec == Init /\ [][Next]_vars

\* Clients are interchangeable; TLC can quotient by this symmetry.
\* So are teams, when several of them are checked.
ClientSymmetry == Permutations(Clients)
ClientAndTeamSymmetry == ClientSymmetry \cup Permutations(Teams)

(***************************************************************************)
(* Safety: desync freedom. Clients at the same tick have executed the     *)
(* same actions, run the same number of simulation updates, and agree on  *)
(* pause state; a slower client's applied sequence is always a prefix of  *)
(* a faster client's. Together with a deterministic simulation step       *)
(* This is exactly "same action sequence, same state". *)
(***************************************************************************)
DesyncInv ==
    \A a, b \in Clients :
        /\ IsPrefix(applied[a], applied[b]) \/ IsPrefix(applied[b], applied[a])
        /\ clientTick[a] = clientTick[b] =>
               /\ applied[a] = applied[b]
               /\ updates[a] = updates[b]
               /\ paused[a] = paused[b]
               /\ ticksAfterWin[a] = ticksAfterWin[b]

\* Each client's applied sequence is precisely the sealed slots for the
\* turn ticks it has passed: in tick order, nothing skipped, nothing
\* extra, nothing twice. This is the exactly-once / in-order property.
AppliedIsSealedPrefixInv ==
    \A c \in Clients : applied[c] = ConcatUpTo(clientTick[c])

\* No action id is executed twice by the same client, and dropped or
\* never-submitted actions are never executed.
ExactlyOnceInv ==
    \A c \in Clients :
        /\ Len(applied[c]) = Cardinality(IdsOf(applied[c]))
        /\ IdsOf(applied[c]) \cap dropped = {}
        /\ IdsOf(applied[c]) \subseteq submitted

\* An action lives in exactly one place at a time on the host side:
\* in-progress, or in one sealed slot, or dropped.
HostAccountingInv ==
    LET sealedIds == UNION {IdsOf(sealed[t]) : t \in sealedTicks}
    IN  /\ IdsOf(inProgress) \cap sealedIds = {}
        /\ IdsOf(inProgress) \cap dropped = {}
        /\ sealedIds \cap dropped = {}
        /\ Len(inProgress) = Cardinality(IdsOf(inProgress))
        /\ \A s, t \in sealedTicks :
               s # t => IdsOf(sealed[s]) \cap IdsOf(sealed[t]) = {}

\* Slots are sealed only for turn ticks the host has reached, each at
\* most once, and clients can only buffer / be sent sealed slots.
SealedInv ==
    /\ sealedTicks \subseteq TurnTicks
    /\ \A t \in sealedTicks : t < hostTick
    /\ \A c \in Clients :
           /\ buffered[c] \subseteq sealedTicks
           /\ sendQueue[c] \subseteq sealedTicks
           /\ lastReceived[c] \subseteq sealedTicks

\* A client never buffers a slot for a tick it has already passed, and
\* never runs ahead of the host's sealed frontier by more than the
\* free-run gap: its next turn tick must be sealed before it can pass it.
ClientProgressInv ==
    \A c \in Clients :
        /\ \A t \in buffered[c] : t >= clientTick[c]
        /\ \A t \in TurnTicks :
               t < clientTick[c] => t \in sealedTicks

\* Auxiliary: pause state and update count are functions of the applied
\* sequence and tick alone (no hidden local divergence).
PauseDeterminismInv ==
    \A c \in Clients :
        paused[c] = PauseAfter(applied[c], FALSE)

\* The last simulation update of the match: the updates left after a
\* win, cut short if the last lives are lost during them. For a loss
\* both bounds are the update which finished the last team.
MaxOf(set) == CHOOSE n \in set : \A m \in set : m <= n
LastUpdate ==
    LET finish == MaxOf({ending[t].finish : t \in Teams})
        noLives == MaxOf({ending[t].noLives : t \in Teams})
    IN  IF finish + WinGraceTicks < noLives
        THEN finish + WinGraceTicks
        ELSE noLives

\* Nothing is simulated after the match is over.
GameOverStopsUpdatesInv ==
    \A c \in Clients : updates[c] <= LastUpdate

\* Bounded sequence check: `seq \in Seq(Actions)` makes TLC enumerate
\* an infinite set, so check elements directly instead.
IsActionSeq(seq) ==
    /\ DOMAIN seq = 1..Len(seq)
    /\ \A i \in DOMAIN seq : seq[i] \in Actions

TypeOK ==
    /\ hostRunning \in BOOLEAN
    /\ hostTick \in 0..(MaxTick + 1)
    /\ IsActionSeq(inProgress)
    /\ sealedTicks \subseteq TurnTicks
    /\ DOMAIN sealed = 0..MaxTick
    /\ \A t \in 0..MaxTick : IsActionSeq(sealed[t])
    /\ sendQueue \in [Clients -> SUBSET TurnTicks]
    /\ clientTick \in [Clients -> 0..(MaxTick + 1)]
    /\ buffered \in [Clients -> SUBSET TurnTicks]
    /\ lastReceived \in [Clients -> SUBSET TurnTicks]
    /\ DOMAIN applied = Clients
    /\ \A c \in Clients : IsActionSeq(applied[c])
    /\ paused \in [Clients -> BOOLEAN]
    /\ updates \in [Clients -> 0..(MaxTick + 1)]
    /\ ending \in [Teams -> TeamEndings]
    /\ ticksAfterWin \in [Clients -> 0..(MaxTick + 1)]
    /\ submitted \subseteq 1..MaxActionId
    /\ dropped \subseteq submitted

\* Action properties: applied sequences only grow by extension, client
\* and host ticks never go backwards, sealed slots never change.
AppendOnlyProp ==
    [][\A c \in Clients : IsPrefix(applied[c], applied[c]')]_vars

TickMonotonicProp ==
    [][/\ hostTick <= hostTick'
       /\ \A c \in Clients : clientTick[c] <= clientTick[c]']_vars

SealedImmutableProp ==
    [][\A t \in sealedTicks : sealed[t] = sealed'[t]]_vars

\* Every unpaused client tick runs a simulation update until the match
\* is over: no team is stopped while another one still plays, and the
\* updates after a win are not lost.
UpdatesRunUntilGameOverProp ==
    [][\A c \in Clients :
          (/\ clientTick'[c] # clientTick[c]
           /\ ~paused'[c]
           /\ updates[c] < LastUpdate)
              => updates'[c] = updates[c] + 1]_vars

=============================================================================
