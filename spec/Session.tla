---------------------------- MODULE Session ----------------------------
(***************************************************************************)
(* YouTD2 multiplayer session lifecycle: scope item 5.                     *)
(*                                                                         *)
(* Source inventory:                   *)
(*   src/ui/title_screen/lan_match/setup_lan_game.gd - ENet lobby: host    *)
(*     creates the server, clients join, name exchange, start RPC          *)
(*   src/ui/title_screen/online/setup_online_game.gd - Nakama lobby match, *)
(*     transfer to a game match, start when all expected peers connect     *)
(*   src/ui/title_screen/title_screen.gd - start_game RPC carrying the     *)
(*     host-built sorted peer list and the origin seed                     *)
(*   src/game_scene/game_scene.gd - _setup_players builds the roster from  *)
(*     the host peer list; player id is the position in that list          *)
(*   src/game_scene/game_host.gd - lagging-player wait, manual drop of     *)
(*     lagging players (ENet only)                                         *)
(*   src/game_scene/game_client.gd - receive_drop_player_notification      *)
(*   src/singletons/player_manager.gd - roster, drop_player, undropped     *)
(*     player list                                                         *)
(*   src/player/player.gd - drop(): dropped flag, team removal, name       *)
(*     replaced by "<DISCONNECTED>", dropped counts as wave-finished       *)
(*                                                                         *)
(* Textbook model: a session has a defined membership; members join and   *)
(* leave under rules every member can observe; a lost member is detected  *)
(* and removed (or replaced) under a stated policy, possibly with host    *)
(* migration; membership changes are applied consistently by all members, *)
(* so every member agrees on who is in the session at all times.          *)
(*                                                                         *)
(* Deviations from the textbook model, enumerated from the code:           *)
(*  - There is no host migration. The host is peer 1 for the whole       *)
(*      session. GameHost runs only on the host and seals the timeslots    *)
(*      every client ticks from (Lockstep slice), so a lost host halts     *)
(*      the simulation for everyone; no code path ends or transfers the    *)
(*      session. Modeled by HostDisconnect changing nothing but hostAlive. *)
(*  - An in-game disconnect is never detected directly. peer_disconnected*)
(*      is connected only in the LAN lobby setup; GameHost and GameClient  *)
(*      never handle it, and server_disconnected is handled nowhere in     *)
(*      game code. A vanished peer is visible only indirectly, as a       *)
(*      lagging player whose timeslot acks stop arriving. Modeled by      *)
(*      Disconnect adding the peer to lagging and nothing else.           *)
(*  - Dropping a lagging player is a manual host decision. The host      *)
(*      waits in WAITING_FOR_LAGGING_PLAYERS and a human presses the HUD   *)
(*      drop button (EventBus.host_requested_drop_lagging_players). There  *)
(*      is no timeout and no automatic drop. Modeled by leaving            *)
(*      DropLagging always enabled while lagging is non-empty; the wait    *)
(*      itself is the finding.                                             *)
(*  - The drop path is ENet only. _on_host_requested_drop_lagging_players*)
(*      carries the comment "todo: handle non-enet also" and sends ENet    *)
(*      name-map updates; in a Nakama match a lagging player can never be  *)
(*      dropped, so the host can wait forever. Modeled by enabling         *)
(*      DropLagging only when Transport is "ENet"; NoDropOnlineInv holds.  *)
(*  - Drop notifications are sent only to undropped players: the host    *)
(*      iterates PlayerManager.get_undropped_player_list() when sending   *)
(*      receive_drop_player_notification. A player dropped earlier never  *)
(*      learns about later drops, so dropped players' views of the drop   *)
(*      set diverge from everyone else's. Modeled by updating seen only    *)
(*      for peers outside the new drop set; AllViewsAgreeInv is expected  *)
(*      to FAIL (SessionFindings.cfg), a counterexample, not a spec bug.   *)
(*  - A drop is final. The roster is frozen at game start in the host    *)
(*      peer list (Globals game peer list); there is no rejoin. A dropped  *)
(*      player is removed from its team, its name is replaced by           *)
(*      "<DISCONNECTED>", and it counts as wave-finished for wave          *)
(*      completion (Player.wave_is_finished), while its spawner and       *)
(*      creeps keep running (Waves slice). Modeled by roster never     *)
(*      changing after start and dropped only growing.                    *)
(*  - The LAN start has no readiness or fullness gate. The host may      *)
(*      start with any connected subset of the lobby; the only cap is the  *)
(*      ENet server capacity from the team mode, set at create_server.     *)
(*      Modeled by StartLAN requiring only a non-empty lobby.             *)
(*  - The online start waits for an exact headcount. The host snapshots  *)
(*      expected = lobby presence count when start is pressed, creates a   *)
(*      separate game match, and starts only when that many peers have     *)
(*      connected to the game match, after a fixed 1.0 second wall-clock   *)
(*      timer that sits outside the deterministic simulation. A lobby      *)
(*      member who never arrives blocks the start forever; there is no     *)
(*      timeout and no way to start with fewer. Modeled by the             *)
(*      StartOnline guard on expectedSet; the timer is not modeled.       *)
(*  - Leaving the LAN lobby closes the transport peer with no farewell   *)
(*      message (multiplayer_peer.close()). If the host leaves, the lobby  *)
(*      ceases to exist; clients see only a transport disconnect, which    *)
(*      lobby code handles as a player-list refresh. Modeled by            *)
(*      LeaveLobby removing the peer, and the host case resetting the      *)
(*      session to None.                                                   *)
(*                                                                         *)
(* Singleplayer has no session and is out of scope. The simulation itself  *)
(* (timeslots, acks, checksums) is the Lockstep slice; lagging here is     *)
(* only the session-visible shadow of a missing ack stream.               *)
(***************************************************************************)

EXTENDS Naturals, FiniteSets, TLC

CONSTANTS
    Peers,        \* set of peer ids in the model
    Host,         \* the host peer (peer 1 in the code)
    Transport,    \* "ENet" or "Nakama"
    MaxLobby      \* lobby capacity bound (ENet server capacity)

VARIABLES
    phase,        \* "None", "Lobby", "Transfer", "InGame", "Over"
    lobby,        \* set of peers currently in the lobby
    expectedSet,  \* lobby snapshot taken when online start is pressed
    gamePeers,    \* peers connected to the online game match
    roster,       \* frozen membership of the started game, empty before
    dropped,      \* players dropped from the game, as applied by the host
    seen,         \* seen[p]: drop set as applied on peer p's client
    lagging,      \* roster players whose ack stream has stopped
    hostAlive     \* FALSE once the host peer is gone mid-game

vars == <<phase, lobby, expectedSet, gamePeers, roster, dropped, seen,
          lagging, hostAlive>>

EmptySeen == [p \in Peers |-> {}]

TypeOK ==
    /\ phase \in {"None", "Lobby", "Transfer", "InGame", "Over"}
    /\ lobby \subseteq Peers
    /\ expectedSet \subseteq Peers
    /\ gamePeers \subseteq Peers
    /\ roster \subseteq Peers
    /\ dropped \subseteq Peers
    /\ seen \in [Peers -> SUBSET Peers]
    /\ lagging \subseteq Peers
    /\ hostAlive \in BOOLEAN

Init ==
    /\ phase = "None"
    /\ lobby = {}
    /\ expectedSet = {}
    /\ gamePeers = {}
    /\ roster = {}
    /\ dropped = {}
    /\ seen = EmptySeen
    /\ lagging = {}
    /\ hostAlive = TRUE

(***************************************************************************)
(* Lobby                                                                   *)
(***************************************************************************)

CreateLobby ==
    /\ phase = "None"
    /\ phase' = "Lobby"
    /\ lobby' = {Host}
    /\ hostAlive' = TRUE
    /\ UNCHANGED <<expectedSet, gamePeers, roster, dropped, seen, lagging>>

JoinLobby(p) ==
    /\ phase = "Lobby"
    /\ p \in Peers \ {Host}
    /\ p \notin lobby
    /\ Cardinality(lobby) < MaxLobby
    /\ lobby' = lobby \cup {p}
    /\ UNCHANGED <<phase, expectedSet, gamePeers, roster, dropped, seen,
                   lagging, hostAlive>>

\* Leaving is a bare transport close. The host case destroys the
\* lobby for everyone; nobody is sent a farewell or a reason.
LeaveLobby(p) ==
    /\ phase = "Lobby"
    /\ p \in lobby
    /\ IF p = Host
         THEN /\ phase' = "None"
              /\ lobby' = {}
         ELSE /\ lobby' = lobby \ {p}
              /\ UNCHANGED phase
    /\ UNCHANGED <<expectedSet, gamePeers, roster, dropped, seen, lagging,
                   hostAlive>>

(***************************************************************************)
(* Game start                                                              *)
(***************************************************************************)

\* LAN start fires with whatever subset of the lobby is connected.
StartLAN ==
    /\ Transport = "ENet"
    /\ phase = "Lobby"
    /\ roster' = lobby
    /\ phase' = "InGame"
    /\ dropped' = {}
    /\ seen' = EmptySeen
    /\ lagging' = {}
    /\ UNCHANGED <<lobby, expectedSet, gamePeers, hostAlive>>

\* Online start first moves the lobby to a separate game match and
\* snapshots the expected headcount from the lobby presences.
StartTransfer ==
    /\ Transport = "Nakama"
    /\ phase = "Lobby"
    /\ expectedSet' = lobby
    /\ gamePeers' = {Host}
    /\ phase' = "Transfer"
    /\ UNCHANGED <<lobby, roster, dropped, seen, lagging, hostAlive>>

JoinGameMatch(p) ==
    /\ phase = "Transfer"
    /\ p \in lobby \ gamePeers
    /\ gamePeers' = gamePeers \cup {p}
    /\ UNCHANGED <<phase, lobby, expectedSet, roster, dropped, seen,
                   lagging, hostAlive>>

\* A lobby member who leaves during the transfer never arrives, and the
\* snapshot is not revised: the start below can never fire again.
LeaveDuringTransfer(p) ==
    /\ phase = "Transfer"
    /\ p \in lobby
    /\ p /= Host
    /\ lobby' = lobby \ {p}
    /\ gamePeers' = gamePeers \ {p}
    /\ UNCHANGED <<phase, expectedSet, roster, dropped, seen, lagging,
                   hostAlive>>

\* The game starts exactly when the expected headcount is connected.
StartOnline ==
    /\ Transport = "Nakama"
    /\ phase = "Transfer"
    /\ gamePeers = expectedSet
    /\ roster' = gamePeers
    /\ phase' = "InGame"
    /\ dropped' = {}
    /\ seen' = EmptySeen
    /\ lagging' = {}
    /\ UNCHANGED <<lobby, expectedSet, gamePeers, hostAlive>>

(***************************************************************************)
(* In game                                                                 *)
(***************************************************************************)

\* A peer vanishes at the transport level. Nobody is notified; the
\* only session-visible effect is that its ack stream stops, which the
\* host sees as lagging (Lockstep slice).
Disconnect(p) ==
    /\ phase = "InGame"
    /\ p \in roster \ dropped
    /\ p \notin lagging
    /\ lagging' = lagging \cup {p}
    /\ UNCHANGED <<phase, lobby, expectedSet, gamePeers, roster, dropped,
                   seen, hostAlive>>

\* A human host decision, ENet only, while someone lags.
\* Only undropped peers are notified, so seen advances only for
\* peers outside the new drop set; dropped peers keep their stale view.
DropLagging ==
    /\ phase = "InGame"
    /\ Transport = "ENet"
    /\ hostAlive
    /\ lagging /= {}
    /\ LET newDropped == dropped \cup lagging
       IN  /\ dropped' = newDropped
           /\ seen' = [q \in Peers |->
                        IF q \in roster \ newDropped
                          THEN newDropped
                          ELSE seen[q]]
    /\ lagging' = {}
    /\ UNCHANGED <<phase, lobby, expectedSet, gamePeers, roster, hostAlive>>

\* The host is gone. There is no migration and no session end; the
\* state simply stops changing in every way that needs the host.
HostDisconnect ==
    /\ phase = "InGame"
    /\ hostAlive
    /\ Host \in roster
    /\ hostAlive' = FALSE
    /\ UNCHANGED <<phase, lobby, expectedSet, gamePeers, roster, dropped,
                   seen, lagging>>

\* The game can end only while the host is present to run it.
FinishGame ==
    /\ phase = "InGame"
    /\ hostAlive
    /\ phase' = "Over"
    /\ UNCHANGED <<lobby, expectedSet, gamePeers, roster, dropped, seen,
                   lagging, hostAlive>>

Next ==
    \/ CreateLobby
    \/ \E p \in Peers: JoinLobby(p)
    \/ \E p \in Peers: LeaveLobby(p)
    \/ StartLAN
    \/ StartTransfer
    \/ \E p \in Peers: JoinGameMatch(p)
    \/ \E p \in Peers: LeaveDuringTransfer(p)
    \/ StartOnline
    \/ \E p \in Peers: Disconnect(p)
    \/ DropLagging
    \/ HostDisconnect
    \/ FinishGame

Spec == Init /\ [][Next]_vars

(***************************************************************************)
(* Invariants                                                              *)
(***************************************************************************)

HostInLobbyInv ==
    phase \in {"Lobby", "Transfer"} => Host \in lobby

\* Once started, the roster exists, contains the host, and is drawn
\* from the lobby the host started with.
RosterInv ==
    phase \in {"InGame", "Over"} =>
        /\ roster /= {}
        /\ Host \in roster
        /\ roster \subseteq lobby

\* An online game starts with exactly the snapshotted lobby.
OnlineStartExactInv ==
    (Transport = "Nakama" /\ phase \in {"InGame", "Over"}) =>
        roster = expectedSet

DropInv ==
    /\ dropped \subseteq roster
    /\ dropped \cap lagging = {}
    /\ lagging \subseteq roster

\* Every peer's applied drop set is a subset of the host's, and peers
\* still in the game hold the exact host view. Only dropped peers may
\* lag behind; that lag is the findings counterexample.
SeenInv ==
    \A q \in Peers:
        /\ seen[q] \subseteq dropped
        /\ (q \in roster \ dropped) => seen[q] = dropped

\* Without the ENet drop path, nobody is ever dropped online.
NoDropOnlineInv ==
    Transport = "Nakama" => dropped = {}

\* With the host gone, the session makes no membership
\* progress; stated here in state form for the drop set and phase.
HostLossInv ==
    (phase = "InGame" /\ ~hostAlive) => dropped \cap lagging = {}

(***************************************************************************)
(* Properties                                                              *)
(***************************************************************************)

\* The drop set never shrinks.
DropMonotonicProp ==
    [][dropped \subseteq dropped']_vars

\* The roster is set once and never revised.
RosterStableProp ==
    [][roster /= {} => roster' = roster]_vars

\* After the host is lost, no drop can be applied by anyone.
NoDropWithoutHostProp ==
    [][(phase = "InGame" /\ ~hostAlive) => dropped' = dropped]_vars

\* Textbook expectation, expected to FAIL: every roster member
\* agrees on the drop set. Checked in SessionFindings.cfg.
AllViewsAgreeInv ==
    \A q \in roster: seen[q] = dropped

=============================================================================
