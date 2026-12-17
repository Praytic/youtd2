---------------------------- MODULE Towers ----------------------------
(***************************************************************************)
(* YouTD2 tower and buff lifecycle: scope item 4.                          *)
(*                                                                         *)
(* Source inventory (clone at 773c022, read 2026-12-17):                   *)
(*   src/towers/tower.gd          - Tower._ready inheritance, update,      *)
(*                                  attack cooldown, remove_from_game      *)
(*   src/towers/tower_behavior.gd - triggers buff, auras, autocasts,       *)
(*                                  on_create / on_destruct                *)
(*   src/actions/action_build_tower.gd / action_upgrade_tower.gd /         *)
(*     action_sell_tower.gd / action_transform_tower.gd                    *)
(*   src/buffs/buff_type.gd       - apply paths, stacking behavior         *)
(*   src/buffs/buff.gd            - duration timer, refresh/upgrade,       *)
(*                                  expire/purge/cleanup, tree-exit removal*)
(*   src/buffs/aura.gd (+ .tscn)  - 0.2 s aura timer, target list,         *)
(*                                  level/tier takeover, level-down        *)
(*   src/unit/unit.gd             - _buff_map/_buff_list, modifier         *)
(*                                  accounting, purge_buff, death path     *)
(*   src/game_scene/game_client.gd - tick order: actions, then timers,     *)
(*                                  creeps, projectiles, towers            *)
(*   src/game_scene/manual_timer.gd - timeout when time_left <= 0          *)
(*   src/items/item.gd            - stacking-disabled triggers/aura        *)
(*                                  carrier buffs, same-id item names       *)
(*                                                                         *)
(* Textbook model: a tower is built, upgraded through tiers, transformed,  *)
(* or sold; a buff type has at most one active instance per unit, the      *)
(* strongest application wins, refresh extends duration, buffs expire     *)
(* after their duration, purge removes the most recent purgable buff,     *)
(* aura effects apply in range and are removed out of range, and every    *)
(* created buff is cleaned up exactly once with its modifier removed.     *)
(*                                                                         *)
(* Deviations from the textbook model, enumerated from the code:           *)
(*  T1. Tick order is fixed by GameClient: serialized actions execute      *)
(*      first, then _update_state updates manual timers, creeps,           *)
(*      projectiles, and towers, in that order (each group sorted by uid   *)
(*      only in multiplayer; single-player order is group order). A buff   *)
(*      expiring this tick is therefore gone before towers attack, a buff   *)
(*      applied by a projectile hit is present for the tower phase, and a   *)
(*      tower built/upgraded/transformed by an action updates (and can     *)
(*      attack, cooldown starts at 0) in the same tick. Modeled as the     *)
(*      phase variable; paused ticks execute actions but skip updates.     *)
(*  T2. Upgrade/transform create the new tower first (Tower._ready runs:   *)
(*      items, oils, level/experience, kill/damage stats, and buff groups  *)
(*      are inherited from the preceding tower; wisdom/innate/specials     *)
(*      modifiers, a fresh permanent triggers buff, auras, and autocasts   *)
(*      are created; on_create runs) and only then remove the preceding    *)
(*      tower (on_destruct, then tree exit). Buffs ON the old tower are    *)
(*      not inherited, and buffs CAST BY the old tower are removed by      *)
(*      caster tree-exit even though its replacement is already live.      *)
(*      Sell drops items to the stash first, then removes the tower.       *)
(*      Upgrade/transform verify transform_is_allowed (chrono jumper can   *)
(*      clear it); sell does not check it. Economy accounting for these     *)
(*      actions is in Economy.tla and is not repeated here.                *)
(*  T3. Stacking is by buff type unique name (owner script path +          *)
(*      variable name), not by caster. For tower-owned buffs of the same   *)
(*      family, tier beats level: a higher-tier application removes the    *)
(*      active buff (cleanup, no expire) and creates a new one whatever    *)
(*      the levels; a lower-tier application is discarded whatever its     *)
(*      level. This tier rule is an original-game deviation, duplicated    *)
(*      with slight differences in Aura. Otherwise higher level upgrades   *)
(*      the active instance in place, equal level refreshes it, and lower  *)
(*      level is discarded without even refreshing duration.               *)
(*  T4. Upgrade/refresh mutate the old instance: caster, tower family/     *)
(*      tier, modifier, friendly flag, and original duration all stay      *)
(*      from creation. Refresh (and upgrade) reset remaining duration to   *)
(*      the ORIGINAL duration, which was computed once in Buff._ready as   *)
(*      time * caster buff-duration modifier (times target debuff-        *)
(*      duration modifier for unfriendly buffs). A stronger reapplication *)
(*      with a longer nominal duration does not lengthen the buff, and     *)
(*      removal of the refreshing caster does not remove a buff whose      *)
(*      recorded caster is someone else.                                   *)
(*  T5. Stacking runs before validity checks in BuffType._apply_internal.  *)
(*      A zero/negative-duration application (or one to a unit queued     *)
(*      for deletion) creates no buff and fires no CREATE, but if an       *)
(*      active buff exists it can still upgrade/refresh it, and a          *)
(*      higher-tier zero-duration application removes the active buff      *)
(*      and replaces it with nothing. Modeled as duration 0;              *)
(*      NoZeroApplyEffectInv is expected to FAIL (TowersFindings.cfg).     *)
(*  T6. apply_to_unit_permanent sets purgable=false on the RETURNED buff   *)
(*      after applying. When stacking returns a pre-existing timed buff    *)
(*      (refresh/upgrade/discard), that buff becomes non-purgable while    *)
(*      keeping its old finite duration. Modeled as duration -1 clearing   *)
(*      purgable on upgrade/refresh.                                        *)
(*  T7. Removal causes differ in events but share one cleanup: expire      *)
(*      (EXPIRE then CLEANUP), purge (PURGE then CLEANUP), aura removal    *)
(*      (EXPIRE then CLEANUP, per original-engine docs), target death      *)
(*      (DEATH then CLEANUP), target/caster/buff-type tree exit and        *)
(*      stacking replacement (CLEANUP only). _cleanup_done is set before   *)
(*      cleanup handlers run, so cleanup fires at most once even if a      *)
(*      handler removes the buff again; handlers are suppressed entirely   *)
(*      if the buff is already queued for deletion. Periodic timers are    *)
(*      created before the duration timer, so in multiplayer uid order a   *)
(*      periodic event due the same tick fires before expiry.              *)
(*  T8. Unit.purge_buff is documented as removing the most recent buff     *)
(*      but iterates _buff_list from the front and breaks on the first     *)
(*      purgable buff with matching friendly flag: it removes the OLDEST   *)
(*      matching buff. Modeled with the order sequence;                    *)
(*      PurgeMostRecentInv is expected to FAIL (TowersFindings.cfg).       *)
(*  T9. Aura takeover by level does not track the target. Aura keeps a     *)
(*      _target_list of units it created the effect on; if the effect      *)
(*      already exists from another aura and this aura is stronger by      *)
(*      level, _change_buff_level_to_this_aura_level changes level and     *)
(*      recorded caster but does not append the unit to this aura's        *)
(*      target list (tier takeover does append, because it recreates).     *)
(*      When the unit leaves range, the first aura skips removal (caster   *)
(*      no longer matches) and the second never tries (not tracked), so    *)
(*      the permanent, non-purgable aura effect stays until the recorded   *)
(*      caster exits the tree. AuraInRangeInv is expected to FAIL.         *)
(* T10. Aura level-down is approximate: _on_caster_level_changed compares   *)
(*      buff level against the caster's unit level, not the aura level     *)
(*      (level + level_add * caster level), then sets the aura level and   *)
(*      emits REFRESH; it only iterates tracked targets, and the comment   *)
(*      admits a two-aura level-down dips for 0.2 s until the next tick.    *)
(*      Aura refresh() likewise only reaches in-range buffs whose          *)
(*      recorded caster is this tower.                                     *)
(* T11. disable_stacking_behavior (tower/item triggers buffs, item aura    *)
(*      carriers) allows multiple instances with the same unique name:     *)
(*      two same-id items on one tower create two triggers buffs named     *)
(*      item-<id>-_triggers_bt. _buff_list holds both, but _buff_map       *)
(*      holds only the last added, and _remove_buff_internal erases the    *)
(*      map entry by name unconditionally, so removing either instance     *)
(*      makes get_buff_of_type return null while the other instance is     *)
(*      still active. Modeled as dupIds/dupMap on the target unit to       *)
(*      share the map/list accounting; in code the reachable case is on    *)
(*      a tower. DupMapCompleteInv is expected to FAIL.                    *)
(* T12. Modifier accounting is incremental, never recomputed: add applies  *)
(*      value_base + level_add * buff level, set_level subtracts the old   *)
(*      level and adds the new, removal subtracts the current level.       *)
(*      Direct modifiers (wisdom/innate/specials/items) instead scale      *)
(*      with unit level via set_level; buff modifiers do not react to      *)
(*      target level changes. ModifierEqInv checks the incremental total  *)
(*      against the sum over active buffs.                                 *)
(* T13. Stun/silence/ethereal are plain counters incremented on buff       *)
(*      CREATE and decremented on CLEANUP (cb_stun/cb_silence), with no    *)
(*      floor: a cleanup without a matching create (or vice versa) would  *)
(*      drive the count negative and remove_stun would miss the == 0       *)
(*      effect-destroy edge. Stun also has diminishing returns: a 0.3 s    *)
(*      periodic randomly cancels it after 15-30 s total stun. Counters    *)
(*      are abstracted into modifier/cleanup accounting here.             *)
(* T14. Attack cooldown is not a ManualTimer: Tower.update clamps it to   *)
(*      the current attack period, decrements by delta, and on attack     *)
(*      adds the period (not sets), so lag does not skip attacks; a        *)
(*      stunned tower does not decrement cooldown at all. A replacement    *)
(*      tower starts at cooldown 0 (T2). Modeled as cooldownReady with a   *)
(*      two-tick abstract period.                                          *)
(***************************************************************************)
EXTENDS Integers, FiniteSets, Sequences, TLC

CONSTANTS
    MaxTick,        \* tick bound; phases cycle Action..Towers per tick
    MaxGen,         \* bound on tower generations in the build slot
    MaxCreated      \* bound on buff instances created (apply/purge cycles)

Types == {"aura", "buff1", "buff2"}   \* aura effect type + two normal types
NormalTypes == {"buff1", "buff2"}
Auras == {"slot", "ext"}              \* slot tower's aura, external tower's aura
Casters == {"slot", "ext"}
Phases == {"Action", "Timers", "Creeps", "Projectiles", "Towers"}
PhaseRank == [Action |-> 0, Timers |-> 1, Creeps |-> 2,
              Projectiles |-> 3, Towers |-> 4]
NextPhase == [Action |-> "Timers", Timers |-> "Creeps",
              Creeps |-> "Projectiles", Projectiles |-> "Towers"]

NoBuff == [active |-> FALSE, level |-> 0, tier |-> 0, family |-> 0,
           caster |-> "none", gen |-> 0, remaining |-> 0, original |-> 0,
           purgable |-> FALSE, aura |-> FALSE]

VARIABLES
    tick, phase,
    towerTier,      \* 0 = empty slot, else 1..2 (abstracted tiers)
    towerFamily,    \* 0 = empty, else 1..2
    towerGen,       \* generation of the tower in the slot (T2)
    towerLevel,     \* inherited across upgrade/transform, reset on build
    cooldownReady,  \* attack cooldown elapsed (T14)
    triggers,       \* permanent triggers buff of the current tower (T2)
    targetAlive,    \* the creep receiving buffs
    inRange,        \* creep inside the slot aura's range
    buff,           \* buff[t]: active instance record or NoBuff
    order,          \* Unit._buff_list order of stacking types (T8)
    dupIds,         \* stacking-disabled instances present (T11)
    dupMap,         \* instance _buff_map points at, 0 = no entry (T11)
    tracked,        \* auras whose _target_list contains the creep (T9)
    auraOutTicked,  \* ghost: aura ticked while creep out of range
    modifier,       \* incremental modifier total on the creep (T12)
    created, cleaned, expired, purged,  \* ghost lifecycle counters
    periodicCount, attacks, deaths,     \* ghost counters
    timersDone,     \* manual timers processed this tick (T1)
    fired,          \* types whose periodic event fired this tick (T7)
    attackedThisTick,
    purgeWasOldest, \* ghost: purge removed oldest, not most recent (T8)
    zeroApplyChanged, \* ghost: zero-duration apply changed state (T5)
    lastReplaceLevel, lastReplaceGen    \* ghost inheritance check (T2)

vars == <<tick, phase, towerTier, towerFamily, towerGen, towerLevel,
          cooldownReady, triggers, targetAlive, inRange, buff, order,
          dupIds, dupMap, tracked, auraOutTicked, modifier, created, cleaned,
          expired, purged, periodicCount, attacks, deaths, timersDone,
          fired, attackedThisTick, purgeWasOldest, zeroApplyChanged,
          lastReplaceLevel, lastReplaceGen>>

ModifierOf(bf, dup) ==
    (IF bf["aura"].active THEN bf["aura"].level ELSE 0)
    + (IF bf["buff1"].active THEN bf["buff1"].level ELSE 0)
    + (IF bf["buff2"].active THEN bf["buff2"].level ELSE 0)
    + Cardinality(dup)

ActiveCount(bf, dup) ==
    Cardinality({t \in Types : bf[t].active}) + Cardinality(dup)

\* Remove the stacking buffs in R (cleanup accounting shared by all
\* removal causes, T7). Caller sets expired/purged and other variables.
RemoveBuffs(R) ==
    /\ buff' = [t \in Types |-> IF t \in R THEN NoBuff ELSE buff[t]]
    /\ order' = SelectSeq(order, LAMBDA x : x \notin R)
    /\ modifier' = ModifierOf(buff', dupIds')
    /\ cleaned' = cleaned + Cardinality(R)

Init ==
    /\ tick = 0 /\ phase = "Action"
    /\ towerTier = 0 /\ towerFamily = 0 /\ towerGen = 0
    /\ towerLevel = 0 /\ cooldownReady = FALSE /\ triggers = FALSE
    /\ targetAlive = TRUE /\ inRange = TRUE
    /\ buff = [t \in Types |-> NoBuff]
    /\ order = <<>> /\ dupIds = {} /\ dupMap = 0
    /\ tracked = {} /\ auraOutTicked = {}
    /\ modifier = 0
    /\ created = 0 /\ cleaned = 0 /\ expired = 0 /\ purged = 0
    /\ periodicCount = 0 /\ attacks = 0 /\ deaths = 0
    /\ timersDone = FALSE /\ fired = {} /\ attackedThisTick = FALSE
    /\ purgeWasOldest = FALSE /\ zeroApplyChanged = FALSE
    /\ lastReplaceLevel = 0 /\ lastReplaceGen = 0

\* ---- Tower lifecycle (Action phase: serialized actions, T1/T2) ----

Build(family) ==
    /\ phase = "Action" /\ towerTier = 0 /\ towerGen < MaxGen
    /\ family \in 1..2
    /\ towerTier' = 1 /\ towerFamily' = family /\ towerGen' = towerGen + 1
    /\ towerLevel' = 1 /\ cooldownReady' = TRUE /\ triggers' = TRUE
    /\ UNCHANGED <<tick, phase, targetAlive, inRange, buff, order, dupIds,
                  dupMap, tracked, auraOutTicked, modifier, created,
                  cleaned, expired, purged, periodicCount, attacks, deaths,
                  timersDone, fired, attackedThisTick, purgeWasOldest,
                  zeroApplyChanged, lastReplaceLevel, lastReplaceGen>>

\* Shared shape of upgrade/transform: new tower first, old removed,
\* slot-cast buffs die with the old caster, self buffs not inherited.
ReplaceTower(newTier, newFamily) ==
    LET R == {t \in Types : buff[t].active /\ buff[t].gen = towerGen
                            /\ buff[t].caster = "slot"}
    IN
    /\ towerTier' = newTier /\ towerFamily' = newFamily
    /\ towerGen' = towerGen + 1
    /\ cooldownReady' = TRUE /\ triggers' = TRUE
    /\ lastReplaceLevel' = towerLevel /\ lastReplaceGen' = towerGen + 1
    /\ dupIds' = dupIds
    /\ RemoveBuffs(R)
    /\ UNCHANGED <<tick, phase, towerLevel, targetAlive, inRange, dupMap,
                  tracked, auraOutTicked, created, expired, purged,
                  periodicCount, attacks, deaths, timersDone, fired,
                  attackedThisTick, purgeWasOldest, zeroApplyChanged>>

Upgrade ==
    /\ phase = "Action" /\ towerTier = 1 /\ towerGen < MaxGen
    /\ ReplaceTower(2, towerFamily)

Transform(newFamily, newTier) ==
    /\ phase = "Action" /\ towerTier > 0 /\ towerGen < MaxGen
    /\ newFamily \in 1..2 /\ newFamily /= towerFamily
    /\ newTier \in 1..2
    /\ ReplaceTower(newTier, newFamily)

Sell ==
    /\ phase = "Action" /\ towerTier > 0
    \* no transformAllowed check on sell (T2)
    /\ LET R == {t \in Types : buff[t].active /\ buff[t].gen = towerGen
                            /\ buff[t].caster = "slot"}
       IN
       /\ towerTier' = 0 /\ towerFamily' = 0
       /\ towerLevel' = 0 /\ cooldownReady' = FALSE /\ triggers' = FALSE
       /\ dupIds' = dupIds
       /\ RemoveBuffs(R)
       /\ UNCHANGED <<tick, phase, towerGen, targetAlive, inRange, dupMap,
                     tracked, auraOutTicked, created, expired, purged,
                     periodicCount, attacks, deaths, timersDone, fired,
                     attackedThisTick, purgeWasOldest, zeroApplyChanged,
                     lastReplaceLevel, lastReplaceGen>>

Attack ==
    /\ phase = "Towers" /\ towerTier > 0 /\ targetAlive
    /\ cooldownReady /\ ~attackedThisTick
    /\ attacks' = attacks + 1
    /\ cooldownReady' = FALSE /\ attackedThisTick' = TRUE
    /\ UNCHANGED <<tick, phase, towerTier, towerFamily, towerGen,
                  towerLevel, triggers, targetAlive, inRange, buff, order,
                  dupIds, dupMap, tracked, auraOutTicked, modifier,
                  created, cleaned, expired, purged, periodicCount, deaths,
                  timersDone, fired, purgeWasOldest, zeroApplyChanged,
                  lastReplaceLevel, lastReplaceGen>>

GainLevel ==
    /\ phase = "Towers" /\ towerTier > 0 /\ towerLevel < 2
    /\ towerLevel' = towerLevel + 1
    /\ UNCHANGED <<tick, phase, towerTier, towerFamily, towerGen,
                  cooldownReady, triggers, targetAlive, inRange, buff,
                  order, dupIds, dupMap, tracked, auraOutTicked, modifier,
                  created, cleaned, expired, purged, periodicCount,
                  attacks, deaths, timersDone, fired, attackedThisTick,
                  purgeWasOldest, zeroApplyChanged, lastReplaceLevel,
                  lastReplaceGen>>

\* ---- Buff application and stacking (T3-T6) ----

\* duration: 1..2 timed ticks, -1 permanent, 0 invalid (T5/T6).
\* Caster "slot" is the tower in the slot (tier/family/gen must match);
\* caster "ext" is another tower of the given tier/family.
ApplyBuff(t, level, tier, family, caster, duration) ==
    /\ phase \in {"Projectiles", "Towers"}
    /\ t \in NormalTypes /\ targetAlive
    /\ level \in 1..2 /\ tier \in 1..2 /\ family \in 1..2
    /\ caster \in Casters /\ duration \in {-1, 0, 1, 2}
    /\ caster = "slot" => (towerTier = tier /\ towerFamily = family)
    \* Bounds abstraction: external casters are family 1 (the slot tower
    \* provides the other family), and buff2 is a plain purgable buff
    \* whose only job is buff_list order for purge (T8); buff1 carries
    \* the full stacking parameter space.
    /\ caster = "ext" => family = 1
    /\ t = "buff2" => (level = 1 /\ tier = 1 /\ family = 1
                       /\ caster = "ext" /\ duration = 1)
    /\ LET old == buff[t]
           gen == IF caster = "slot" THEN towerGen ELSE 0
           tierWins == old.active /\ old.family = family /\ tier > old.tier
           tierLoses == old.active /\ old.family = family /\ tier < old.tier
           newRec == [active |-> TRUE, level |-> level, tier |-> tier,
                      family |-> family, caster |-> caster, gen |-> gen,
                      remaining |-> duration, original |-> duration,
                      purgable |-> duration /= -1, aura |-> FALSE]
       IN
       /\ ~tierLoses
       /\ \/ \* create (invalid duration creates nothing: excluded, T5)
             /\ ~old.active /\ duration /= 0 /\ created < MaxCreated
             /\ buff' = [buff EXCEPT ![t] = newRec]
             /\ order' = Append(order, t)
             /\ created' = created + 1 /\ cleaned' = cleaned
             /\ zeroApplyChanged' = zeroApplyChanged
          \/ \* higher tier same family replaces (T3); duration 0
             \* removes and replaces with nothing (T5)
             /\ tierWins
             /\ IF duration = 0
                THEN /\ buff' = [buff EXCEPT ![t] = NoBuff]
                     /\ order' = SelectSeq(order, LAMBDA x : x /= t)
                     /\ created' = created /\ cleaned' = cleaned + 1
                     /\ zeroApplyChanged' = TRUE
                ELSE /\ created < MaxCreated
                     /\ buff' = [buff EXCEPT ![t] = newRec]
                     /\ order' = Append(SelectSeq(order, LAMBDA x : x /= t), t)
                     /\ created' = created + 1 /\ cleaned' = cleaned + 1
                     /\ zeroApplyChanged' = zeroApplyChanged
          \/ \* upgrade in place: old caster/tier/family/original stay,
             \* remaining resets to original (T4); permanent apply
             \* clears purgable (T6); zero duration still upgrades (T5)
             /\ old.active /\ ~tierWins /\ level > old.level
             /\ buff' = [buff EXCEPT ![t] =
                    [old EXCEPT !.level = level,
                                !.remaining = old.original,
                                !.purgable = old.purgable /\ duration /= -1]]
             /\ order' = order
             /\ created' = created /\ cleaned' = cleaned
             /\ zeroApplyChanged' = (zeroApplyChanged \/ duration = 0)
          \/ \* refresh in place (T4/T5/T6 as above)
             /\ old.active /\ ~tierWins /\ level = old.level
             /\ old.remaining < old.original
             /\ buff' = [buff EXCEPT ![t] =
                    [old EXCEPT !.remaining = old.original,
                                !.purgable = old.purgable /\ duration /= -1]]
             /\ order' = order
             /\ created' = created /\ cleaned' = cleaned
             /\ zeroApplyChanged' = (zeroApplyChanged \/ duration = 0)
       /\ modifier' = ModifierOf(buff', dupIds)
    /\ UNCHANGED <<tick, phase, towerTier, towerFamily, towerGen,
                  towerLevel, cooldownReady, triggers, targetAlive,
                  inRange, dupIds, dupMap, tracked, auraOutTicked, expired,
                  purged, periodicCount, attacks, deaths, timersDone,
                  fired, attackedThisTick, purgeWasOldest,
                  lastReplaceLevel, lastReplaceGen>>

