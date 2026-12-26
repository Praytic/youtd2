------------------------- MODULE WavesTrace -------------------------
(***************************************************************************)
(* Trace validation for the YouTD2 wave and creep lifecycle: scope item  *)
(* seven, third slice. This module ties the Waves design spec to the     *)
(* game through the trace lines the SimBus trace recorder writes to      *)
(* sim_trace.log.                                                          *)
(*                                                                         *)
(* The simulation is deterministic and every process simulates every     *)
(* player of the team, so one process's log holds the wave lines of      *)
(* all players interleaved in the order they happened: waves started,    *)
(* creeps spawned and failing to spawn, creeps killed and leaked, and    *)
(* child creeps created outside the spawner. Preprocessing merges some   *)
(* of those lines into one record per design spec step (see the          *)
(* deviations below), and this module validates the merged records.      *)
(*                                                                         *)
(* Each trace step either consumes one record by running the Waves       *)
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
(* src/player/team.gd, src/player/player.gd, src/creeps/wave.gd,         *)
(* creep_spawner.gd, creep.gd, src/unit/unit.gd):                        *)
(*                                                                         *)
(* A wave start is one team action in the design spec but one log line   *)
(* per player in the game: the team loops over its players and each      *)
(* player's start call emits its own line before checking whether that   *)
(* player has dropped. The first line for a level therefore runs the     *)
(* design spec start action, and each later line for the same level is   *)
(* an asserting stutter step that checks the player's wave is already    *)
(* starting or spawned and that the line's dropped flag matches the      *)
(* spec. A dropped player is removed from the team list, so in          *)
(* practice their later start lines never arrive at all.                 *)
(*                                                                         *)
(* One creep removal is several log lines. The kill line is emitted      *)
(* before the creep leaves the tree, the leak line is emitted after      *)
(* the lives change it caused, and the removal line that the wave        *)
(* itself emits on tree exit carries the alive count and the wave        *)
(* state after the removal but no player identifier at all. The wave     *)
(* income line, the lives changed line and the game won and lost lines   *)
(* that a removal can cause are further lines again, all inside the      *)
(* same synchronous cascade. Preprocessing therefore merges one          *)
(* removal cluster into a single record: the kill or leak line gives     *)
(* the player, the spawn level and the kind, and the merged fields       *)
(* carry the alive count after, the wave state after and the team        *)
(* lives after, which this module asserts on the successor state. The    *)
(* income, lives changed, won and lost lines themselves are filtered     *)
(* out, because the design spec's removal action already performs        *)
(* the income payment, the lives change and the win or lose decision     *)
(* in the same step; the game lose cascade's own removal lines, one      *)
(* per creep the cascade removes, are likewise filtered out, and a       *)
(* losing record carries the post-cascade alive count and wave state.   *)
(* A kill or leak line with no removal line following it is an           *)
(* unregistered creep, one that never joined a wave alive list, and      *)
(* preprocessing marks it as not registered; its record runs the         *)
(* removal action at level zero.                                         *)
(*                                                                         *)
(* A child creep created outside the spawner is its own log line,        *)
(* emitted by the gravid, broody or necromancer buff while the creep     *)
(* whose death created it is being processed. Preprocessing merges       *)
(* that line into the removal record of the creep whose death created    *)
(* it, as the record's child flag, because the design spec creates       *)
(* the child inside that same removal step. Two real cases therefore     *)
(* do not validate in this slice: a necromancer raising a creep after    *)
(* a leak rather than a kill, and a child created by the death of an     *)
(* unregistered creep, because the design spec only creates a child      *)
(* on the kill of a registered creep.                                    *)
(*                                                                         *)
(* Portal damage in the game is a float built from the creep's size,     *)
(* how much damage it took and the team size, and bounty varies with     *)
(* size and spawn level, while the design spec scales a normal leak      *)
(* to one life, a final wave leak to all of the starting lives, and      *)
(* counts one bounty per registered kill. Preprocessing scales the       *)
(* lives after field the same way, and the bounty field of the raw       *)
(* lines is not carried into the records at all, so bounty amounts       *)
(* are not validated here, only the spec's own bounty counting. A        *)
(* challenge creep leaks for zero damage in the game, which the          *)
(* scaled spec cannot express as a registered leak, so a trace with      *)
(* such a leak does not validate in this slice.                          *)
(*                                                                         *)
(* Real waves have varying creep counts, while the design spec fixes     *)
(* one count for every wave. Preprocessing checks the spawned line's     *)
(* creep count against that fixed count and this module asserts it,      *)
(* so a wave whose real count differs does not validate in this slice.   *)
(*                                                                         *)
(* The start cooldown expiring and a player dropping have no log         *)
(* lines. Silent steps cover exactly those two design spec actions,      *)
(* each only when the next record is a wave started line (for a drop,    *)
(* the started line of the player being dropped, carrying the dropped    *)
(* flag), so a silent step can never be taken where no line could        *)
(* observe its effect, and can never overtake a record.                  *)
(*                                                                         *)
(* A creep that fails to spawn because its scene is missing stalls       *)
(* spawning in the game; the design spec models that only as a           *)
(* liveness note, not as a step. The failed line is therefore an         *)
(* asserting stutter step here: it checks the spawner is on the          *)
(* line's level and has spawned exactly the creeps before the failed      *)
(* index, and changes nothing.                                           *)
(***************************************************************************)
EXTENDS Waves, Sequences

CONSTANTS
    Trace,        \* sequence of preprocessed log records (see cfg)
    PlayerOne,    \* the two players of the sample traces below
    PlayerTwo

ASSUME PlayerOne \in Players
ASSUME PlayerTwo \in Players
ASSUME PlayerOne # PlayerTwo

VARIABLES
    ln           \* number of log records consumed so far

wavesVars == <<level, started, cooldown, timerArmed, lives, finished,
               won, lost, dropped, waveState, spawnerWave, spawned,
               aliveReg, aliveUnreg, killed, leaked, removed, income,
               finishedWhileFinished, bounty, totalDamage>>

traceVars == <<level, started, cooldown, timerArmed, lives, finished,
               won, lost, dropped, waveState, spawnerWave, spawned,
               aliveReg, aliveUnreg, killed, leaked, removed, income,
               finishedWhileFinished, bounty, totalDamage, ln>>

\* The record the next trace step must consume.
Line == Trace[ln + 1]

\* The next record is a log event of the given kind: every trace step
\* that consumes a record starts with this guard.
AtEvent(ev) == ln < Len(Trace) /\ Line.event = ev

\* The next record is a creep removal, a kill or a leak.
AtRemovalEvent ==
    /\ ln < Len(Trace)
    /\ (Line.event = "creep_killed" \/ Line.event = "creep_leaked")

\* The shared tail of the two wave started steps that run a design
\* spec start action: the level after is the record's level, that
\* player's wave is spawning, and the record is consumed.
StartedLine ==
    /\ level' = Line.level
    /\ waveState'[Line.player][Line.level] = "Spawning"
    /\ ln' = ln + 1

\* A spawn record matches the spec when it is for the level the
\* player's spawner is on, its index is the number of creeps already
\* spawned for that wave, and its count is the fixed creep count.
SpawnLineMatches ==
    /\ Line.level = spawnerWave[Line.player]
    /\ Line.creepIndex = spawned[Line.player][Line.level]
    /\ Line.creepCount = CreepsPerWave

TraceInit ==
    /\ Init
    /\ ln = 0

\* The first wave started line for the first level runs the design
\* spec's first wave action, which starts the wave for every player.
IsFirstWaveStarted ==
    /\ AtEvent("wave_started")
    /\ Line.source = "first"
    /\ ~Line.dropped
    /\ StartFirstWave
    /\ StartedLine

\* The first wave started line for a later level runs the design
\* spec's next wave action with the line's source, manual or timer.
IsNextWaveStarted ==
    /\ AtEvent("wave_started")
    /\ Line.source \in {"manual", "timer"}
    /\ ~Line.dropped
    /\ StartNextWave(IF Line.source = "manual" THEN "Manual" ELSE "Timer")
    /\ StartedLine

\* A later wave started line for the level the spec has already
\* started: the same team start as the first line, seen by another
\* player, so this step changes no spec state and only asserts the
\* player's wave is starting or spawned and the dropped flag matches.
IsWaveStartedEcho ==
    /\ AtEvent("wave_started")
    /\ Line.level = level
    /\ waveState[Line.player][Line.level] \in {"Spawning", "Spawned"}
    /\ Line.dropped = dropped[Line.player]
    /\ UNCHANGED wavesVars
    /\ ln' = ln + 1

\* A creep spawned for one player's wave. The line's index is the
\* number of creeps already spawned for that wave, its count is the
\* fixed creep count of the design spec, and its level is the level
\* the player's spawner is on; the design spec's spawn action runs.
IsCreepSpawned ==
    /\ AtEvent("creep_spawned")
    /\ SpawnLineMatches
    /\ SpawnCreep(Line.player)
    /\ ln' = ln + 1

\* A creep failed to spawn because its scene is missing: an asserting
\* stutter step, per the header.
IsCreepSpawnFailed ==
    /\ AtEvent("creep_spawn_failed")
    /\ SpawnLineMatches
    /\ UNCHANGED wavesVars
    /\ ln' = ln + 1

\* One creep removal, kill or leak, registered in a wave or not.
\* The design spec's removal action runs, and the merged fields are
\* asserted on the successor state: the alive count and wave state
\* after (registered removals only) and the team lives after.
IsCreepRemoved ==
    /\ AtRemovalEvent
    /\ LET kind == IF Line.event = "creep_killed" THEN "Kill" ELSE "Leak"
       IN
       \/ /\ Line.registered
          /\ RemoveCreep(Line.player, Line.level, kind, Line.spawnChild)
          /\ aliveReg'[Line.player][Line.level] = Line.aliveAfter
          /\ waveState'[Line.player][Line.level] = Line.waveStateAfter
          /\ lives' = Line.livesAfter
       \/ /\ ~Line.registered
          /\ Line.spawnChild = FALSE
          /\ RemoveCreep(Line.player, 0, kind, FALSE)
          /\ lives' = Line.livesAfter
    /\ ln' = ln + 1

\* Silent steps: the two design spec actions no log line records,
\* each bounded to just before the wave started line that could
\* observe its effect, per the header. Neither consumes a record.
SilentExpireCooldown ==
    /\ AtEvent("wave_started")
    /\ ExpireCooldown
    /\ UNCHANGED ln

SilentDrop ==
    /\ AtEvent("wave_started")
    /\ Line.dropped
    /\ Drop(Line.player)
    /\ UNCHANGED ln

\* Once every record is consumed the behavior stutters here. A
\* behavior that can take no step before this point is a deadlock,
\* which is how TLC reports that the trace does not validate.
TraceDone ==
    /\ ln = Len(Trace)
    /\ UNCHANGED traceVars

TraceNext ==
    \/ IsFirstWaveStarted
    \/ IsNextWaveStarted
    \/ IsWaveStartedEcho
    \/ IsCreepSpawned
    \/ IsCreepSpawnFailed
    \/ IsCreepRemoved
    \/ SilentExpireCooldown
    \/ SilentDrop
    \/ TraceDone

TraceSpec == TraceInit /\ [][TraceNext]_traceVars

TraceTypeOK ==
    /\ TypeOK
    /\ ln \in 0..Len(Trace)

(***************************************************************************)
(* Sample traces. SampleTrace is a preprocessed team log in the          *)
(* recorder's line format, merged as the header describes, one record    *)
(* per step, every record carrying every field (fields a record does     *)
(* not use hold a dummy value). The run it records: the first wave       *)
(* starts for both players and spawns fully; the first player's creeps   *)
(* are killed, the first kill creating an unregistered child creep,      *)
(* and that player's wave finishes; the second player leaks one creep    *)
(* for one life and kills the other, finishing too; the child creep      *)
(* is then killed; the autospawn timer starts the second and final       *)
(* wave, both players spawn it fully and kill every creep, and the       *)
(* last kill finishes the final wave for everyone and wins the game.     *)
(* BadTrace is the same log with the alive count after the last kill     *)
(* changed from zero to one, which no behavior of the design spec can    *)
(* produce, so its config must fail.                                     *)
(***************************************************************************)
SampleTrace ==
    << [event |-> "wave_started", player |-> PlayerOne, level |-> 1, source |-> "first", dropped |-> FALSE, creepIndex |-> 0, creepCount |-> 0, registered |-> TRUE, spawnChild |-> FALSE, aliveAfter |-> 0, waveStateAfter |-> "Pending", livesAfter |-> 0],
       [event |-> "wave_started", player |-> PlayerTwo, level |-> 1, source |-> "first", dropped |-> FALSE, creepIndex |-> 0, creepCount |-> 0, registered |-> TRUE, spawnChild |-> FALSE, aliveAfter |-> 0, waveStateAfter |-> "Pending", livesAfter |-> 0],
       [event |-> "creep_spawned", player |-> PlayerOne, level |-> 1, source |-> "", dropped |-> FALSE, creepIndex |-> 0, creepCount |-> 2, registered |-> TRUE, spawnChild |-> FALSE, aliveAfter |-> 0, waveStateAfter |-> "Pending", livesAfter |-> 0],
       [event |-> "creep_spawned", player |-> PlayerOne, level |-> 1, source |-> "", dropped |-> FALSE, creepIndex |-> 1, creepCount |-> 2, registered |-> TRUE, spawnChild |-> FALSE, aliveAfter |-> 0, waveStateAfter |-> "Pending", livesAfter |-> 0],
       [event |-> "creep_spawned", player |-> PlayerTwo, level |-> 1, source |-> "", dropped |-> FALSE, creepIndex |-> 0, creepCount |-> 2, registered |-> TRUE, spawnChild |-> FALSE, aliveAfter |-> 0, waveStateAfter |-> "Pending", livesAfter |-> 0],
       [event |-> "creep_spawned", player |-> PlayerTwo, level |-> 1, source |-> "", dropped |-> FALSE, creepIndex |-> 1, creepCount |-> 2, registered |-> TRUE, spawnChild |-> FALSE, aliveAfter |-> 0, waveStateAfter |-> "Pending", livesAfter |-> 0],
       [event |-> "creep_killed", player |-> PlayerOne, level |-> 1, source |-> "", dropped |-> FALSE, creepIndex |-> 0, creepCount |-> 0, registered |-> TRUE, spawnChild |-> TRUE, aliveAfter |-> 1, waveStateAfter |-> "Spawned", livesAfter |-> 2],
       [event |-> "creep_killed", player |-> PlayerOne, level |-> 1, source |-> "", dropped |-> FALSE, creepIndex |-> 0, creepCount |-> 0, registered |-> TRUE, spawnChild |-> FALSE, aliveAfter |-> 0, waveStateAfter |-> "Finished", livesAfter |-> 2],
       [event |-> "creep_leaked", player |-> PlayerTwo, level |-> 1, source |-> "", dropped |-> FALSE, creepIndex |-> 0, creepCount |-> 0, registered |-> TRUE, spawnChild |-> FALSE, aliveAfter |-> 1, waveStateAfter |-> "Spawned", livesAfter |-> 1],
       [event |-> "creep_killed", player |-> PlayerTwo, level |-> 1, source |-> "", dropped |-> FALSE, creepIndex |-> 0, creepCount |-> 0, registered |-> TRUE, spawnChild |-> FALSE, aliveAfter |-> 0, waveStateAfter |-> "Finished", livesAfter |-> 1],
       [event |-> "creep_killed", player |-> PlayerOne, level |-> 1, source |-> "", dropped |-> FALSE, creepIndex |-> 0, creepCount |-> 0, registered |-> FALSE, spawnChild |-> FALSE, aliveAfter |-> 0, waveStateAfter |-> "Spawned", livesAfter |-> 1],
       [event |-> "wave_started", player |-> PlayerOne, level |-> 2, source |-> "timer", dropped |-> FALSE, creepIndex |-> 0, creepCount |-> 0, registered |-> TRUE, spawnChild |-> FALSE, aliveAfter |-> 0, waveStateAfter |-> "Pending", livesAfter |-> 0],
       [event |-> "wave_started", player |-> PlayerTwo, level |-> 2, source |-> "timer", dropped |-> FALSE, creepIndex |-> 0, creepCount |-> 0, registered |-> TRUE, spawnChild |-> FALSE, aliveAfter |-> 0, waveStateAfter |-> "Pending", livesAfter |-> 0],
       [event |-> "creep_spawned", player |-> PlayerOne, level |-> 2, source |-> "", dropped |-> FALSE, creepIndex |-> 0, creepCount |-> 2, registered |-> TRUE, spawnChild |-> FALSE, aliveAfter |-> 0, waveStateAfter |-> "Pending", livesAfter |-> 0],
       [event |-> "creep_spawned", player |-> PlayerOne, level |-> 2, source |-> "", dropped |-> FALSE, creepIndex |-> 1, creepCount |-> 2, registered |-> TRUE, spawnChild |-> FALSE, aliveAfter |-> 0, waveStateAfter |-> "Pending", livesAfter |-> 0],
       [event |-> "creep_spawned", player |-> PlayerTwo, level |-> 2, source |-> "", dropped |-> FALSE, creepIndex |-> 0, creepCount |-> 2, registered |-> TRUE, spawnChild |-> FALSE, aliveAfter |-> 0, waveStateAfter |-> "Pending", livesAfter |-> 0],
       [event |-> "creep_spawned", player |-> PlayerTwo, level |-> 2, source |-> "", dropped |-> FALSE, creepIndex |-> 1, creepCount |-> 2, registered |-> TRUE, spawnChild |-> FALSE, aliveAfter |-> 0, waveStateAfter |-> "Pending", livesAfter |-> 0],
       [event |-> "creep_killed", player |-> PlayerOne, level |-> 2, source |-> "", dropped |-> FALSE, creepIndex |-> 0, creepCount |-> 0, registered |-> TRUE, spawnChild |-> FALSE, aliveAfter |-> 1, waveStateAfter |-> "Spawned", livesAfter |-> 1],
       [event |-> "creep_killed", player |-> PlayerOne, level |-> 2, source |-> "", dropped |-> FALSE, creepIndex |-> 0, creepCount |-> 0, registered |-> TRUE, spawnChild |-> FALSE, aliveAfter |-> 0, waveStateAfter |-> "Finished", livesAfter |-> 1],
       [event |-> "creep_killed", player |-> PlayerTwo, level |-> 2, source |-> "", dropped |-> FALSE, creepIndex |-> 0, creepCount |-> 0, registered |-> TRUE, spawnChild |-> FALSE, aliveAfter |-> 1, waveStateAfter |-> "Spawned", livesAfter |-> 1],
       [event |-> "creep_killed", player |-> PlayerTwo, level |-> 2, source |-> "", dropped |-> FALSE, creepIndex |-> 0, creepCount |-> 0, registered |-> TRUE, spawnChild |-> FALSE, aliveAfter |-> 0, waveStateAfter |-> "Finished", livesAfter |-> 1] >>

BadTrace ==
    [SampleTrace EXCEPT ![21] =
        [SampleTrace[21] EXCEPT !.aliveAfter = 1]]

\* END-01: leave the second player's last wave-one creep alive until
\* victory, then leak it when the team has one remaining life.
LateLeakTrace ==
    SubSeq(SampleTrace, 1, 9) \o SubSeq(SampleTrace, 11, Len(SampleTrace))
    \o <<[SampleTrace[9] EXCEPT !.aliveAfter = 0,
                                !.waveStateAfter = "Finished",
                                !.livesAfter = 0]>>

LateLeakKeepsWinInv ==
    /\ ln = Len(Trace) - 1 => won /\ ~lost /\ lives > 0
    /\ ln = Len(Trace) => won /\ ~lost /\ lives = 0

=============================================================================
