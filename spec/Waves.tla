---------------------------- MODULE Waves ----------------------------
(***************************************************************************)
(* YouTD2 wave and creep lifecycle: scope item 3.    *)
(*                                                                         *)
(* Source inventory (clone at 0c5aeb8, read 2026-12-17):                   *)
(*   src/creeps/wave.gd            - Wave.State, alive-creep list, finish  *)
(*   src/creeps/wave_spawner.gd    - per-player waves, wave_finished gate  *)
(*   src/creeps/creep_spawner.gd   - timed spawning, one current wave      *)
(*   src/creeps/creep.gd           - portal damage, leak, bounty value     *)
(*   src/creeps/special_buffs/creep_gravid.gd / creep_broody.gd /          *)
(*     creep_necromancer.gd       - creeps spawned outside the spawner    *)
(*   src/player/team.gd            - level, lives, win/lose, autospawn     *)
(*   src/player/player.gd          - wave in-progress/finished, income     *)
(*   src/actions/action_start_next_wave.gd - manual start verify           *)
(*   src/unit/unit.gd              - kill path, bounty to creep owner      *)
(*                                                                         *)
(* Textbook model: waves start in level order, spawn a fixed number of    *)
(* creeps, each creep is killed (bounty) or leaks (lives damage), a wave   *)
(* finishes when all its creeps are resolved, paying wave income once;    *)
(* finishing the last wave wins, lives reaching 0 loses, and neither      *)
(* happens after the other.                                                *)
(*                                                                         *)
(* Deviations from the textbook model, enumerated from the code:           *)
(*  W1. A wave is "in progress" only while PENDING or SPAWNING             *)
(*      (Player.wave_is_in_progress). Once spawning completes the next     *)
(*      wave may start while this wave's creeps are still alive, so       *)
(*      waves overlap and can finish out of order; Team explicitly        *)
(*      guards its next-wave timer against out-of-order finishes.         *)
(*  W2. Wave finish is detected only in Wave._on_creep_tree_exited: the    *)
(*      alive list empties AND state is already SPAWNED. The last spawn   *)
(*      is added to the alive list before all_creeps_spawned flips the     *)
(*      state, so the empty-while-SPAWNING case cannot strand a wave      *)
(*      through the spawner path. But if CreepSpawner cannot find a       *)
(*      creep scene it returns without incrementing the index, arming     *)
(*      the timer, or emitting all_creeps_spawned: spawning stalls        *)
(*      forever and the wave never finishes (not modeled; liveness).       *)
(*  W3. Creeps created outside CreepSpawner are never registered in the    *)
(*      wave's alive list: gravid children, broody hatchlings, and         *)
(*      necromancer-raised creeps (only creep_spawner.gd calls             *)
(*      add_alive_creep). A wave can therefore finish, pay income, and     *)
(*      even win the game while such creeps are still alive; they can      *)
(*      still leak portal damage and pay bounty afterwards. Modeled as    *)
(*      aliveUnreg; NoCreepsAfterFinishInv is expected to FAIL             *)
(*      (WavesFindings.cfg), a counterexample, not a spec bug.             *)
(*  W4. Portal damage is not one life per leaked creep. It is a float:     *)
(*      2.5 * size multiplier * (1 - damage_done^power) * portal          *)
(*      multiplier / team size; challenge creeps deal 0, gravid children   *)
(*      deal 1/(2*child_count) of normal, and a final-wave boss deals      *)
(*      the full 100. Modeled scaled: normal/child leak = 1, final-wave    *)
(*      leak = InitLives (instant lose from full). Lives are floored       *)
(*      at 0 by Team.modify_lives, so overkill damage is destroyed;        *)
(*      LivesEqInv accounts for the floor via totalDamage.                *)
(*  W5. Game-lose is synchronous inside modify_lives: finished is set,     *)
(*      all of the team's creeps are removed (registered and              *)
(*      unregistered), the next-wave timer stops, and each creep           *)
(*      spawner's timer stops on game_lose. Waves in SPAWNED state         *)
(*      whose alive list empties during the removal flip to FINISHED,     *)
(*      but WaveSpawner._on_wave_finished returns early because the        *)
(*      team is finished, so no income is paid for them. A wave still      *)
(*      SPAWNING at lose stays SPAWNING forever. The same finished gate    *)
(*      blocks income for any wave finishing after a win. Modeled with     *)
(*      the finishedWhileFinished ghost.                                   *)
(*  W6. Game-win does not remove creeps or stop spawners. It is decided    *)
(*      in Team._on_player_wave_finished solely by every (non-dropped)     *)
(*      player having finished the final level; earlier overlapping        *)
(*      waves (W1) and unregistered creeps (W3) may still be alive.        *)
(*      Their later leaks call modify_lives, which can still trigger      *)
(*      _do_game_lose after the win: won and lost can both hold.           *)
(*      WonNotLostInv is expected to FAIL (WavesFindings.cfg).             *)
(*  W7. Manual wave start is gated (ActionStartNextWave.verify: not       *)
(*      finished, not last wave unless neverending, no wave in progress,   *)
(*      2 s start cooldown expired), but the autospawn timer path          *)
(*      (Team._on_next_wave_timer_timeout -> start_next_wave) checks       *)
(*      only the last-wave condition. The timer is armed after a wave       *)
(*      finishes spawning (autospawn sources: player-defined time,         *)
(*      extreme difficulty, neverending bonus waves; shortest wins) or     *)
(*      15 s after the current level finishes for all players.             *)
(*      _start_wave stops the timer and starts the cooldown, which is      *)
(*      what prevents timer+click double starts. Neverending mode          *)
(*      (wave count 240, extra waves generated) is not modeled.             *)
(*  W8. Team._level starts at 1 (its comment claiming 0 is stale);         *)
(*      start_first_wave starts level 1 without incrementing,              *)
(*      start_next_wave increments first, then starts.                     *)
(*  W9. A dropped player is removed from the team list, so their waves    *)
(*      no longer block in-progress/all-finished checks and count as       *)
(*      finished (Player.wave_is_finished returns true). start_wave is     *)
(*      a no-op for them, leaving their wave PENDING, but drop() does      *)
(*      not stop their creep spawner or remove their creeps: a wave        *)
(*      mid-spawn keeps spawning, and its creeps can still leak and        *)
(*      pay bounty. No rejoin is modeled.                                  *)
(* W10. Bounty is paid to the creep's owner, not the killer's owner        *)
(*      (Unit._accept_kill gives gold to target_owner), scaled by size     *)
(*      and spawn level and floored by give_gold rounding; modeled as      *)
(*      1 per registered kill. Unregistered creeps also pay bounty;        *)
(*      that part is abstracted away (bounty counts registered kills).     *)
(*      Leaked creeps pay partial score, not gold; score is not modeled.   *)
(* W11. Wave composition (size chances, champions, flock doubling,         *)
(*      specials, spawn delays from synced_rng) is abstracted to a fixed   *)
(*      CreepsPerWave and nondeterministic kill/leak/child choices. The     *)
(*      debug chat-command creep spawn is another unregistered-creep       *)
(*      source, same class as W3, not modeled separately.                   *)
(***************************************************************************)
EXTENDS Naturals, FiniteSets, TLC

CONSTANTS
    Players,        \* team members, 1-2 per team in code
    WaveCount,      \* Globals.get_wave_count(): 80 / 120 / 240
    CreepsPerWave,  \* fixed composition abstraction (W11)
    InitLives,      \* scaled down from 100.0
    MaxChildren,    \* cap on simultaneously alive unregistered creeps
    Autospawn       \* an autospawn source is configured (W7)

Levels == 1..WaveCount
WaveStates == {"Pending", "Spawning", "Spawned", "Finished"}
StateRank == [Pending |-> 0, Spawning |-> 1, Spawned |-> 2, Finished |-> 3]

VARIABLES
    level,                  \* Team._level: last started wave (W8)
    started,                \* start_first_wave has run
    cooldown,               \* start-wave action cooldown timer running
    timerArmed,             \* Team._next_wave_timer running
    lives,                  \* Team._lives, scaled, floored at 0
    finished,               \* Team._finished_the_game
    won,                    \* ghost: _do_game_win has run
    lost,                   \* ghost: _do_game_lose has run
    dropped,                \* dropped[p]: Player._is_dropped
    waveState,              \* waveState[p][l]: Wave.state
    spawnerWave,            \* spawnerWave[p]: level CreepSpawner is spawning, 0 = idle/stopped
    spawned,                \* spawned[p][l]: creeps spawned so far
    aliveReg,               \* aliveReg[p][l]: Wave._alive_creep_list size
    aliveUnreg,             \* aliveUnreg[p]: gravid/broody/necromancer creeps (W3)
    killed,                 \* ghost counters per wave
    leaked,
    removed,                \* removed by the game-lose cascade (W5)
    income,                 \* ghost: wave income payments per wave
    finishedWhileFinished,  \* ghost: wave finished while team finished (W5)
    bounty,                 \* ghost: bounty paid to p (W10)
    totalDamage             \* ghost: sum of portal damage before flooring

vars == <<level, started, cooldown, timerArmed, lives, finished, won, lost,
          dropped, waveState, spawnerWave, spawned, aliveReg, aliveUnreg,
          killed, leaked, removed, income, finishedWhileFinished, bounty,
          totalDamage>>

ZeroGrid == [p \in Players |-> [l \in Levels |-> 0]]
FalseGrid == [p \in Players |-> [l \in Levels |-> FALSE]]

Init ==
    /\ level = 1
    /\ started = FALSE
    /\ cooldown = FALSE
    /\ timerArmed = FALSE
    /\ lives = InitLives
    /\ finished = FALSE
    /\ won = FALSE
    /\ lost = FALSE
    /\ dropped = [p \in Players |-> FALSE]
    /\ waveState = [p \in Players |-> [l \in Levels |-> "Pending"]]
    /\ spawnerWave = [p \in Players |-> 0]
    /\ spawned = ZeroGrid
    /\ aliveReg = ZeroGrid
    /\ aliveUnreg = [p \in Players |-> 0]
    /\ killed = ZeroGrid
    /\ leaked = ZeroGrid
    /\ removed = ZeroGrid
    /\ income = ZeroGrid
    /\ finishedWhileFinished = FalseGrid
    /\ bounty = [p \in Players |-> 0]
    /\ totalDamage = 0

\* Player.wave_is_in_progress for the team's current level, over the
\* players still on the team (dropped players are removed, W9).
WaveInProgress(ws) ==
    \E p \in Players:
        /\ ~dropped[p]
        /\ ws[p][level] \in {"Pending", "Spawning"}

\* Team._on_player_wave_finished's all_players_finished for level l:
\* dropped players count as finished (W9).
AllFinished(ws, l) ==
    \A p \in Players: dropped[p] \/ ws[p][l] = "Finished"

\* Team._start_wave(level): stop next-wave timer, start cooldown, start
\* the wave for every player (no-op for dropped, W9).
StartWaveAt(l) ==
    /\ waveState' = [p \in Players |-> [m \in Levels |->
            IF m = l /\ ~dropped[p] THEN "Spawning" ELSE waveState[p][m]]]
    /\ spawnerWave' = [p \in Players |->
            IF dropped[p] THEN spawnerWave[p] ELSE l]
    /\ cooldown' = TRUE
    /\ timerArmed' = FALSE