\* ---- Aura (T9/T10): 0.2 s timer, abstracted to the Timers phase ----

AuraTick(aura, level, tier, family) ==
    /\ phase = "Timers" /\ targetAlive
    /\ aura \in Auras /\ level \in 1..2 /\ tier \in 1..2 /\ family \in 1..2
    /\ aura = "slot" => (towerTier = tier /\ towerFamily = family)
    \* Bounds abstraction as in ApplyBuff: external aura is tier 1,
    \* family 1; tier takeover is exercised by the slot aura.
    /\ aura = "ext" => (tier = 1 /\ family = 1)
    /\ LET old == buff["aura"]
           gen == IF aura = "slot" THEN towerGen ELSE 0
           newRec == [active |-> TRUE, level |-> level, tier |-> tier,
                      family |-> family, caster |-> aura, gen |-> gen,
                      remaining |-> -1, original |-> -1,
                      purgable |-> FALSE, aura |-> TRUE]
       IN
       IF ~inRange
       THEN \* out of range: only tracked targets are even considered
            \* for removal, and only if recorded caster matches (T9)
            /\ tracked' = tracked \ {aura}
            /\ auraOutTicked' = auraOutTicked \cup {aura}
            /\ dupIds' = dupIds
            /\ IF old.active /\ old.caster = aura /\ aura \in tracked
               THEN /\ RemoveBuffs({"aura"}) /\ expired' = expired + 1
               ELSE /\ buff' = buff /\ order' = order
                    /\ modifier' = modifier /\ cleaned' = cleaned
                    /\ expired' = expired
            /\ created' = created
       ELSE /\ auraOutTicked' = auraOutTicked \ {aura}
            /\ dupIds' = dupIds
            /\ \/ \* create and track
                  /\ ~old.active /\ created < MaxCreated
                  /\ buff' = [buff EXCEPT !["aura"] = newRec]
                  /\ order' = Append(order, "aura")
                  /\ tracked' = tracked \cup {aura}
                  /\ created' = created + 1 /\ cleaned' = cleaned
                  /\ expired' = expired
               \/ \* tier takeover recreates and tracks (T9)
                  /\ old.active /\ old.family = family /\ tier > old.tier
                  /\ created < MaxCreated
                  /\ buff' = [buff EXCEPT !["aura"] = newRec]
                  /\ order' = Append(SelectSeq(order, LAMBDA x : x /= "aura"),
                                     "aura")
                  /\ tracked' = tracked \cup {aura}
                  /\ created' = created + 1 /\ cleaned' = cleaned + 1
                  /\ expired' = expired + 1
               \/ \* level takeover / increase: level and recorded caster
                  \* change, tier/family stay, target NOT tracked (T9)
                  /\ old.active /\ level > old.level
                  /\ ~(old.family = family /\ tier > old.tier)
                  /\ buff' = [buff EXCEPT !["aura"] =
                         [old EXCEPT !.level = level, !.caster = aura,
                                     !.gen = gen]]
                  /\ order' = order /\ tracked' = tracked
                  /\ created' = created /\ cleaned' = cleaned
                  /\ expired' = expired
            /\ modifier' = ModifierOf(buff', dupIds)
    /\ UNCHANGED <<tick, phase, towerTier, towerFamily, towerGen,
                  towerLevel, cooldownReady, triggers, targetAlive,
                  inRange, dupMap, purged, periodicCount, attacks, deaths,
                  timersDone, fired, attackedThisTick, purgeWasOldest,
                  zeroApplyChanged, lastReplaceLevel, lastReplaceGen>>

