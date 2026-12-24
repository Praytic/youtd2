------------------------- MODULE TowersTrace -------------------------
(***************************************************************************)
(* Trace validation for the YouTD2 tower and buff lifecycle: scope item  *)
(* seven, fourth slice. This module ties the Towers design spec to the   *)
(* game through the trace lines the SimBus trace recorder writes to      *)
(* sim_trace.log.                                                          *)
(*                                                                         *)
(* One process simulates the whole game, so one log holds the tower      *)
(* and buff lines of the single build slot and the one creep the design  *)
(* spec models, in the order they happened: tower lifecycle actions,     *)
(* buff applications and removals, purge selections, aura decisions,     *)
(* and unit buff list and map sizes after every add and removal.         *)
(* Preprocessing merges some of those lines into one record per design   *)
(* spec step (see the deviations below), and this module validates the   *)
(* merged records.                                                         *)
(*                                                                         *)
(* Each trace step either consumes one record by running the Towers      *)
(* action that record stands for, with assertions on the successor       *)
(* state the record implies, or it is a silent step for the phase        *)
(* advances no log line records (see the deviations below). Validation   *)
(* succeeds when TLC, searching depth-first, finds a behavior that       *)
(* consumes every record and then stutters in the done step. A           *)
(* behavior that stops before the last record deadlocks, and TLC         *)
(* reports that deadlock as the validation failure; there is no          *)
(* counterexample trace to read in that case, the diagnosis is the       *)
(* last record consumed and the state it stopped in.                     *)
(*                                                                         *)
(* Deviations between the log and the design spec, enumerated in plain   *)
(* words from the code (src/singletons/trace_recorder.gd, sim_bus.gd,    *)
(* src/towers/tower.gd, src/buffs/buff_type.gd, buff.gd, aura.gd,        *)
(* src/unit/unit.gd, src/game_scene/game_client.gd):                     *)
(*                                                                         *)
(* A removal in the game is several lines or none. A purge emits a       *)
(* selection line and then a removal line, an expiry emits only a        *)
(* removal line, and the removals a tower lifecycle action causes by     *)
(* caster tree exit emit removal lines inside the action, after the      *)
(* lifecycle line itself. Preprocessing therefore merges the removal     *)
(* lines of one cascade into the record of the step that caused them:    *)
(* a purge record carries the type the selection line picked, and a      *)
(* sell record is asserted against the state after the slot tower's      *)
(* own buffs are gone. The manual timer processing of one tick has       *)
(* no line of its own either; preprocessing makes one timer record       *)
(* for a tick from the periodic and expiry lines of that tick, and       *)
(* the design spec's timer step runs for that record as a whole, so      *)
(* a timed buff that was created in the projectiles phase of one tick    *)
(* is decremented by the timer record of the next tick, never by a       *)
(* timer record of the tick that created it.                             *)
(*                                                                         *)
(* Phase advances and the tick advance have no log lines. Silent steps   *)
(* cover exactly those two design spec actions, and each record          *)
(* carries the tick and the phase its step runs in, so a silent step     *)
(* may only move the phase forward toward the next record: within        *)
(* the record's own tick toward its phase, or, when the record is in     *)
(* the next tick, through the remaining phases of the current tick       *)
(* and then the tick advance itself. A silent step can therefore        *)
(* never overtake a record, and leaving the timers phase still          *)
(* requires the timer step, because the design spec's phase advance     *)
(* already demands it. Attacks, level gains, target movement and         *)
(* deaths have no records in this slice, because the recorder carries    *)
(* no line for an attack or a level gain and the sample trace holds      *)
(* one creep that never moves or dies; a trace whose creep moves out     *)
(* of aura range or dies between buff lines does not validate here.      *)
(*                                                                         *)
(* The buff application line carries the new buff's level and time       *)
(* but not its tier, family or caster tower, and it names the buff       *)
(* type by its unique name. Preprocessing fills the tier, family and      *)
(* caster fields of an application record from the tower lifecycle       *)
(* lines and the aura lines around it, and maps real buff type names     *)
(* onto the design spec's aura effect type and its two normal types.     *)
(* A real application whose tier, family or caster has no counterpart    *)
(* at the design spec's scale does not validate in this slice. The       *)
(* aura timer emits one decision line per target and one completion      *)
(* line per tick; preprocessing merges the decision line for the one     *)
(* modeled creep with its completion line into one aura record          *)
(* carrying the aura level, tier and family, and this module asserts     *)
(* the target was tracked exactly when the decision was a creation       *)
(* or a tier takeover. Aura decisions for any other unit are filtered    *)
(* out, because the design spec models one creep only.                   *)
(*                                                                         *)
(* The unit buff added and removed lines carry the buff list size and    *)
(* the buff map size after the change, for every buff on the unit.       *)
(* Preprocessing carries those two sizes into the record of the step     *)
(* that caused the change, and this module asserts both against the      *)
(* design spec's accounting: the list size is the number of active       *)
(* stacking types plus the number of stacking-disabled instances, and    *)
(* the map size is the number of active stacking types plus one when     *)
(* the map still points at a stacking-disabled instance and zero when    *)
(* it points at none. Removing one of two stacking-disabled instances    *)
(* erases the shared map entry in the game, so a record can honestly     *)
(* carry a map size that no longer covers the instance still active;     *)
(* that is the recorded behavior, not a validation failure, and only     *)
(* the textbook expectation in the findings config objects to it.        *)
(***************************************************************************)
EXTENDS Towers, Sequences

CONSTANTS
    Trace         \* sequence of preprocessed log records (see cfg)

VARIABLES
    ln           \* number of log records consumed so far

towersVars == <<tick, phase, towerTier, towerFamily, towerGen, towerLevel,
          cooldownReady, triggers, targetAlive, inRange, buff, order,
          dupIds, dupMap, tracked, auraOutTicked, modifier, created, cleaned,
          expired, purged, periodicCount, attacks, deaths, timersDone,
          fired, attackedThisTick, purgeWasOldest, zeroApplyChanged,
          lastReplaceLevel, lastReplaceGen>>

traceVars == <<tick, phase, towerTier, towerFamily, towerGen, towerLevel,
          cooldownReady, triggers, targetAlive, inRange, buff, order,
          dupIds, dupMap, tracked, auraOutTicked, modifier, created, cleaned,
          expired, purged, periodicCount, attacks, deaths, timersDone,
          fired, attackedThisTick, purgeWasOldest, zeroApplyChanged,
          lastReplaceLevel, lastReplaceGen, ln>>

\* The record the next trace step must consume.
Line == Trace[ln + 1]

\* The next record is a log event of the given kind: every trace step
\* that consumes a record starts with this guard.
AtEvent(ev) == ln < Len(Trace) /\ Line.event = ev

\* The buff list and map sizes the unit lines report, in design spec
\* terms, for a successor state given by its buff function and its
\* stacking-disabled instance set and map pointer.
ListSize(bf, dup) == ActiveCount(bf, dup)
MapSize(bf, dup, dm) ==
    Cardinality({t \in Types : bf[t].active}) + (IF dm /= 0 THEN 1 ELSE 0)

\* The list and map sizes the unit lines report for the successor
\* state, asserted together by every step whose cascade reports them.
SizesMatch ==
    /\ ListSize(buff', dupIds') = Line.listSize
    /\ MapSize(buff', dupIds', dupMap') = Line.mapSize

\* Every record step also asserts the record's tick and phase match
\* the state its design spec action runs in.
AtRecord ==
    /\ ln < Len(Trace)
    /\ Line.tick = tick
    /\ Line.phase = phase

\* A record step for the given event: the event guard together with
\* the tick and phase match every record step asserts.
AtRecordEvent(ev) == AtEvent(ev) /\ AtRecord

TraceInit ==
    /\ Init
    /\ ln = 0

\* A tower built into the empty slot: the lifecycle line for a build.
IsTowerBuilt ==
    /\ AtRecordEvent("tower_built")
    /\ Build(Line.family)
    /\ towerTier' = Line.towerTierAfter
    /\ ln' = ln + 1

\* A tower sold: the lifecycle line for a sell, asserted against the
\* state after the slot tower's own buffs died with their caster.
IsTowerSold ==
    /\ AtRecordEvent("tower_sold")
    /\ Sell
    /\ towerTier' = Line.towerTierAfter
    /\ ln' = ln + 1

\* A stacking-disabled instance added to the creep: the unit buff
\* added line, with the list and map sizes after the add.
IsDupAdded ==
    /\ AtRecordEvent("dup_added")
    /\ DupAdd(Line.id)
    /\ SizesMatch
    /\ ln' = ln + 1

\* A stacking-disabled instance removed: the unit buff removed line,
\* with the list and map sizes after the removal. The map size can
\* honestly drop to zero while another instance stays active.
IsDupRemoved ==
    /\ AtRecordEvent("dup_removed")
    /\ DupRemove(Line.id)
    /\ SizesMatch
    /\ ln' = ln + 1

\* One aura timer decision for the modeled creep, merged with its
\* completion line: the design spec's aura step runs with the
\* record's level, tier and family, and the successor asserts the
\* effect is active from the aura the record names and is tracked
\* exactly when the record says the target was appended.
IsAuraResolved ==
    /\ AtRecordEvent("aura_resolved")
    /\ AuraTick(Line.caster, Line.level, Line.tier, Line.family)
    /\ buff'["aura"].active
    /\ buff'["aura"].caster = Line.caster
    /\ buff'["aura"].level = Line.level
    /\ (Line.caster \in tracked') = Line.trackedAfter
    /\ ln' = ln + 1

\* The manual timer processing of one tick, as one merged record:
\* periodic events first, then expiry and decrement, which is the
\* design spec's timer step. No timed buff is active in the sample
\* trace's timer phase, so no periodic step precedes it there.
IsTimerTick ==
    /\ AtRecordEvent("timer_tick")
    /\ TimerTick
    /\ timersDone'
    /\ ln' = ln + 1

\* A buff application that created a normal buff: the application
\* line's result is creation, the design spec's application step
\* runs with the record's parameters, and the successor asserts
\* the buff is active with the record's level and duration and the
\* list and map sizes the unit lines of the same cascade report.
IsBuffApplied ==
    /\ AtRecordEvent("buff_applied")
    /\ Line.result = "created"
    /\ ApplyBuff(Line.buffType, Line.level, Line.tier, Line.family,
                 Line.caster, Line.duration)
    /\ buff'[Line.buffType].active
    /\ buff'[Line.buffType].level = Line.level
    /\ buff'[Line.buffType].remaining = Line.duration
    /\ SizesMatch
    /\ ln' = ln + 1

\* A purge: the selection line and its removal line merged. The
\* record's type must be the oldest purgable buff before the step,
\* which is the buff the design spec's purge step removes, and the
\* successor asserts that type is gone.
IsBuffPurged ==
    /\ AtRecordEvent("buff_purged")
    /\ LET purgableSeq == SelectSeq(order, LAMBDA x : buff[x].purgable)
       IN
       /\ purgableSeq /= <<>>
       /\ Head(purgableSeq) = Line.buffType
       /\ Purge
    /\ ~buff'[Line.buffType].active
    /\ ln' = ln + 1

\* Silent steps: the phase advance and the tick advance, each
\* bounded to just before the record that could observe its
\* effect, per the header. Neither consumes a record.
SilentAdvancePhase ==
    /\ ln < Len(Trace)
    /\ \/ /\ Line.tick = tick
          /\ PhaseRank[phase] < PhaseRank[Line.phase]
       \/ /\ Line.tick = tick + 1
          /\ phase /= "Towers"
    /\ AdvancePhase
    /\ UNCHANGED ln

SilentNextTick ==
    /\ ln < Len(Trace)
    /\ Line.tick = tick + 1
    /\ NextTick
    /\ UNCHANGED ln

\* Once every record is consumed the behavior stutters here. A
\* behavior that can take no step before this point is a deadlock,
\* which is how TLC reports that the trace does not validate.
TraceDone ==
    /\ ln = Len(Trace)
    /\ UNCHANGED traceVars

TraceNext ==
    \/ IsTowerBuilt
    \/ IsTowerSold
    \/ IsDupAdded
    \/ IsDupRemoved
    \/ IsAuraResolved
    \/ IsTimerTick
    \/ IsBuffApplied
    \/ IsBuffPurged
    \/ SilentAdvancePhase
    \/ SilentNextTick
    \/ TraceDone

TraceSpec == TraceInit /\ [][TraceNext]_traceVars

TraceTypeOK ==
    /\ TypeOK
    /\ ln \in 0..Len(Trace)

(***************************************************************************)
(* Sample traces. SampleTrace is a preprocessed log in the recorder's    *)
(* line format, merged as the header describes, one record per step,     *)
(* every record carrying every field (fields a record does not use       *)
(* hold a dummy value). The run it records: a tower is built in the      *)
(* slot; two stacking-disabled instances are added to the creep and      *)
(* the first is removed, which erases the shared map entry while the     *)
(* second instance stays active; the slot aura creates its effect on     *)
(* the creep and tracks it; the tick's timers run; two normal buffs       *)
(* are created in the projectiles phase, one cast by the slot tower      *)
(* and one by an external tower; a purge removes the first of them,       *)
(* the oldest purgable buff; and in the next tick the tower is sold,     *)
(* which removes the aura effect its caster owned and leaves the         *)
(* external buff and the surviving duplicate instance on the creep.      *)
(* BadTrace is the same log with the tower tier after the sell           *)
(* changed from zero to one, which no behavior of the design spec can    *)
(* produce, so its config must fail.                                     *)
(***************************************************************************)
SampleTrace ==
    << [event |-> "tower_built", tick |-> 0, phase |-> "Action", family |-> 1, id |-> 0, buffType |-> "buff1", level |-> 0, tier |-> 0, caster |-> "slot", duration |-> 0, result |-> "", listSize |-> 0, mapSize |-> 0, towerTierAfter |-> 1, trackedAfter |-> FALSE],
       [event |-> "dup_added", tick |-> 0, phase |-> "Action", family |-> 0, id |-> 1, buffType |-> "buff1", level |-> 0, tier |-> 0, caster |-> "slot", duration |-> 0, result |-> "", listSize |-> 1, mapSize |-> 1, towerTierAfter |-> 0, trackedAfter |-> FALSE],
       [event |-> "dup_added", tick |-> 0, phase |-> "Action", family |-> 0, id |-> 2, buffType |-> "buff1", level |-> 0, tier |-> 0, caster |-> "slot", duration |-> 0, result |-> "", listSize |-> 2, mapSize |-> 1, towerTierAfter |-> 0, trackedAfter |-> FALSE],
       [event |-> "dup_removed", tick |-> 0, phase |-> "Action", family |-> 0, id |-> 1, buffType |-> "buff1", level |-> 0, tier |-> 0, caster |-> "slot", duration |-> 0, result |-> "", listSize |-> 1, mapSize |-> 0, towerTierAfter |-> 0, trackedAfter |-> FALSE],
       [event |-> "aura_resolved", tick |-> 0, phase |-> "Timers", family |-> 1, id |-> 0, buffType |-> "aura", level |-> 1, tier |-> 1, caster |-> "slot", duration |-> 0, result |-> "create", listSize |-> 0, mapSize |-> 0, towerTierAfter |-> 0, trackedAfter |-> TRUE],
       [event |-> "timer_tick", tick |-> 0, phase |-> "Timers", family |-> 0, id |-> 0, buffType |-> "buff1", level |-> 0, tier |-> 0, caster |-> "slot", duration |-> 0, result |-> "", listSize |-> 0, mapSize |-> 0, towerTierAfter |-> 0, trackedAfter |-> FALSE],
       [event |-> "buff_applied", tick |-> 0, phase |-> "Projectiles", family |-> 1, id |-> 0, buffType |-> "buff1", level |-> 1, tier |-> 1, caster |-> "slot", duration |-> 2, result |-> "created", listSize |-> 3, mapSize |-> 2, towerTierAfter |-> 0, trackedAfter |-> FALSE],
       [event |-> "buff_applied", tick |-> 0, phase |-> "Projectiles", family |-> 1, id |-> 0, buffType |-> "buff2", level |-> 1, tier |-> 1, caster |-> "ext", duration |-> 1, result |-> "created", listSize |-> 4, mapSize |-> 3, towerTierAfter |-> 0, trackedAfter |-> FALSE],
       [event |-> "buff_purged", tick |-> 0, phase |-> "Projectiles", family |-> 0, id |-> 0, buffType |-> "buff1", level |-> 0, tier |-> 0, caster |-> "slot", duration |-> 0, result |-> "", listSize |-> 0, mapSize |-> 0, towerTierAfter |-> 0, trackedAfter |-> FALSE],
       [event |-> "tower_sold", tick |-> 1, phase |-> "Action", family |-> 0, id |-> 0, buffType |-> "buff1", level |-> 0, tier |-> 0, caster |-> "slot", duration |-> 0, result |-> "", listSize |-> 0, mapSize |-> 0, towerTierAfter |-> 0, trackedAfter |-> FALSE] >>

BadTrace ==
    [SampleTrace EXCEPT ![10] =
        [SampleTrace[10] EXCEPT !.towerTierAfter = 1]]

=============================================================================