StartFirstWave ==
    /\ ~started
    /\ started' = TRUE
    /\ level' = level
    /\ StartWaveAt(1)
    /\ UNCHANGED <<lives, finished, won, lost, dropped, spawned, aliveReg,
                   aliveUnreg, killed, leaked, removed, income,
                   finishedWhileFinished, bounty, totalDamage>>

\* start_next_wave, via manual action (gated, W7) or timer (ungated).
StartNextWave(source) ==
    /\ started
    /\ level < WaveCount
    /\ (source = "Manual" =>
            /\ ~finished
            /\ ~cooldown
            /\ ~WaveInProgress(waveState))
    /\ (source = "Timer" => timerArmed)
    /\ level' = level + 1
    /\ StartWaveAt(level + 1)
    /\ UNCHANGED <<started, lives, finished, won, lost, dropped, spawned,
                   aliveReg, aliveUnreg, killed, leaked, removed, income,
                   finishedWhileFinished, bounty, totalDamage>>

ExpireCooldown ==
    /\ cooldown
    /\ cooldown' = FALSE
    /\ UNCHANGED <<level, started, timerArmed, lives, finished, won, lost,
                   dropped, waveState, spawnerWave, spawned, aliveReg,
                   aliveUnreg, killed, leaked, removed, income,
                   finishedWhileFinished, bounty, totalDamage>>