\* Caster level-down reaches only tracked targets (T10).
AuraLevelDown(aura, newLevel) ==
    /\ phase = "Towers" /\ aura \in tracked
    /\ buff["aura"].active /\ buff["aura"].caster = aura
    /\ newLevel \in 1..2 /\ newLevel < buff["aura"].level
    /\ buff' = [buff EXCEPT !["aura"] =
           [buff["aura"] EXCEPT !.level = newLevel]]
    /\ modifier' = ModifierOf(buff', dupIds)
    /\ UNCHANGED <<tick, phase, towerTier, towerFamily, towerGen,
                  towerLevel, cooldownReady, triggers, targetAlive,
                  inRange, order, dupIds, dupMap, tracked, auraOutTicked,
                  created, cleaned, expired, purged, periodicCount,
                  attacks, deaths, timersDone, fired, attackedThisTick,
                  purgeWasOldest, zeroApplyChanged, lastReplaceLevel,
                  lastReplaceGen>>

\* ---- Stacking-disabled duplicates and the buff map (T11) ----

DupAdd(id) ==
    /\ phase = "Action" /\ targetAlive /\ id \in 1..2 /\ id \notin dupIds
    /\ created < MaxCreated
    /\ dupIds' = dupIds \cup {id} /\ dupMap' = id
    /\ created' = created + 1
    /\ modifier' = ModifierOf(buff, dupIds')
    /\ UNCHANGED <<tick, phase, towerTier, towerFamily, towerGen,
                  towerLevel, cooldownReady, triggers, targetAlive,
                  inRange, buff, order, tracked, auraOutTicked, cleaned,
                  expired, purged, periodicCount, attacks, deaths,
                  timersDone, fired, attackedThisTick, purgeWasOldest,
                  zeroApplyChanged, lastReplaceLevel, lastReplaceGen>>

