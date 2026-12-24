------------------------- MODULE SessionTrace -------------------------
(***************************************************************************)
(* Trace validation for the YouTD2 multiplayer session lifecycle:      *)
(* scope item seven, sixth slice. This module ties the Session design    *)
(* spec to the game through the trace lines the SimBus trace recorder    *)
(* writes to sim_trace.log.                                              *)
(*                                                                         *)
(* No process log holds the whole session. The lobby and the game        *)
(* start happen before any recorder line exists, and the in-game lines   *)
(* this slice uses are written by the host process (the host state       *)
(* line, which carries the lagging player identifiers when a wait        *)
(* begins and an empty list when the wait ends) and by every client      *)
(* process (the lagging list each client receives, and the local team    *)
(* outcome line). Preprocessing merges the lines of every process into   *)
(* one record sequence in the order the lines happened, splits a host    *)
(* state line that names several lagging players into one waiting       *)
(* record per player, and this module validates the merged records.      *)
(*                                                                         *)
(* Each trace step either consumes one record by running the Session     *)
(* action that record stands for, with assertions on the successor       *)
(* state the record implies, or it is a silent step for work the log     *)
(* does not record (see the deviations below). Validation succeeds       *)
(* when TLC, searching depth-first, finds a behavior that consumes       *)
(* every record and then stutters in the done step. A behavior that      *)
(* stops before the last record deadlocks, and TLC reports that          *)
(* deadlock as the validation failure; there is no counterexample        *)
(* trace to read in that case, the diagnosis is the last record          *)
(* consumed and the state it stopped in.                                 *)
(*                                                                         *)
(* Deviations between the log and the design spec, enumerated in plain   *)
(* words from the code (src/singletons/trace_recorder.gd, sim_bus.gd,    *)
(* src/game_scene/game_host.gd, game_client.gd,                         *)
(* src/ui/title_screen/lan_match/setup_lan_game.gd,                     *)
(* src/ui/title_screen/online/setup_online_game.gd):                    *)
(*                                                                         *)
(* There are no recorder lines for creating a lobby, for peers joining   *)
(* or leaving a lobby, for the online transfer to the game match, for    *)
(* peers joining that match, or for either game start. Silent steps      *)
(* cover exactly those design spec actions, each only while the next     *)
(* record is the first waiting record, which is the first line that      *)
(* can observe that a game has started and who is in it, so a silent     *)
(* step can never overtake a record. No single line carries the          *)
(* roster, so preprocessing fills the first record's roster field        *)
(* from the names the merged log carries for this session (the host,     *)
(* the clients that receive a lagging list, and the lagging players),    *)
(* and the silent steps may build exactly that roster and start          *)
(* with exactly it, never a subset. A peer who appears in no line        *)
(* this slice uses cannot be in a roster it validates, and a peer who    *)
(* leaves the lobby before the start simply never appears in that        *)
(* roster, so leaves are not validated in this slice, and the online     *)
(* snapshot the transfer takes is asserted only by the design spec       *)
(* invariant that an online roster equals that snapshot.                 *)
(*                                                                         *)
(* There is no recorder line for a player drop or for the drop view a    *)
(* client applied. The design spec can empty its lagging set only by     *)
(* dropping the lagging players, so a silent drop step covers that       *)
(* action, only just before a resumed record, which is the first line    *)
(* that can observe that the wait ended with nobody lagging. The drop    *)
(* views the drop updates are checked only by the design spec            *)
(* invariants, never against a line, because no line carries them. The   *)
(* code can also end a wait because a lagging player answered the        *)
(* alive check, with no drop at all, and that produces the same          *)
(* resumed line with the same empty lagging list, while the design       *)
(* spec has no step that clears lagging without dropping. A resumed      *)
(* record therefore does not validate which of the two really            *)
(* happened, and the drop set after such a resume rests on the           *)
(* design spec alone.                                                    *)
(*                                                                         *)
(* The lagging list a client receives carries player names, not          *)
(* identifiers, so preprocessing maps the names back to peers through    *)
(* the roster, and two players who share one name stay                   *)
(* indistinguishable in a trace. The design spec holds no per-client     *)
(* lagging view, so a received record is an asserting stutter here:      *)
(* it checks the list it carries equals the design spec lagging set      *)
(* at that moment, and changes nothing. The host sends the list when     *)
(* a wait starts, again while the wait lasts, and again when it ends;    *)
(* the ending send carries an empty list at a moment when the spec       *)
(* lagging set is empty as well, so it would pass the same check, and    *)
(* this slice does not distinguish the sends.                            *)
(*                                                                         *)
(* A host disconnect has no recorder line and no silent step in this     *)
(* slice, because a vanished host writes no further lines of any         *)
(* kind. The host stays alive in every behavior this module validates,   *)
(* and a session whose host is lost mid-game does not validate here.     *)
(*                                                                         *)
(* The outcome line a client writes at the end of its local game is      *)
(* the one line that can observe the game finishing, so it runs the      *)
(* design spec finish step. The design spec records no outcome, only     *)
(* that the game is over, so the won and lost lines run the same step     *)
(* and the outcome itself is not validated in this slice.                *)
(***************************************************************************)
EXTENDS Session, Sequences

CONSTANTS
    Trace,        \* sequence of preprocessed log records (see cfg)
    PeerTwo,      \* two non-host peers of the sample traces below
    PeerThree

ASSUME PeerTwo \in Peers /\ PeerTwo /= Host
ASSUME PeerThree \in Peers /\ PeerThree /= Host /\ PeerThree /= PeerTwo

VARIABLES
    ln           \* number of log records consumed so far

sessionVars == <<phase, lobby, expectedSet, gamePeers, roster, dropped,
                 seen, lagging, hostAlive>>

traceVars == <<phase, lobby, expectedSet, gamePeers, roster, dropped,
               seen, lagging, hostAlive, ln>>

\* The record the next trace step must consume.
Line == Trace[ln + 1]

\* The next record is a log event of the given kind: every trace step
\* that consumes a record starts with this guard.
AtEvent(ev) == ln < Len(Trace) /\ Line.event = ev

\* A silent step consumes no record: it may run only while the next
\* record is the event that could observe its effect, and it leaves
\* the record counter unchanged. Every silent step starts with this
\* guard for its bounding event.
SilentAt(ev) ==
    /\ AtEvent(ev)
    /\ UNCHANGED ln

TraceInit ==
    /\ Init
    /\ ln = 0

\* Silent steps: the design spec actions no log line records, each
\* bounded to just before the first waiting record, per the header.
\* None of them consumes a record. The transport guards inside the
\* design spec actions themselves decide which start path a silent
\* step may take, so one set of steps serves both configs.
SilentCreateLobby ==
    /\ SilentAt("host_waiting")
    /\ CreateLobby

SilentJoinLobby ==
    /\ SilentAt("host_waiting")
    /\ \E p \in Line.roster: JoinLobby(p)

SilentStartLAN ==
    /\ SilentAt("host_waiting")
    /\ lobby = Line.roster
    /\ StartLAN

SilentStartTransfer ==
    /\ SilentAt("host_waiting")
    /\ lobby = Line.roster
    /\ StartTransfer

SilentJoinGameMatch ==
    /\ SilentAt("host_waiting")
    /\ \E p \in Line.roster: JoinGameMatch(p)

SilentStartOnline ==
    /\ SilentAt("host_waiting")
    /\ StartOnline

\* The host began waiting for lagging players: one waiting record
\* per lagging player, per the header, running the disconnect of
\* the player the record names. The successor asserts that player
\* is lagging and that the lagging set holds nobody the line did
\* not name.
IsHostWaiting ==
    /\ AtEvent("host_waiting")
    /\ Disconnect(Line.peer)
    /\ Line.peer \in lagging'
    /\ lagging' \subseteq Line.members
    /\ ln' = ln + 1

\* A client received the lagging player list: an asserting stutter
\* that checks the list against the design spec lagging set, per
\* the header.
IsLaggingReceived ==
    /\ AtEvent("lagging_received")
    /\ Line.members = lagging
    /\ UNCHANGED sessionVars
    /\ ln' = ln + 1

\* A silent drop step, bounded to just before a resumed record,
\* per the header: the design spec drop of every lagging player.
\* The design spec enables it only for the local transport and
\* only while the host is alive, so an online trace can never use
\* it and a resumed record after a wait does not validate there.
SilentDropLagging ==
    /\ SilentAt("host_resumed")
    /\ DropLagging

\* The host stopped waiting: the resumed record, an asserting
\* stutter once nobody is lagging and the line carries the empty
\* list, per the header.
IsHostResumed ==
    /\ AtEvent("host_resumed")
    /\ lagging = {}
    /\ Line.members = {}
    /\ UNCHANGED sessionVars
    /\ ln' = ln + 1

\* The local game ended on a client: the outcome record, running
\* the design spec finish step, per the header.
IsGameFinished ==
    /\ (AtEvent("game_won") \/ AtEvent("game_lost"))
    /\ FinishGame
    /\ phase' = "Over"
    /\ ln' = ln + 1

\* Once every record is consumed the behavior stutters here. A
\* behavior that can take no step before this point is a deadlock,
\* which is how TLC reports that the trace does not validate.
TraceDone ==
    /\ ln = Len(Trace)
    /\ UNCHANGED traceVars

TraceNext ==
    \/ SilentCreateLobby
    \/ SilentJoinLobby
    \/ SilentStartLAN
    \/ SilentStartTransfer
    \/ SilentJoinGameMatch
    \/ SilentStartOnline
    \/ IsHostWaiting
    \/ IsLaggingReceived
    \/ SilentDropLagging
    \/ IsHostResumed
    \/ IsGameFinished
    \/ TraceDone

TraceSpec == TraceInit /\ [][TraceNext]_traceVars

TraceTypeOK ==
    /\ TypeOK
    /\ ln \in 0..Len(Trace)

(***************************************************************************)
(* Sample traces. SampleTrace is a preprocessed merged log in the        *)
(* recorder's line format, one record per step, every record carrying    *)
(* every field (fields a record does not use hold a dummy value). The    *)
(* run it records: a local game starts with the host and both other      *)
(* peers in the roster (the lobby and the start are silent steps);       *)
(* the third peer stops answering, the host waits for it, and the        *)
(* other two clients receive the lagging list naming it; the host        *)
(* drops it and the wait ends; the second peer then stops answering,     *)
(* the host waits, drops it too, and the wait ends; then a client        *)
(* observes its team win and the game is over. OnlineSampleTrace is      *)
(* the same opening for an online game, except that the wait for the     *)
(* second peer never ends in the records, because an online session      *)
(* has no drop step and its lagging set can never empty. BadTrace is     *)
(* the local log with the lagging list of the first received record      *)
(* naming the second peer instead of the third, which no behavior of     *)
(* the design spec can produce, so its config must fail.                 *)
(***************************************************************************)
SampleTrace ==
    << [event |-> "host_waiting", peer |-> PeerThree, members |-> {PeerThree}, roster |-> {Host, PeerTwo, PeerThree}],
       [event |-> "lagging_received", peer |-> Host, members |-> {PeerThree}, roster |-> {Host, PeerTwo, PeerThree}],
       [event |-> "lagging_received", peer |-> PeerTwo, members |-> {PeerThree}, roster |-> {Host, PeerTwo, PeerThree}],
       [event |-> "host_resumed", peer |-> Host, members |-> {}, roster |-> {Host, PeerTwo, PeerThree}],
       [event |-> "host_waiting", peer |-> PeerTwo, members |-> {PeerTwo}, roster |-> {Host, PeerTwo, PeerThree}],
       [event |-> "host_resumed", peer |-> Host, members |-> {}, roster |-> {Host, PeerTwo, PeerThree}],
       [event |-> "game_won", peer |-> Host, members |-> {}, roster |-> {Host, PeerTwo, PeerThree}] >>

OnlineSampleTrace ==
    << [event |-> "host_waiting", peer |-> PeerTwo, members |-> {PeerTwo}, roster |-> {Host, PeerTwo}],
       [event |-> "lagging_received", peer |-> Host, members |-> {PeerTwo}, roster |-> {Host, PeerTwo}] >>

BadTrace ==
    [SampleTrace EXCEPT ![2] =
        [SampleTrace[2] EXCEPT !.members = {PeerTwo}]]

=============================================================================