Drop(p) ==
    /\ ~dropped[p]
    /\ dropped' = [dropped EXCEPT ![p] = TRUE]
    /\ UNCHANGED <<level, started, cooldown, timerArmed, lives, finished,
                   won, lost, waveState, spawnerWave, spawned, aliveReg,
                   aliveUnreg, killed, leaked, removed, income,
                   finishedWhileFinished, bounty, totalDamage>>

\* CreepSpawner._spawn_next_creep; the last spawn flips the wave to
\* Spawned and emits wave_spawned, which may arm the autospawn timer
\* if no wave is in progress anymore (W7). Spawning continues for a
\* dropped player and after a win; only game-lose stops it (W5/W9),
\* which the lose cascade models by clearing spawnerWave.
SpawnCreep(p) ==
    /\ spawnerWave[p] \in Levels
    /\ LET l == spawnerWave[p]
           last == spawned[p][l] + 1 = CreepsPerWave
           ws == [waveState EXCEPT ![p][l] =
                    IF last THEN "Spawned" ELSE waveState[p][l]]
       IN
       /\ spawned' = [spawned EXCEPT ![p][l] = spawned[p][l] + 1]
       /\ aliveReg' = [aliveReg EXCEPT ![p][l] = aliveReg[p][l] + 1]
       /\ waveState' = ws
       /\ spawnerWave' = [spawnerWave EXCEPT ![p] = IF last THEN 0 ELSE l]
       /\ timerArmed' = (timerArmed \/ (last /\ Autospawn /\ ~WaveInProgress(ws)))
    /\ UNCHANGED <<level, started, cooldown, lives, finished, won, lost,
                   dropped, aliveUnreg, killed, leaked, removed, income,
                   finishedWhileFinished, bounty, totalDamage>>