DupRemove(id) ==
    /\ phase = "Action" /\ id \in dupIds
    /\ dupIds' = dupIds \ {id}
    /\ dupMap' = 0   \* erased by name, whoever it pointed at (T11)
    /\ cleaned' = cleaned + 1
    /\ modifier' = ModifierOf(buff, dupIds')
    /\ UNCHANGED <<tick, phase, towerTier, towerFamily, towerGen,
                  towerLevel, cooldownReady, triggers, targetAlive,
                  inRange, buff, order, tracked, auraOutTicked, created,
                  expired, purged, periodicCount, attacks, deaths,
                  timersDone, fired, attackedThisTick, purgeWasOldest,
                  zeroApplyChanged, lastReplaceLevel, lastReplaceGen>>

\* ---- Timers: periodic before expiry (T1/T7) ----

PeriodicFire(t) ==
    /\ phase = "Timers" /\ buff[t].active /\ buff[t].remaining > 0
    /\ t \notin fired
    /\ fired' = fired \cup {t} /\ periodicCount' = periodicCount + 1
    /\ UNCHANGED <<tick, phase, towerTier, towerFamily, towerGen,
                  towerLevel, cooldownReady, triggers, targetAlive,
                  inRange, buff, order, dupIds, dupMap, tracked,
                  auraOutTicked, modifier, created, cleaned, expired,
                  purged, attacks, deaths, timersDone, attackedThisTick,
                  purgeWasOldest, zeroApplyChanged, lastReplaceLevel,
                  lastReplaceGen>>

