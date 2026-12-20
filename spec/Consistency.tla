--------------------------- MODULE Consistency ---------------------------
(***************************************************************************)
(* YouTD2 client-visible consistency: scope item 6.                        *)
(*                                                                         *)
(* This is the deliberately high-level second spec of the smart casual     *)
(* method: it models only what a player can observe on their own client,   *)
(* plus the ghost state needed to state the guarantees. It has no host     *)
(* queues, no network and no internal simulation state beyond the sealed   *)
(* action prefix each client has executed, which is the Lockstep slice     *)
(* reduced to its client-visible shadow.                                   *)
(*                                                                         *)
(* Source inventory:                   *)
(*   src/game_scene/game_client.gd - add_action sends the action to the    *)
(*     host with no acknowledgement; _do_tick executes sealed slots and    *)
(*     the local HUD reads the resulting local state; _paused_by_host;     *)
(*     receive_desync_notification only push_error-logs and returns        *)
(*     checksum data (no HUD change); set_lagging_players drives the      *)
(*     waiting-for-lagging-players HUD indicator;                        *)
(*     receive_drop_player_notification applies a drop locally.          *)
(*   src/game_scene/game_host.gd - _verify_checksums compares every       *)
(*     undropped player's checksum for a tick against the authority        *)
(*     (peer 1) player once all of them have arrived, shows the desync     *)
(*     HUD indicator on the host only, latches it (_showed_desync_         *)
(*     indicator), and RPCs the notification to undropped clients; drop    *)
(*     notifications are likewise sent only to undropped players; the      *)
(*     lagging-player name list is broadcast with set_lagging_players.rpc. *)
(*   src/actions/action_chat.gd - chat is an ordinary serialized action:   *)
(*     a chat message becomes visible on every client only when its slot   *)
(*     executes, through hud.add_chat_message.                             *)
(*   src/player/team.gd - _do_game_win and _do_game_lose are separate      *)
(*     paths with separate messages and signals; win does not stop the     *)
(*     simulation and lose does not retract a win (Waves slice).       *)
(*   src/ui/hud/hud.gd - show_desync_indicator, the lagging indicator,     *)
(*     chat, and the win/lose messages are the player-visible surface.     *)
(*                                                                         *)
(* Textbook model (the public guarantees a player would assume):           *)
(*   - Every client that has executed the same prefix of the sealed action *)
(*     sequence observes the same game state and the same pause state.     *)
(*   - An action a player submits is either executed for everyone or the   *)
(*     submitter learns that it was refused.                               *)
(*   - Observations never go backwards: executed actions are not undone    *)
(*     and a later observation reflects at least as much as an earlier     *)
(*     one.                                                                *)
(*   - A divergence between clients is detected and shown to the players   *)
(*     it affects.                                                         *)
(*   - Every player agrees on who has been dropped, and the game ends      *)
(*     in at most one outcome.                                             *)
(*                                                                         *)
(* Deviations from the textbook model, enumerated from the code:           *)
(*  - There is no submission acknowledgement of any kind. GameClient.    *)
(*      add_action fires the RPC and the UI shows nothing; the first       *)
(*      visible sign of an action is its effect (or its chat line) when    *)
(*      the sealed slot executes on the observing client. Modeled by       *)
(*      Submit changing no observation variable.                           *)
(*  - Actions submitted while the host waits for lagging players are     *)
(*      silently dropped (Lockstep slice): never sealed, never executed,      *)
(*      and the submitter is never told. A chat line sent during the wait  *)
(*      simply never appears, on any client, including the sender's.       *)
(*      Modeled by the SilentlyDropped branch of Submit;                   *)
(*      NoSilentDropInv is expected to FAIL (ConsistencyFindings.cfg).     *)
(*  - Desync visibility is host-only. Only the host's HUD gets the       *)
(*      desync indicator, and only once (the latch). Other clients get a   *)
(*      notification RPC that only writes a push_error log and returns     *)
(*      checksum data; nothing on their screen changes. Modeled by         *)
(*      desyncSeen being set only for the Authority client;                *)
(*      ClientBlindInv holds as an invariant, as a warning, not a virtue.  *)
(*  - A whole class of divergences is invisible to the checksum: each    *)
(*      integer field contributes one byte (value mod 256) to the MD5      *)
(*      (Lockstep slice). Modeled by Diverge adding exactly 256 to     *)
(*      one client's abstract state value, which leaves its checksum       *)
(*      unchanged; CheckedDivergenceDetectedInv is expected to FAIL.       *)
(*  - A checksum comparison happens only once all undropped players'    *)
(*      checksums for that tick have arrived, and only against the         *)
(*      authority player's. A player who never sends one (disconnected     *)
(*      but not yet dropped) blocks detection for that tick indefinitely,  *)
(*      and there is no per-client "you desynced" outcome: the game         *)
(*      continues after detection, nobody is kicked (the code carries a    *)
(*      TODO for that). Modeled by the ChecksumCheck guard and by          *)
(*      detection changing only desyncSeen and the notified ghost set.     *)
(*  - Drop views diverge (the Session slice finding, restated as a visible guarantee):  *)
(*      drop notifications go only to undropped players, so a dropped      *)
(*      player's client never applies later drops, not even, for the       *)
(*      first drop, a notification about itself that the others got.       *)
(*      Modeled by DropPlayer updating knownDropped only for clients       *)
(*      outside the new drop set; AllViewsAgreeOnDropsInv is expected      *)
(*      to FAIL (ConsistencyFindings.cfg).                                *)
(*  - Win and lose are not exclusive and neither is terminal for the     *)
(*      other (Waves slice): _do_game_win sets the finished flag (except in   *)
(*      neverending mode, where play visibly continues after the win       *)
(*      message) but removes no creeps and stops no spawners, and a        *)
(*      later leak can still run _do_game_lose. A player can therefore     *)
(*      observe first a win and then a loss in the same game. Modeled by   *)
(*      ended reaching "WonLost" from either order. The neverending-mode   *)
(*      continuation itself is not modeled.                                *)
(*  - The lagging-player indicator is the one symmetric broadcast: the   *)
(*      host sends the lagging name list to every client (and clears it    *)
(*      per undropped client after a drop). It is still only a snapshot:   *)
(*      between broadcasts a client's list can be stale, so completeness   *)
(*      is not claimed, only soundness (LagViewSoundInv). Modeled by       *)
(*      BroadcastLagging copying the frozen set into every non-frozen      *)
(*      client's lagView.                                                 *)
(*  - Local-only presentation state is not part of the consistency       *)
(*      model at all: camera position, unit selection panels and build     *)
(*      menus live on one client and are never synchronized, so two        *)
(*      players' screens legitimately differ in everything except the      *)
(*      simulated state this spec covers. Not modeled, by design.          *)
(*                                                                         *)
(* Divergence itself (Diverge) is a fault action, not a claim that the     *)
(* code diverges on its own: it stands for any implementation or platform  *)
(* fault the checksum is supposed to catch, so the detection guarantees    *)
(* can be stated and checked.                                              *)
(***************************************************************************)

EXTENDS Naturals, FiniteSets, TLC

CONSTANTS
    Clients,      \* set of client ids in the model
    Authority,    \* the authority client (peer 1, the host's own client)
    MaxActions    \* number of distinct action ids

ASSUME Authority \in Clients /\ MaxActions >= 1

ActionIds == 1..MaxActions

\* Action 1 is a plain state-changing action, action 2 toggles pause;
\* with more ids the kinds alternate. Effects are abstract state units.
KindOf(a) == IF a % 2 = 1 THEN "Normal" ELSE "PauseToggle"
EffectOf(a) == IF KindOf(a) = "Normal" THEN 1 ELSE 0

EndStates == {"None", "Won", "Lost", "WonLost"}
EndRank(e) == CASE e = "None" -> 0
                [] e = "Won" -> 1
                [] e = "Lost" -> 1
                [] e = "WonLost" -> 2

VARIABLES
    sealedAct,     \* sealedAct[i]: action id in sealed position i, 0 if none
    sealedLen,     \* number of sealed positions
    pendingAct,    \* pendingAct[i]: submitted, not yet sealed, position i
    pendingLen,    \* number of pending positions
    submitState,   \* per action: None, Pending, Sealed, SilentlyDropped
    submittedBy,   \* per action: submitting client, or "None"
    hostWaiting,   \* host is waiting for lagging players
    execCount,     \* per client: sealed prefix length executed locally
    diverged,      \* per client: fault ghost, local state is off by 256
    divergedTick,  \* per client: execCount when the divergence appeared
    frozen,        \* per client: disconnected, executes and observes no more
    actualDropped, \* players the host has dropped
    knownDropped,  \* per client: drop set as applied on that client
    lagView,       \* per client: frozen set as last broadcast to it
    ended,         \* global game outcome so far
    lastChecked,   \* sealed prefix length covered by the last checksum check
    desyncSeen,    \* per client: the desync indicator is visible there
    sawMismatch,   \* ghost: a checksum check found a mismatch
    notified,      \* ghost: clients the host sent a desync notification to
    obsTick,       \* per client: execCount at its last observation
    obsVal,        \* per client: abstract state value at that observation
    obsPaused,     \* per client: pause state at that observation
    obsDiv,        \* per client: diverged flag at that observation
    obsEnd,        \* per client: outcome snapshot (refreshed only when
                   \* the client is caught up, as end screens are reached
                   \* from the local simulation)
    hasObs         \* per client: it has observed at least once

vars == <<sealedAct, sealedLen, pendingAct, pendingLen, submitState,
          submittedBy, hostWaiting, execCount, diverged, divergedTick,
          frozen, actualDropped, knownDropped, lagView, ended, lastChecked,
          desyncSeen, sawMismatch, notified, obsTick, obsVal, obsPaused,
          obsDiv, obsEnd, hasObs>>

RECURSIVE ValueAfter(_)
RECURSIVE PausedAfter(_)

\* The deterministic abstract state after a sealed prefix: a function of
\* the prefix only, which is the whole content of the agreement guarantee.
ValueAfter(n) ==
    IF n = 0 THEN 0
    ELSE ValueAfter(n - 1) + EffectOf(sealedAct[n])

PausedAfter(n) ==
    IF n = 0 THEN FALSE
    ELSE IF KindOf(sealedAct[n]) = "PauseToggle"
         THEN ~PausedAfter(n - 1)
         ELSE PausedAfter(n - 1)

ActualVal(c) == ValueAfter(execCount[c]) + IF diverged[c] THEN 256 ELSE 0

\* The checksum sees the value mod 256, so a +256 divergence matches.
Checksum(c) == ActualVal(c) % 256

CountIn(f, len, a) == Cardinality({i \in 1..len : f[i] = a})
FrozenSet == {c \in Clients : frozen[c]}

\* TLC view for the main config: submittedBy and divergedTick guard no
\* action and appear in no main-config invariant (divergedTick is read
\* only by the findings invariant), so they are projected out, as with
\* the ghost counters in the Towers slice.
ConsistencyView == <<sealedAct, sealedLen, pendingAct, pendingLen,
                     submitState, hostWaiting, execCount, diverged,
                     frozen, actualDropped, knownDropped, lagView, ended,
                     lastChecked, desyncSeen, sawMismatch, notified,
                     obsTick, obsVal, obsPaused, obsDiv, obsEnd, hasObs>>

Init ==
    /\ sealedAct = [i \in ActionIds |-> 0]
    /\ sealedLen = 0
    /\ pendingAct = [i \in ActionIds |-> 0]
    /\ pendingLen = 0
    /\ submitState = [a \in ActionIds |-> "None"]
    /\ submittedBy = [a \in ActionIds |-> "None"]
    /\ hostWaiting = FALSE
    /\ execCount = [c \in Clients |-> 0]
    /\ diverged = [c \in Clients |-> FALSE]
    /\ divergedTick = [c \in Clients |-> 0]
    /\ frozen = [c \in Clients |-> FALSE]
    /\ actualDropped = {}
    /\ knownDropped = [c \in Clients |-> {}]
    /\ lagView = [c \in Clients |-> {}]
    /\ ended = "None"
    /\ lastChecked = 0
    /\ desyncSeen = [c \in Clients |-> FALSE]
    /\ sawMismatch = FALSE
    /\ notified = {}
    /\ obsTick = [c \in Clients |-> 0]
    /\ obsVal = [c \in Clients |-> 0]
    /\ obsPaused = [c \in Clients |-> FALSE]
    /\ obsDiv = [c \in Clients |-> FALSE]
    /\ obsEnd = [c \in Clients |-> "None"]
    /\ hasObs = [c \in Clients |-> FALSE]

(***************************************************************************)
(* Actions                                                                 *)
(***************************************************************************)

\* Submission itself is invisible; while the host waits, the action
\* is silently dropped instead of queued.
Submit(c, a) ==
    /\ submitState[a] = "None"
    /\ ~frozen[c]
    /\ c \notin actualDropped
    /\ submittedBy' = [submittedBy EXCEPT ![a] = c]
    /\ IF hostWaiting
       THEN /\ submitState' = [submitState EXCEPT ![a] = "SilentlyDropped"]
            /\ UNCHANGED <<sealedAct, sealedLen, pendingAct, pendingLen>>
       ELSE /\ pendingLen < MaxActions
            /\ submitState' = [submitState EXCEPT ![a] = "Pending"]
            /\ pendingAct' = [pendingAct EXCEPT ![pendingLen + 1] = a]
            /\ pendingLen' = pendingLen + 1
            /\ UNCHANGED <<sealedAct, sealedLen>>
    /\ UNCHANGED <<hostWaiting, execCount, diverged, divergedTick, frozen,
                   actualDropped, knownDropped, lagView, ended, lastChecked,
                   desyncSeen, sawMismatch, notified, obsTick, obsVal,
                   obsPaused, obsDiv, obsEnd, hasObs>>

HostWaitStart ==
    /\ ~hostWaiting
    /\ \E c \in Clients : frozen[c]
    /\ hostWaiting' = TRUE
    /\ UNCHANGED <<sealedAct, sealedLen, pendingAct, pendingLen,
                   submitState, submittedBy, execCount, diverged,
                   divergedTick, frozen, actualDropped, knownDropped,
                   lagView, ended, lastChecked, desyncSeen, sawMismatch,
                   notified, obsTick, obsVal, obsPaused, obsDiv, obsEnd,
                   hasObs>>

HostWaitStop ==
    /\ hostWaiting
    /\ hostWaiting' = FALSE
    /\ UNCHANGED <<sealedAct, sealedLen, pendingAct, pendingLen,
                   submitState, submittedBy, execCount, diverged,
                   divergedTick, frozen, actualDropped, knownDropped,
                   lagView, ended, lastChecked, desyncSeen, sawMismatch,
                   notified, obsTick, obsVal, obsPaused, obsDiv, obsEnd,
                   hasObs>>

\* The host seals the whole pending queue as one slot batch, in submission
\* order. Sealing stops while the host waits or is itself gone.
Seal ==
    /\ ~hostWaiting
    /\ ~frozen[Authority]
    /\ pendingLen > 0
    /\ sealedAct' = [i \in ActionIds |->
                        IF i <= sealedLen THEN sealedAct[i]
                        ELSE IF i <= sealedLen + pendingLen
                             THEN pendingAct[i - sealedLen]
                             ELSE 0]
    /\ sealedLen' = sealedLen + pendingLen
    /\ pendingAct' = [i \in ActionIds |-> 0]
    /\ pendingLen' = 0
    /\ submitState' = [a \in ActionIds |->
                        IF submitState[a] = "Pending"
                        THEN "Sealed" ELSE submitState[a]]
    /\ UNCHANGED <<submittedBy, hostWaiting, execCount, diverged,
                   divergedTick, frozen, actualDropped, knownDropped,
                   lagView, ended, lastChecked, desyncSeen, sawMismatch,
                   notified, obsTick, obsVal, obsPaused, obsDiv, obsEnd,
                   hasObs>>

\* A client executes the next sealed action. Execution is in sealed order
\* and exactly once per client because execCount only advances.
Execute(c) ==
    /\ ~frozen[c]
    /\ execCount[c] < sealedLen
    /\ execCount' = [execCount EXCEPT ![c] = execCount[c] + 1]
    /\ UNCHANGED <<sealedAct, sealedLen, pendingAct, pendingLen,
                   submitState, submittedBy, hostWaiting, diverged,
                   divergedTick, frozen, actualDropped, knownDropped,
                   lagView, ended, lastChecked, desyncSeen, sawMismatch,
                   notified, obsTick, obsVal, obsPaused, obsDiv, obsEnd,
                   hasObs>>

\* The fault action: one client's local state silently gains 256 abstract
\* units, the class the checksum cannot see.
Diverge(c) ==
    /\ ~diverged[c]
    /\ execCount[c] > 0
    /\ diverged' = [diverged EXCEPT ![c] = TRUE]
    /\ divergedTick' = [divergedTick EXCEPT ![c] = execCount[c]]
    /\ UNCHANGED <<sealedAct, sealedLen, pendingAct, pendingLen,
                   submitState, submittedBy, hostWaiting, execCount,
                   frozen, actualDropped, knownDropped, lagView, ended,
                   lastChecked, desyncSeen, sawMismatch, notified, obsTick,
                   obsVal, obsPaused, obsDiv, obsEnd, hasObs>>

\* One comparison per covered prefix, only once every undropped
\* client has caught up and sent its checksum, and only against the
\* authority's; only the authority client's indicator is set.
ChecksumCheck ==
    /\ Authority \notin actualDropped
    /\ sealedLen > 0
    /\ lastChecked < sealedLen
    /\ \A c \in Clients \ actualDropped : execCount[c] = sealedLen
    /\ LET mismatch == \E c \in Clients \ actualDropped :
                           Checksum(c) # Checksum(Authority)
       IN /\ lastChecked' = sealedLen
          /\ sawMismatch' = sawMismatch \/ mismatch
          /\ desyncSeen' = [desyncSeen EXCEPT
                                ![Authority] = desyncSeen[Authority] \/ mismatch]
          /\ notified' = IF mismatch
                         THEN notified \cup (Clients \ actualDropped)
                         ELSE notified
    /\ UNCHANGED <<sealedAct, sealedLen, pendingAct, pendingLen,
                   submitState, submittedBy, hostWaiting, execCount,
                   diverged, divergedTick, frozen, actualDropped,
                   knownDropped, lagView, ended, obsTick, obsVal,
                   obsPaused, obsDiv, obsEnd, hasObs>>

\* A player looks at their screen: a snapshot of the locally executed
\* state. The outcome snapshot refreshes only when caught up.
Observe(c) ==
    /\ ~frozen[c]
    /\ obsTick' = [obsTick EXCEPT ![c] = execCount[c]]
    /\ obsVal' = [obsVal EXCEPT ![c] = ActualVal(c)]
    /\ obsPaused' = [obsPaused EXCEPT ![c] = PausedAfter(execCount[c])]
    /\ obsDiv' = [obsDiv EXCEPT ![c] = diverged[c]]
    /\ obsEnd' = [obsEnd EXCEPT ![c] = IF execCount[c] = sealedLen
                                        THEN ended ELSE obsEnd[c]]
    /\ hasObs' = [hasObs EXCEPT ![c] = TRUE]
    /\ UNCHANGED <<sealedAct, sealedLen, pendingAct, pendingLen,
                   submitState, submittedBy, hostWaiting, execCount,
                   diverged, divergedTick, frozen, actualDropped,
                   knownDropped, lagView, ended, lastChecked, desyncSeen,
                   sawMismatch, notified>>

\* The host drops a player from the lagging wait; the notification is
\* applied only on clients outside the new drop set.
DropPlayer(t) ==
    /\ hostWaiting
    /\ t \notin actualDropped
    /\ actualDropped' = actualDropped \cup {t}
    /\ knownDropped' = [c \in Clients |->
                            IF c \in actualDropped'
                            THEN knownDropped[c]
                            ELSE knownDropped[c] \cup {t}]
    /\ UNCHANGED <<sealedAct, sealedLen, pendingAct, pendingLen,
                   submitState, submittedBy, hostWaiting, execCount,
                   diverged, divergedTick, frozen, lagView, ended,
                   lastChecked, desyncSeen, sawMismatch, notified, obsTick,
                   obsVal, obsPaused, obsDiv, obsEnd, hasObs>>

Disconnect(c) ==
    /\ ~frozen[c]
    /\ frozen' = [frozen EXCEPT ![c] = TRUE]
    /\ UNCHANGED <<sealedAct, sealedLen, pendingAct, pendingLen,
                   submitState, submittedBy, hostWaiting, execCount,
                   diverged, divergedTick, actualDropped, knownDropped,
                   lagView, ended, lastChecked, desyncSeen, sawMismatch,
                   notified, obsTick, obsVal, obsPaused, obsDiv, obsEnd,
                   hasObs>>

\* The lagging list is broadcast; frozen clients receive nothing more.
BroadcastLagging ==
    /\ \E c \in Clients : ~frozen[c] /\ lagView[c] # FrozenSet
    /\ lagView' = [c \in Clients |-> IF frozen[c] THEN lagView[c]
                                      ELSE FrozenSet]
    /\ UNCHANGED <<sealedAct, sealedLen, pendingAct, pendingLen,
                   submitState, submittedBy, hostWaiting, execCount,
                   diverged, divergedTick, frozen, actualDropped,
                   knownDropped, ended, lastChecked, desyncSeen,
                   sawMismatch, notified, obsTick, obsVal, obsPaused,
                   obsDiv, obsEnd, hasObs>>

\* Win and lose are independent paths; either can follow the other.
EndWin ==
    /\ ended \in {"None", "Lost"}
    /\ sealedLen > 0
    /\ execCount[Authority] = sealedLen
    /\ ended' = IF ended = "None" THEN "Won" ELSE "WonLost"
    /\ UNCHANGED <<sealedAct, sealedLen, pendingAct, pendingLen,
                   submitState, submittedBy, hostWaiting, execCount,
                   diverged, divergedTick, frozen, actualDropped,
                   knownDropped, lagView, lastChecked, desyncSeen,
                   sawMismatch, notified, obsTick, obsVal, obsPaused,
                   obsDiv, obsEnd, hasObs>>

EndLose ==
    /\ ended \in {"None", "Won"}
    /\ sealedLen > 0
    /\ execCount[Authority] = sealedLen
    /\ ended' = IF ended = "None" THEN "Lost" ELSE "WonLost"
    /\ UNCHANGED <<sealedAct, sealedLen, pendingAct, pendingLen,
                   submitState, submittedBy, hostWaiting, execCount,
                   diverged, divergedTick, frozen, actualDropped,
                   knownDropped, lagView, lastChecked, desyncSeen,
                   sawMismatch, notified, obsTick, obsVal, obsPaused,
                   obsDiv, obsEnd, hasObs>>

Next ==
    \/ \E c \in Clients, a \in ActionIds : Submit(c, a)
    \/ HostWaitStart
    \/ HostWaitStop
    \/ Seal
    \/ \E c \in Clients : Execute(c)
    \/ \E c \in Clients : Diverge(c)
    \/ ChecksumCheck
    \/ \E c \in Clients : Observe(c)
    \/ \E t \in Clients : DropPlayer(t)
    \/ \E c \in Clients : Disconnect(c)
    \/ BroadcastLagging
    \/ EndWin
    \/ EndLose

Spec == Init /\ [][Next]_vars

(***************************************************************************)
(* Invariants                                                              *)
(***************************************************************************)

TypeOK ==
    /\ sealedAct \in [ActionIds -> ActionIds \cup {0}]
    /\ sealedLen \in 0..MaxActions
    /\ pendingAct \in [ActionIds -> ActionIds \cup {0}]
    /\ pendingLen \in 0..MaxActions
    /\ submitState \in [ActionIds ->
                            {"None", "Pending", "Sealed", "SilentlyDropped"}]
    /\ submittedBy \in [ActionIds -> Clients \cup {"None"}]
    /\ hostWaiting \in BOOLEAN
    /\ execCount \in [Clients -> 0..MaxActions]
    /\ diverged \in [Clients -> BOOLEAN]
    /\ divergedTick \in [Clients -> 0..MaxActions]
    /\ frozen \in [Clients -> BOOLEAN]
    /\ actualDropped \subseteq Clients
    /\ knownDropped \in [Clients -> SUBSET Clients]
    /\ lagView \in [Clients -> SUBSET Clients]
    /\ ended \in EndStates
    /\ lastChecked \in 0..MaxActions
    /\ desyncSeen \in [Clients -> BOOLEAN]
    /\ sawMismatch \in BOOLEAN
    /\ notified \subseteq Clients
    /\ obsTick \in [Clients -> 0..MaxActions]
    /\ obsVal \in [Clients -> 0..(MaxActions + 256)]
    /\ obsPaused \in [Clients -> BOOLEAN]
    /\ obsDiv \in [Clients -> BOOLEAN]
    /\ obsEnd \in [Clients -> EndStates]
    /\ hasObs \in [Clients -> BOOLEAN]

\* The sealed and pending sequences hold exactly the actions in the
\* matching submission state, each exactly once and in submission order;
\* a silently dropped action is in neither (bookkeeping).
QueueContentInv ==
    /\ \A i \in 1..MaxActions :
           (i <= sealedLen /\ sealedAct[i] \in ActionIds)
           \/ (i > sealedLen /\ sealedAct[i] = 0)
    /\ \A i \in 1..MaxActions :
           (i <= pendingLen /\ pendingAct[i] \in ActionIds)
           \/ (i > pendingLen /\ pendingAct[i] = 0)
    /\ \A a \in ActionIds :
           /\ (submitState[a] = "Sealed") = (CountIn(sealedAct, sealedLen, a) = 1)
           /\ (submitState[a] = "Pending") = (CountIn(pendingAct, pendingLen, a) = 1)
           /\ submitState[a] \in {"SilentlyDropped", "None"} =>
                  CountIn(sealedAct, sealedLen, a) = 0
                  /\ CountIn(pendingAct, pendingLen, a) = 0
    /\ sealedLen + pendingLen <= MaxActions

ExecPrefixInv ==
    /\ \A c \in Clients : execCount[c] <= sealedLen
    /\ lastChecked <= sealedLen

\* Every observation is exactly the deterministic state of the prefix it
\* claims: value (including a recorded divergence) and pause state are
\* functions of the sealed prefix, so two clients observing the same
\* prefix in the same divergence state observe the same thing.
ObsConsistentInv ==
    \A c \in Clients :
        hasObs[c] =>
            /\ obsTick[c] <= sealedLen
            /\ obsVal[c] = ValueAfter(obsTick[c])
                               + IF obsDiv[c] THEN 256 ELSE 0
            /\ obsPaused[c] = PausedAfter(obsTick[c])
            /\ EndRank(obsEnd[c]) <= EndRank(ended)

AgreementInv ==
    \A c, d \in Clients :
        hasObs[c] /\ hasObs[d] /\ obsTick[c] = obsTick[d]
            /\ obsDiv[c] = obsDiv[d]
            => obsVal[c] = obsVal[d] /\ obsPaused[c] = obsPaused[d]

DropViewSoundInv ==
    \A c \in Clients : knownDropped[c] \subseteq actualDropped

LagViewSoundInv ==
    \A c \in Clients : lagView[c] \subseteq FrozenSet

\* As checked facts: the indicator exists only on the authority
\* client, it is set exactly when a check found a mismatch, and a
\* notification implies a mismatch was found.
DesyncVisibilityInv ==
    /\ \A c \in Clients : c # Authority => ~desyncSeen[c]
    /\ desyncSeen[Authority] = sawMismatch
    /\ notified # {} => sawMismatch

(***************************************************************************)
(* Action properties                                                       *)
(***************************************************************************)

ExecMonotonicProp ==
    [][\A c \in Clients : execCount'[c] >= execCount[c]]_vars

ObsMonotonicProp ==
    [][\A c \in Clients : obsTick'[c] >= obsTick[c]]_vars

FrozenStableProp ==
    [][\A c \in Clients : frozen[c] => execCount'[c] = execCount[c]]_vars

EndedMonotonicProp ==
    [][EndRank(ended') >= EndRank(ended)]_vars

DropMonotonicProp ==
    [][actualDropped \subseteq actualDropped']_vars

(***************************************************************************)
(* Textbook expectations the code does not meet. These are NOT in the      *)
(* main config; ConsistencyFindings.cfg checks them and is expected to     *)
(* fail. Each was also checked individually during the slice run.          *)
(***************************************************************************)

\* Every client agrees on the drop set.
AllViewsAgreeOnDropsInv ==
    \A c \in Clients : knownDropped[c] = actualDropped

\* No submitted action is silently dropped.
NoSilentDropInv ==
    \A a \in ActionIds : submitState[a] # "SilentlyDropped"

\* A divergence at a position a checksum check has already covered
\* has been shown on the authority client's indicator.
CheckedDivergenceDetectedInv ==
    \A c \in Clients :
        diverged[c] /\ divergedTick[c] <= lastChecked
            /\ c \notin actualDropped
            => desyncSeen[Authority]

=============================================================================