\* One creep leaves the game: killed or leaked, registered in wave l
\* (l in Levels) or unregistered (l = 0, W3). A registered removal
\* that empties a Spawned wave finishes it (W2) unless the leak
\* triggers game-lose first, whose cascade removes everything (W5).
\* spawnChild models a gravid adult splitting on death (W3).
RemoveCreep(p, l, kind, spawnChild) ==
    /\ (l \in Levels => aliveReg[p][l] > 0)
    /\ (l = 0 => aliveUnreg[p] > 0)
    /\ spawnChild => (kind = "Kill" /\ l \in Levels
                      /\ aliveUnreg[p] < MaxChildren)
    /\ LET dmg == IF kind # "Leak" THEN 0
                  ELSE IF l = WaveCount THEN InitLives ELSE 1
           newLives == IF lives > dmg THEN lives - dmg ELSE 0
           loses == kind = "Leak" /\ newLives = 0
           aliveAfter == IF l \in Levels
                         THEN [aliveReg EXCEPT ![p][l] = aliveReg[p][l] - 1]
                         ELSE aliveReg
           waveFinishes == ~loses /\ l \in Levels
                           /\ aliveAfter[p][l] = 0
                           /\ waveState[p][l] = "Spawned"
           wsAfter == [q \in Players |-> [m \in Levels |->
                IF loses /\ waveState[q][m] = "Spawned" THEN "Finished"
                ELSE IF waveFinishes /\ q = p /\ m = l THEN "Finished"
                ELSE waveState[q][m]]]
           wins == waveFinishes /\ ~finished /\ l = WaveCount
                   /\ AllFinished(wsAfter, l)
       IN
       /\ lives' = newLives
       /\ totalDamage' = totalDamage + dmg
       /\ lost' = (lost \/ loses)
       /\ won' = (won \/ wins)
       /\ finished' = (finished \/ loses \/ wins)
       /\ aliveReg' = IF loses THEN ZeroGrid ELSE aliveAfter
       /\ aliveUnreg' = IF loses THEN [q \in Players |-> 0]
                        ELSE [aliveUnreg EXCEPT ![p] =
                                aliveUnreg[p] - (IF l = 0 THEN 1 ELSE 0)
                                + (IF spawnChild THEN 1 ELSE 0)]
       /\ waveState' = wsAfter
       /\ spawnerWave' = IF loses THEN [q \in Players |-> 0] ELSE spawnerWave
       /\ timerArmed' = IF loses THEN FALSE
                        ELSE timerArmed
                             \/ (waveFinishes /\ ~finished /\ l = level
                                 /\ l < WaveCount /\ AllFinished(wsAfter, l))
       /\ killed' = IF kind = "Kill" /\ l \in Levels
                    THEN [killed EXCEPT ![p][l] = killed[p][l] + 1]
                    ELSE killed
       /\ leaked' = IF kind = "Leak" /\ l \in Levels
                    THEN [leaked EXCEPT ![p][l] = leaked[p][l] + 1]
                    ELSE leaked
       /\ removed' = [q \in Players |-> [m \in Levels |->
                removed[q][m] + (IF loses THEN aliveAfter[q][m] ELSE 0)]]
       /\ bounty' = IF kind = "Kill" /\ l \in Levels
                    THEN [bounty EXCEPT ![p] = bounty[p] + 1]
                    ELSE bounty
       /\ income' = IF waveFinishes /\ ~finished
                    THEN [income EXCEPT ![p][l] = income[p][l] + 1]
                    ELSE income
       /\ finishedWhileFinished' = [q \in Players |-> [m \in Levels |->
                finishedWhileFinished[q][m]
                \/ (wsAfter[q][m] = "Finished"
                    /\ waveState[q][m] # "Finished"
                    /\ (finished \/ loses))]]
    /\ UNCHANGED <<level, started, cooldown, dropped, spawned>>