TimerTick ==
    /\ phase = "Timers" /\ ~timersDone
    /\ \A t \in Types :
         (buff[t].active /\ buff[t].remaining > 0) => t \in fired
    /\ LET R == {t \in Types : buff[t].active /\ buff[t].remaining = 1}
       IN
       /\ buff' = [t \in Types |->
              IF t \in R THEN NoBuff
              ELSE IF buff[t].active /\ buff[t].remaining > 1
                   THEN [buff[t] EXCEPT !.remaining = buff[t].remaining - 1]
                   ELSE buff[t]]
       /\ order' = SelectSeq(order, LAMBDA x : x \notin R)
       /\ modifier' = ModifierOf(buff', dupIds)
       /\ cleaned' = cleaned + Cardinality(R)
       /\ expired' = expired + Cardinality(R)
    /\ timersDone' = TRUE
    /\ UNCHANGED <<tick, phase, towerTier, towerFamily, towerGen,
                  towerLevel, cooldownReady, triggers, targetAlive,
                  inRange, dupIds, dupMap, tracked, auraOutTicked, created,
                  purged, periodicCount, attacks, deaths, fired,
                  attackedThisTick, purgeWasOldest, zeroApplyChanged,
                  lastReplaceLevel, lastReplaceGen>>

\* ---- Purge, death, caster/buff-type exit (T7/T8) ----

