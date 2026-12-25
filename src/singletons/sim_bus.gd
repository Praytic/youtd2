extends Node

# Global bus for simulation facts. Emitters announce what
# already happened, in past tense, at the point where it
# happened. Subscribers observe. This bus is separate
# from EventBus, which carries UI requests.
#
# NOTE: subscribers are observation only. A subscriber
# must never change simulation state, never use the
# simulation random generator and never call back into
# the simulation, because peers running different
# subscribers would desync.
#
# NOTE: a signal belongs here only if it names a point
# where simulation state changes hands, with payloads
# constant in space: ids, tick numbers, counts. Action
# dictionaries and object graphs are never payloads.

# Host put a received action into the in-progress
# timeslot. slot_length counts this action.
signal action_appended(tick: int, player_id: int, action_type: int, slot_length: int)
# Host dropped a received action because the host was
# not running. slot_length is the unchanged in-progress
# timeslot length. host_state is the GameHost.HostState
# value.
signal action_dropped(tick: int, player_id: int, action_type: int, slot_length: int, host_state: int)
# Host sealed the in-progress timeslot at a turn tick
# and queued it for every player. player_ids and
# action_types run parallel to the sealed actions in
# slot order, so one index names one action. The host
# builds both arrays only when a subscriber listens.
signal timeslot_sealed(tick: int, action_count: int, player_ids: Array[int], action_types: Array[int])
# Host handed one player every queued timeslot that
# player has not ack'ed yet, as one batch. tick is the
# host tick at sending and batch_ticks are the queued
# slot ticks in rising order. The host builds the
# array only when a subscriber listens, and emits
# before the RPC call so a local receipt follows the
# delivery in one trace.
signal timeslots_delivered(tick: int, player_id: int, batch_ticks: Array[int])
# Client received one batch from the host and buffered
# the slots not older than its current tick. tick is
# the client tick at receipt and player_id is the
# local player, or -1 before one exists. batch_ticks
# are every slot tick in the batch in rising order,
# old ticks included, because the batch replaces the
# ack list as a whole. The client builds the array
# only when a subscriber listens.
signal timeslots_received(tick: int, player_id: int, batch_ticks: Array[int])
# Host received one player's ack of the timeslots
# that player last received and erased them from
# that player's send queue. tick is the host tick at
# receipt and acked_ticks are the acked slot ticks
# in the order the player sent them, repeats
# included, because the ping timer resends the same
# list until a new batch replaces it. The host
# builds the array only when a subscriber listens.
signal timeslots_acked(tick: int, player_id: int, acked_ticks: Array[int])
# Client executed one sealed timeslot at a turn tick:
# every action in the slot ran, in slot order.
# player_ids and action_types run parallel to the
# executed actions, so one index names one action.
# paused is the client pause flag after the slot ran,
# because a chat action in the slot can change it. The
# client builds both arrays only when a subscriber
# listens.
signal tick_executed(tick: int, action_count: int, player_ids: Array[int], action_types: Array[int], paused: bool)
# Client skipped its first simulation update because the
# game is over for all teams. tick is the tick whose
# update was skipped, and it still executed its slot.
# ticks_after_win counts the updates which were left for
# the fireworks, so it is 0 after a loss. Maps to the
# first Lockstep spec ClientTick which is stopped by
# game over.
signal simulation_stopped(tick: int, ticks_after_win: int)
# Client sent its game state checksum for this tick
# to the host, for desync detection. checksum_hex is
# the MD5 checksum as a hex string. No spec action
# covers this yet; the event validates DesyncInv
# against reality. The client builds the hex string
# only when a subscriber listens.
signal checksum_sent(tick: int, checksum_hex: String)
# Host changed between running and waiting for
# lagging players. host_state is the new
# GameHost.HostState value. lagging_player_ids are
# the players the host considers lagging in the new
# state, empty when the host resumes running. The
# host builds the array only when a subscriber
# listens.
signal host_state_changed(tick: int, host_state: int, lagging_player_ids: Array[int])
# An economy action passed its verify step and ran:
# a tower build, upgrade, sell or transform, or an
# element research. action_type is the Action.Type
# value. tower_ids holds the tower the action
# creates or sells first and the tower it replaces
# second, -1 where an action has no such tower.
# balances_before and balances_after hold the player
# gold in centiunits, tomes and food, in that order,
# from before and after the action ran. Producers
# read the balances only when a subscriber listens.
signal economy_action_executed(
	player_id: int,
	action_type: int,
	tower_ids: Array[int],
	balances_before: Array[int],
	balances_after: Array[int],
)
# An economy action failed its verify step and ran
# nothing, so the player balances are unchanged. The
# fields match economy_action_executed, with the one
# balance set the player still holds.
signal economy_action_rejected(
	player_id: int,
	action_type: int,
	tower_ids: Array[int],
	balances: Array[int],
)
# A player balance setter clamped the requested
# value, so the difference between requested and
# clamped is destroyed. balance names the setter:
# "gold_centi" for gold in centiunits, "tomes" for
# knowledge tomes. No spec action covers this yet;
# the event validates the clamp accounting in
# the Economy spec against reality.
signal balance_clamped(player_id: int, balance: String, requested: int, clamped: int)
# A player's wave finished and the wave income was
# paid. income_amounts holds the upkeep and the
# interest on the gold held before the payment, in
# that order. gold_centi holds the player gold in
# centiunits before and after the payment, in that
# order, so the difference is the income the payment
# added, apart from any clamp at the gold cap. Maps
# to the Economy spec WaveIncome action. The two
# arrays keep the payload constant in space and the
# recorder handler within the parameter budget.
signal wave_income_paid(player_id: int, level: int, income_amounts: Array[int], gold_centi: Array[int])
# Team lives changed by an amount: a creep leak, a
# lives grant, or the lives part of a wisdom upgrade.
# lives_before and lives_after are the team lives
# around the change, clamped at zero, and finished is
# the team finished flag after the change, so a leak
# that ends the game reads finished true. Maps to the
# Waves Leak and GrantLives actions and the Economy
# Wisdom lives part. The emission is guarded, so
# zero subscribers cost one float copy and one check.
signal lives_changed(amount: float, lives_before: float, lives_after: float, finished: bool)
# A player's tower stash count for one tower changed:
# a tower was added by a roll or spent by a build or
# a transform. count is the available count after the
# change, so a spend that spends the last tower reads
# count 0. Maps to the stash part of the Economy spec
# Build and Transform actions and to RollTower. The
# stash reads its owner id only when a subscriber
# listens.
signal stash_changed(player_id: int, tower_id: int, count: int)
# A wave start reached one player: the team started
# a wave at this level and handed it to this player.
# source names how the start was triggered: "first"
# for the first wave, "manual" for a player action,
# "timer" for the autospawn timer. dropped is true
# when the player has dropped, so the wave spawner
# never sees the start. Maps to the Waves spec
# StartFirstWave and StartNextWave actions.
signal wave_started(player_id: int, level: int, source: String, dropped: bool)
# A creep spawned for one player's wave and joined
# the wave alive list. creep_index is the index of
# this creep in the wave combination and creep_count
# is the total creep count for the wave, so the last
# creep reads index creep_count - 1. Maps to the
# Waves spec SpawnCreep action. The spawner reads
# its player id only when a subscriber listens.
signal creep_spawned(player_id: int, level: int, creep_index: int, creep_count: int)
# A creep failed to spawn because no scene exists
# for its size and race, so spawning stalls at this
# creep and no further creeps spawn for the wave.
# creep_index and creep_count match creep_spawned.
# Maps to the Waves spec SpawnCreep stall.
signal creep_spawn_failed(player_id: int, level: int, creep_index: int, creep_count: int)
# A creep left a wave alive list because its tree
# exited: it was killed, leaked, or removed.
# alive_count is the wave alive count after the
# removal and wave_state is the Wave.State value
# after the removal, so the removal that finishes
# the wave reads the finished state. Maps to the
# Waves spec RemoveCreep action for registered
# creeps and to the wave finish it can cause.
signal creep_removed(level: int, alive_count: int, wave_state: int)
# A creep reached the portal and leaked: it dealt
# damage_to_portal to the portal and the team lives
# fell to lives_after. level is the creep spawn
# level and player_id is the creep owner. Maps to
# the Waves spec RemoveCreep Leak branch. The creep
# reads the team lives only when a subscriber
# listens.
signal creep_leaked(player_id: int, level: int, damage_to_portal: float, lives_after: float)
# A creep was killed by a unit and the killer was
# granted bounty gold for it. level is the creep
# spawn level, player_id is the creep owner and
# lives_after is the team lives at the kill, which
# a kill does not change. Maps to the Waves spec
# RemoveCreep Kill branch. The killed unit computes
# the bounty only when a subscriber listens.
signal creep_killed(player_id: int, level: int, bounty: int, lives_after: float)
# The team won the game: the last wave finished for
# every player. level is the team level and lives are
# the team lives at the win, and finished is the team
# finished flag from before the win, so a win that
# follows a loss reads finished true. Maps to the
# Waves spec win branch and would catch a win that
# follows a loss in a real trace.
signal game_won(level: int, lives: float, finished: bool)
# The team lost the game: the team lives reached
# zero. The fields match game_won, with finished from
# before the loss, so a loss that follows a win reads
# finished true. Maps to the Waves spec lose branch.
signal game_lost(level: int, lives: float, finished: bool)
# A creep was created outside the wave spawner by a
# gravid, broody or necromancer creep, so it never
# joins a wave alive list. kind names the creating
# special: "gravid", "broody" or "necromancer".
# level is the adult creep spawn level and player_id
# is the creep owner. Maps to the Waves spec
# RemoveCreep spawnChild branch and the unregistered
# alive count it raises. The creator reads its
# player id only when a subscriber listens.
signal child_creep_created(player_id: int, level: int, kind: String)
# A buff application reached its stacking decision
# in BuffType._apply_internal. values holds the new
# buff level and its time, in that order, so the
# payload stays within the parameter budget. result
# names the outcome: created for a new buff, upgraded
# or refreshed when the active buff took the new
# buff in, discarded when the active buff kept
# priority, replaced when a higher tier buff from
# the same family removed the active buff and a new
# buff was created, and invalid when the new buff
# was freed without being applied because the target
# was inactive or the time was not valid. Maps to
# the Towers spec ApplyBuff and AuraTick branches
# and distinguishes the stacking outcomes. The producer
# reads the unit ids and the active buff only when
# a subscriber listens.
signal buff_applied(caster_uid: int, target_uid: int, buff_type_name: String, values: Array, result: String)
# A buff removal reached Buff.remove_buff. cause
# names the call site that asked for the removal:
# "expire" for the buff timer, "purge", "aura",
# "death", "target_tree_exit", "caster_tree_exit"
# or "buff_type_tree_exit" for the three tree exit
# handlers, "stacking" for the higher tier replace
# in BuffType, and "direct" for every other caller.
# cleanup_done is the buff cleanup flag from before
# the removal, so a repeated removal reads true and
# changes nothing. Maps to the Towers spec removal
# actions. The producer reads the unit ids only
# when a subscriber listens.
signal buff_removed(buff_type_name: String, target_uid: int, caster_uid: int, cause: String, cleanup_done: bool)
# A purge picked one buff from a unit buff list.
# friendly is the side the purge asked for.
# buff_count is the buff list length and
# selected_index is the picked buff position in
# that list, both read before the buff is removed,
# so the index shows which matching buff the purge
# took when several matched. A purge that matches
# no buff emits nothing. Maps to the Towers spec
# Purge action. The producer reads the index and
# the buff type name only when a subscriber listens.
signal buff_purge_selected(
	target_uid: int,
	friendly: bool,
	buff_count: int,
	selected_index: int,
	buff_type_name: String,
)
# An aura timer tick decided on one unit in range.
# takeover_kind names the decision: "create" when
# no buff of the aura type was active and a new one
# was applied, "tier" when a lower tier buff from
# the same family was removed and a new one was
# applied in its place, "level" when the active
# buff level was raised to this aura level and its
# giver was changed to this caster, and "none"
# when the active buff was left as it was.
# target_appended says whether this tick appended
# the unit to the aura target list, which only the
# create and tier branches do, so a level takeover
# reads false even though the tick changed the
# giver, without appending the unit.
# The caster emits nothing when the aura skips it.
# Maps to the Towers spec AuraTick action and would
# catch an untracked takeover in a real trace. The
# producer reads the unit ids only when a subscriber
# listens.
signal aura_target_resolved(
	caster_uid: int,
	target_uid: int,
	buff_type_name: String,
	takeover_kind: String,
	target_appended: bool,
)
# An aura timer tick finished. aura_values holds
# the aura level, tower tier and tower family, in
# that order, with tier and family reading -1 when
# the aura effect is not owned by a tower. counts
# holds the in-range count as the range check
# returned it, before the caster skip, and the
# aura target list size at tick entry and after
# the tick, so the entry size still counts targets
# the tick then drops as invalid or out of range.
# The per-target decisions of the same tick arrive
# as aura_target_resolved events before this one.
# Maps to the Towers spec AuraTick action. The
# producer reads the ids and values only when a
# subscriber listens.
signal aura_tick_completed(caster_uid: int, buff_type_name: String, aura_values: Array, counts: Array)
# A tower build, upgrade, transform or sell passed
# its verify step and ran. This is the identity part
# of the action; economy_action_executed carries the
# balances for the same action. tower_identity holds
# the tower uid, tower id, tier, family and tower
# level, in that order. For a build, upgrade or
# transform it names the new tower after the action
# ran. For a sell it names the sold tower as it was
# right after verify passed, before its items drop
# and it leaves the game, and the event still arrives
# after the removal. preceding_uid is the tower an
# upgrade or transform replaced, and -1 for a build
# or a sell, where no tower is replaced. A failed
# verify emits nothing here; the rejected economy
# event covers it. Maps to the Towers spec Build,
# ReplaceTower and Sell actions. Producers read the
# identity only when a subscriber listens.
signal tower_lifecycle_action_executed(player_id: int, action_type: int, tower_identity: Array[int], preceding_uid: int)
# A buff was added to a unit in
# Unit._add_buff_internal, after the map entry, the
# list entry and the modifier were all applied.
# buff_list_size and buff_map_size are the sizes
# after the add. The map holds one entry per buff
# type name while the list holds every buff, so
# when stacking behavior is disabled a second buff
# of a type already present grows the list but not
# the map, and the map entry points at the newer
# buff. Maps to the Towers spec duplicate buff
# accounting and would expose that shared map entry
# in a real trace. The producer reads the unit id
# and the sizes only when a subscriber listens.
signal unit_buff_added(target_uid: int, buff_type_name: String, buff_list_size: int, buff_map_size: int)
# A buff was removed from a unit in
# Unit._remove_buff_internal, after the modifier
# was reversed and the map and list entries were
# erased. buff_list_size and buff_map_size are the
# sizes after the removal. The map entry is erased
# by buff type name, so removing one of two buffs
# of the same type drops the shared entry while
# the other buff stays in the list, and the sizes
# then disagree. Maps to the Towers spec duplicate
# buff accounting and would expose that lost map
# entry in a real trace. The producer reads the
# unit id and the sizes only when a subscriber
# listens.
signal unit_buff_removed(target_uid: int, buff_type_name: String, buff_list_size: int, buff_map_size: int)
# Host compared every undropped player checksum for
# this tick against the authority checksum, after all
# of them arrived. mismatch_found says whether any
# checksum differed. desynced_player_ids names the
# players whose checksum differed, in player list
# order. It stays empty when every checksum matched,
# and also when no subscriber listens, because the
# host builds it only then. indicator_player_id is
# the authority player when this check shows the HUD
# desync indicator on the host client, and -1 when
# it shows none. The indicator is latched, so only
# the first detected mismatch shows it and a later
# mismatch reads -1 here. No client other than the
# host shows it. The event arrives after the outcome
# is decided and before any desync notification goes
# out. Maps to the Consistency spec ChecksumCheck
# action.
signal checksums_verified(tick: int, mismatch_found: bool, desynced_player_ids: Array[int], indicator_player_id: int)
# A client received the host desync notification for
# this tick. player_id is the local player of the
# receiving client, and -1 when that player is not
# known. The host sends the notification only on the
# first detected mismatch, to every undropped player.
# The receiving client only logs it and sends back
# its stored checksum data. It shows no HUD
# indicator, so a trace keeps the indicator on the
# host client alone. Maps to the notified clients of
# the Consistency spec ChecksumCheck action. The
# producer reads the local player only when a
# subscriber listens.
signal desync_notification_received(tick: int, player_id: int)
# The local team emitted its game_win or game_lose
# signal on this client, and every handler of that
# signal has run. outcome is "won" or "lost" and
# player_id is the local player, or -1 when that
# player is not known. team_id names the local team,
# because the game_won and game_lost entry events
# carry no team and fire for every team this client
# simulates. This event fires for the local team
# alone, so it is the outcome the local player
# observed. It arrives right after that signal,
# before the win effects and before the per-player
# lose signals. finished is the team finished
# flag at that point: a loss always
# sets it, and a win sets it outside neverending
# mode. neverending names that mode, where a win
# leaves finished false and play continues, so a
# later loss in the same game reads as a second
# event here. Maps to the Consistency spec EndWin
# and EndLose actions and the observed outcome
# snapshots. The producer reads the local player
# only when a subscriber listens.
signal local_game_outcome_observed(player_id: int, team_id: int, outcome: String, finished: bool, neverending: bool)
# A client received the lagging player list the host
# sent it and put that list on its HUD. tick is the
# client tick at receipt and player_id is the local
# player, or -1 when that player is not known.
# lagging_player_names holds the names exactly as the
# host sent them, in list order, because the host
# sends names and no ids. An empty list clears the
# indicator. The host broadcasts the list when a
# wait starts, sends it again on every alive check
# while the wait lasts, and broadcasts the current
# list when the wait ends. After a drop it clears the
# list peer by peer, for the players on its undropped
# list when the drop started, so clients need not all
# read the same list at the same moment. Maps to the
# Consistency spec BroadcastLagging action and its
# per-client lagging view. The producer builds the
# typed name array and reads the local player only
# when a subscriber listens.
signal lagging_players_received(tick: int, player_id: int, lagging_player_names: Array[String])

# Ordinary creep regeneration special applied its flat
# health regeneration modifier. The amount depends on
# overall health and the actual size, including challenge
# sizes. Both bonus values are observed from the unit.
# Xtreme regeneration uses a different ratio table and
# does not emit this event.
signal creep_regeneration_applied(target_uid: int, creep_size: int, overall_health: float, bonus_before: float, bonus_after: float)

const TRACE_RECORDER_SCRIPT: Script = preload("res://src/singletons/trace_recorder.gd")


# The trace recorder is the first subscriber. It is
# connected only when trace logging is on, so a normal
# game runs with no subscribers and emissions cost one
# signal dispatch with no connections. Set the gate in
# override.cfg to collect a trace:
#
#     [application]
#     config/trace_logging=true
func _ready() -> void:
	if ProjectSettings.get_setting("application/config/trace_logging", false):
		var trace_recorder: Node = TRACE_RECORDER_SCRIPT.new()
		add_child(trace_recorder)