Next ==
    \/ StartFirstWave
    \/ StartNextWave("Manual")
    \/ StartNextWave("Timer")
    \/ ExpireCooldown
    \/ \E p \in Players: Drop(p)
    \/ \E p \in Players: SpawnCreep(p)
    \/ \E p \in Players, l \in 0..WaveCount,
          kind \in {"Kill", "Leak"}, sc \in BOOLEAN:
            RemoveCreep(p, l, kind, sc)

Spec == Init /\ [][Next]_vars

PlayerSymmetry == Permutations(Players)

TypeOK ==
    /\ level \in Levels
    /\ lives \in 0..InitLives
    /\ spawnerWave \in [Players -> 0..WaveCount]
    /\ aliveUnreg \in [Players -> 0..MaxChildren]
    /\ \A p \in Players, l \in Levels:
        /\ waveState[p][l] \in WaveStates
        /\ spawned[p][l] \in 0..CreepsPerWave
        /\ aliveReg[p][l] \in 0..CreepsPerWave
        /\ income[p][l] \in 0..1

\* Every spawned registered creep is accounted for exactly once.
ConservationInv ==
    \A p \in Players, l \in Levels:
        spawned[p][l] = aliveReg[p][l] + killed[p][l]
                        + leaked[p][l] + removed[p][l]

\* Spawned/Finished waves spawned their full composition; a Spawning
\* wave has not (the last spawn flips state atomically, W2).
SpawnedFullInv ==
    \A p \in Players, l \in Levels:
        /\ waveState[p][l] \in {"Spawned", "Finished"}
            => spawned[p][l] = CreepsPerWave
        /\ waveState[p][l] = "Spawning" => spawned[p][l] < CreepsPerWave
        /\ waveState[p][l] = "Pending" => spawned[p][l] = 0

\* Waves start in order: nothing beyond the team level has started.
LevelInv ==
    \A p \in Players, l \in Levels:
        l > level => waveState[p][l] = "Pending"

\* Lives are exactly InitLives minus portal damage, floored at 0 (W4).
\* No lives grants are modeled in this slice (Economy covers wisdom).
LivesEqInv ==
    lives = IF totalDamage >= InitLives THEN 0
            ELSE InitLives - totalDamage

\* Wave income is paid at most once, exactly once for a wave that
\* finished before the team finished, and never for a wave that
\* finished while the team was already finished (W5).
IncomeInv ==
    \A p \in Players, l \in Levels:
        /\ income[p][l] <= 1
        /\ finishedWhileFinished[p][l] => income[p][l] = 0
        /\ (waveState[p][l] = "Finished" /\ ~finishedWhileFinished[p][l])
            => income[p][l] = 1

RECURSIVE SumKilled(_, _)
SumKilled(p, n) == IF n = 0 THEN 0 ELSE killed[p][n] + SumKilled(p, n - 1)

\* Bounty equals registered kills, paid to the creep owner (W10).
BountyInv ==
    \A p \in Players: bounty[p] = SumKilled(p, WaveCount)

\* Win means every player still on the team finished the final wave;
\* lose means lives hit 0; finished is exactly won or lost.
EndInv ==
    /\ won => AllFinished(waveState, WaveCount)
    /\ lost => lives = 0
    /\ finished = (won \/ lost)

\* Textbook expectations the code does NOT meet (W3, W6). Checked
\* only by WavesFindings.cfg, where counterexamples are the finding.
NoCreepsAfterFinishInv ==
    \A p \in Players, l \in Levels:
        waveState[p][l] = "Finished" => aliveUnreg[p] = 0

WonNotLostInv == ~(won /\ lost)

LevelMonotonicProp == [][level' >= level]_vars

WaveStateMonotonicProp ==
    [][\A p \in Players, l \in Levels:
        StateRank[waveState'[p][l]] >= StateRank[waveState[p][l]]]_vars

LivesNonincreasingProp == [][lives' <= lives]_vars

IncomeMonotonicProp ==
    [][\A p \in Players, l \in Levels:
        income'[p][l] >= income[p][l]]_vars
=============================================================================