Purge ==
    /\ phase \in {"Projectiles", "Towers"} /\ targetAlive
    /\ LET purgableSeq == SelectSeq(order, LAMBDA x : buff[x].purgable)
       IN
       /\ purgableSeq /= <<>>
       /\ dupIds' = dupIds
       /\ RemoveBuffs({Head(purgableSeq)})
       /\ purged' = purged + 1
       /\ purgeWasOldest' = (purgeWasOldest \/ Len(purgableSeq) >= 2)
    /\ UNCHANGED <<tick, phase, towerTier, towerFamily, towerGen,
                  towerLevel, cooldownReady, triggers, targetAlive,
                  inRange, dupMap, tracked, auraOutTicked, created,
                  expired, periodicCount, attacks, deaths, timersDone,
                  fired, attackedThisTick, zeroApplyChanged,
                  lastReplaceLevel, lastReplaceGen>>

KillTarget ==
    /\ phase = "Projectiles" /\ targetAlive
    /\ LET R == {t \in Types : buff[t].active}
       IN
       /\ buff' = [t \in Types |-> NoBuff]
       /\ order' = <<>>
       /\ cleaned' = cleaned + Cardinality(R) + Cardinality(dupIds)
       /\ modifier' = 0
    /\ targetAlive' = FALSE /\ inRange' = FALSE
    /\ dupIds' = {} /\ dupMap' = 0 /\ auraOutTicked' = {}
    /\ deaths' = deaths + 1
    /\ UNCHANGED <<tick, phase, towerTier, towerFamily, towerGen,
                  towerLevel, cooldownReady, triggers, tracked, created,
                  expired, purged, periodicCount, attacks, timersDone,
                  fired, attackedThisTick, purgeWasOldest,
                  zeroApplyChanged, lastReplaceLevel, lastReplaceGen>>

RespawnTarget ==
    /\ phase = "Action" /\ ~targetAlive
    /\ targetAlive' = TRUE /\ inRange' = TRUE
    /\ UNCHANGED <<tick, phase, towerTier, towerFamily, towerGen,
                  towerLevel, cooldownReady, triggers, buff, order, dupIds,
                  dupMap, tracked, auraOutTicked, modifier, created,
                  cleaned, expired, purged, periodicCount, attacks, deaths,
                  timersDone, fired, attackedThisTick, purgeWasOldest,
                  zeroApplyChanged, lastReplaceLevel, lastReplaceGen>>

MoveTarget ==
    /\ phase = "Creeps" /\ targetAlive
    /\ inRange' = ~inRange
    /\ auraOutTicked' = IF inRange' THEN {} ELSE auraOutTicked
    /\ UNCHANGED <<tick, phase, towerTier, towerFamily, towerGen,
                  towerLevel, cooldownReady, triggers, targetAlive, buff,
                  order, dupIds, dupMap, tracked, modifier, created,
                  cleaned, expired, purged, periodicCount, attacks, deaths,
                  timersDone, fired, attackedThisTick, purgeWasOldest,
                  zeroApplyChanged, lastReplaceLevel, lastReplaceGen>>

ExternalCasterExit ==
    /\ phase \in {"Action", "Towers"}
    /\ LET R == {t \in Types : buff[t].active /\ buff[t].caster = "ext"}
       IN
       /\ R /= {}
       /\ dupIds' = dupIds
       /\ RemoveBuffs(R)
    /\ UNCHANGED <<tick, phase, towerTier, towerFamily, towerGen,
                  towerLevel, cooldownReady, triggers, targetAlive,
                  inRange, dupMap, tracked, auraOutTicked, created,
                  expired, purged, periodicCount, attacks, deaths,
                  timersDone, fired, attackedThisTick, purgeWasOldest,
                  zeroApplyChanged, lastReplaceLevel, lastReplaceGen>>

BuffTypeExit(t) ==
    /\ phase \in {"Action", "Towers"} /\ buff[t].active
    /\ dupIds' = dupIds
    /\ RemoveBuffs({t})
    /\ UNCHANGED <<tick, phase, towerTier, towerFamily, towerGen,
                  towerLevel, cooldownReady, triggers, targetAlive,
                  inRange, dupMap, tracked, auraOutTicked, created,
                  expired, purged, periodicCount, attacks, deaths,
                  timersDone, fired, attackedThisTick, purgeWasOldest,
                  zeroApplyChanged, lastReplaceLevel, lastReplaceGen>>

\* ---- Phase advance (T1) ----

AdvancePhase ==
    /\ phase /= "Towers"
    /\ phase = "Timers" => timersDone
    /\ phase' = NextPhase[phase]
    /\ UNCHANGED <<tick, towerTier, towerFamily, towerGen, towerLevel,
                  cooldownReady, triggers, targetAlive, inRange, buff,
                  order, dupIds, dupMap, tracked, auraOutTicked, modifier,
                  created, cleaned, expired, purged, periodicCount,
                  attacks, deaths, timersDone, fired, attackedThisTick,
                  purgeWasOldest, zeroApplyChanged, lastReplaceLevel,
                  lastReplaceGen>>

NextTick ==
    /\ phase = "Towers" /\ tick < MaxTick
    /\ tick' = tick + 1 /\ phase' = "Action"
    /\ timersDone' = FALSE /\ fired' = {}
    \* two-tick abstract attack period (T14)
    /\ cooldownReady' = (towerTier > 0 /\ ~attackedThisTick)
    /\ attackedThisTick' = FALSE
    /\ UNCHANGED <<towerTier, towerFamily, towerGen, towerLevel, triggers,
                  targetAlive, inRange, buff, order, dupIds, dupMap,
                  tracked, auraOutTicked, modifier, created, cleaned,
                  expired, purged, periodicCount, attacks, deaths,
                  purgeWasOldest, zeroApplyChanged, lastReplaceLevel,
                  lastReplaceGen>>

Next ==
    \/ \E f \in 1..2 : Build(f)
    \/ Upgrade
    \/ \E f \in 1..2, tr \in 1..2 : Transform(f, tr)
    \/ Sell
    \/ Attack
    \/ GainLevel
    \/ \E t \in NormalTypes, l \in 1..2, tr \in 1..2, f \in 1..2,
          c \in Casters, d \in {-1, 0, 1, 2} :
         ApplyBuff(t, l, tr, f, c, d)
    \/ \E a \in Auras, l \in 1..2, tr \in 1..2, f \in 1..2 :
         AuraTick(a, l, tr, f)
    \/ \E a \in Auras, l \in 1..2 : AuraLevelDown(a, l)
    \/ \E id \in 1..2 : DupAdd(id)
    \/ \E id \in 1..2 : DupRemove(id)
    \/ \E t \in Types : PeriodicFire(t)
    \/ TimerTick
    \/ Purge
    \/ KillTarget
    \/ RespawnTarget
    \/ MoveTarget
    \/ ExternalCasterExit
    \/ \E t \in Types : BuffTypeExit(t)
    \/ AdvancePhase
    \/ NextTick

Spec == Init /\ [][Next]_vars

\* Ghost counters that neither guard actions nor appear in the main
\* invariants (expired, purged, periodicCount, attacks, deaths,
\* and the two findings ghosts) are excluded from the
\* view so TLC does not distinguish states that differ only in them.
View == <<tick, phase, towerTier, towerFamily, towerGen, towerLevel,
          cooldownReady, triggers, targetAlive, inRange, buff, order,
          dupIds, dupMap, tracked, auraOutTicked, modifier, created,
          cleaned, timersDone, fired, attackedThisTick,
          lastReplaceLevel, lastReplaceGen>>

\* Findings invariants read the two findings ghosts, so they stay in.
ViewFindings == <<View, purgeWasOldest, zeroApplyChanged>>

\* ---- Invariants ----

TypeOK ==
    /\ tick \in 0..MaxTick /\ phase \in Phases
    /\ towerTier \in 0..2 /\ towerFamily \in 0..2
    /\ towerGen \in 0..MaxGen /\ towerLevel \in 0..2
    /\ cooldownReady \in BOOLEAN /\ triggers \in BOOLEAN
    /\ targetAlive \in BOOLEAN /\ inRange \in BOOLEAN
    /\ \A t \in Types :
         /\ buff[t].active \in BOOLEAN
         /\ buff[t].level \in 0..2 /\ buff[t].tier \in 0..2
         /\ buff[t].family \in 0..2
         /\ buff[t].caster \in {"none", "slot", "ext"}
         /\ buff[t].gen \in 0..MaxGen
         /\ buff[t].remaining \in -1..2 /\ buff[t].original \in -1..2
         /\ buff[t].purgable \in BOOLEAN /\ buff[t].aura \in BOOLEAN
    /\ order \in Seq(Types) /\ Len(order) <= 3
    /\ dupIds \subseteq 1..2 /\ dupMap \in 0..2
    /\ tracked \subseteq Auras /\ auraOutTicked \subseteq Auras
    /\ modifier \in 0..8
    /\ created \in 0..MaxCreated /\ cleaned \in 0..MaxCreated
    /\ expired \in 0..MaxCreated /\ purged \in 0..MaxCreated
    /\ periodicCount \in 0..12 /\ attacks \in 0..4 /\ deaths \in 0..4
    /\ timersDone \in BOOLEAN /\ fired \subseteq Types
    /\ attackedThisTick \in BOOLEAN
    /\ purgeWasOldest \in BOOLEAN /\ zeroApplyChanged \in BOOLEAN
    /\ lastReplaceLevel \in 0..2 /\ lastReplaceGen \in 0..MaxGen

\* Incremental modifier total equals sum over active buffs (T12).
ModifierEqInv == modifier = ModifierOf(buff, dupIds)

\* Every created instance is active or cleaned up exactly once (T7).
CleanupEqInv == created = cleaned + ActiveCount(buff, dupIds)

\* _buff_list order is exactly the active stacking types, no duplicates.
OrderInv ==
    /\ Len(order) = Cardinality({t \in Types : buff[t].active})
    /\ \A i \in 1..Len(order) : buff[order[i]].active
    /\ \A i, j \in 1..Len(order) : i /= j => order[i] /= order[j]

\* Timed buffs have 1..original remaining; permanent have -1 (T4).
RemainingInv ==
    \A t \in Types : buff[t].active =>
        \/ (buff[t].remaining = -1 /\ buff[t].original = -1)
        \/ (1 <= buff[t].remaining /\ buff[t].remaining <= buff[t].original)

\* Aura effects and duplicates are never purgable (T6/T9/T11).
PurgableInv ==
    /\ buff["aura"].active => ~buff["aura"].purgable
    /\ \A t \in NormalTypes :
         buff[t].active /\ buff[t].original = -1 => ~buff[t].purgable

\* A buff recorded as cast by the slot tower belongs to the current
\* generation: replacement/sell removed the old generation's buffs (T2).
SlotCasterInv ==
    \A t \in Types :
        buff[t].active /\ buff[t].caster = "slot" =>
            towerTier > 0 /\ buff[t].gen = towerGen

\* Tower presence and its triggers buff agree (T2). Items, buff
\* groups, and buffs on the tower itself are not modeled (T2).
TowerStateInv ==
    /\ triggers = (towerTier > 0)
    /\ towerTier = 0 => towerFamily = 0 /\ towerLevel = 0
    /\ towerTier > 0 => towerFamily \in 1..2 /\ towerLevel \in 1..2

\* Level is inherited across replacement, never reset by it (T2).
InheritanceInv ==
    towerTier > 0 /\ towerGen = lastReplaceGen /\ lastReplaceGen > 0 =>
        towerLevel >= lastReplaceLevel

\* Dead creep carries no buffs; map never points at a dead instance.
TargetInv ==
    /\ ~targetAlive => ActiveCount(buff, dupIds) = 0 /\ order = <<>>
    /\ dupMap /= 0 => dupMap \in dupIds

\* Expiry happens in the Timers phase, before towers act (T1/T7):
\* in the Towers phase timers are done and no timed buff is at 0.
PhaseInv ==
    /\ phase \in {"Creeps", "Projectiles", "Towers"} => timersDone
    /\ phase = "Towers" =>
         \A t \in Types : buff[t].active => buff[t].remaining /= 0

\* ---- Textbook expectations the code does not meet (findings) ----

\* T9: after an aura ticks with the creep out of range, its effect is gone.
AuraInRangeInv ==
    \A a \in Auras :
        a \in auraOutTicked =>
            ~(buff["aura"].active /\ buff["aura"].caster = a)

\* T8: purge removes the most recent purgable buff, per the comment.
PurgeMostRecentInv == ~purgeWasOldest

\* T11: get_buff_of_type finds an instance whenever one is active.
DupMapCompleteInv == dupIds /= {} => dupMap /= 0

\* T5: a zero-duration application changes nothing.
NoZeroApplyEffectInv == ~zeroApplyChanged

\* ---- Action properties ----

PhaseMonotonicProp ==
    [][tick' = tick => PhaseRank[phase'] >= PhaseRank[phase]]_vars

TickMonotonicProp == [][tick' >= tick]_vars

LifecycleMonotonicProp ==
    [][created' >= created /\ cleaned' >= cleaned]_vars

=============================================================================
