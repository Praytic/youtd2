extends Node

# Trace recorder subscriber for SimBus. Writes one line
# per simulation event to user://sim_trace.log, for
# checking the game against the formal specification of
# the lockstep core. Each line names the event and the
# constant-space values the event carries.
#
# NOTE: this node exists only when trace logging is on.
# SimBus creates it in that case and never otherwise, so
# it is not an autoload and a normal game never loads
# the file it writes to.

var _file: FileAccess


func _ready() -> void:
	_file = FileAccess.open("user://sim_trace.log", FileAccess.WRITE)
	SimBus.action_appended.connect(_on_action_appended)
	SimBus.action_dropped.connect(_on_action_dropped)
	SimBus.timeslot_sealed.connect(_on_timeslot_sealed)
	SimBus.timeslots_delivered.connect(_on_timeslots_delivered)
	SimBus.timeslots_received.connect(_on_timeslots_received)
	SimBus.timeslots_acked.connect(_on_timeslots_acked)
	SimBus.tick_executed.connect(_on_tick_executed)
	SimBus.simulation_stopped.connect(_on_simulation_stopped)
	SimBus.checksum_sent.connect(_on_checksum_sent)
	SimBus.host_state_changed.connect(_on_host_state_changed)
	SimBus.economy_action_executed.connect(_on_economy_action_executed)
	SimBus.economy_action_rejected.connect(_on_economy_action_rejected)
	SimBus.balance_clamped.connect(_on_balance_clamped)
	SimBus.wave_income_paid.connect(_on_wave_income_paid)
	SimBus.lives_changed.connect(_on_lives_changed)
	SimBus.stash_changed.connect(_on_stash_changed)
	SimBus.wave_started.connect(_on_wave_started)
	SimBus.creep_spawned.connect(_on_creep_spawned)
	SimBus.creep_spawn_failed.connect(_on_creep_spawn_failed)
	SimBus.creep_removed.connect(_on_creep_removed)
	SimBus.creep_leaked.connect(_on_creep_leaked)
	SimBus.creep_killed.connect(_on_creep_killed)
	SimBus.game_won.connect(_on_game_won)
	SimBus.game_lost.connect(_on_game_lost)
	SimBus.child_creep_created.connect(_on_child_creep_created)
	SimBus.buff_applied.connect(_on_buff_applied)
	SimBus.buff_removed.connect(_on_buff_removed)
	SimBus.buff_purge_selected.connect(_on_buff_purge_selected)
	SimBus.aura_target_resolved.connect(_on_aura_target_resolved)
	SimBus.aura_tick_completed.connect(_on_aura_tick_completed)
	SimBus.tower_lifecycle_action_executed.connect(_on_tower_lifecycle_action_executed)
	SimBus.unit_buff_added.connect(_on_unit_buff_added)
	SimBus.unit_buff_removed.connect(_on_unit_buff_removed)
	SimBus.checksums_verified.connect(_on_checksums_verified)
	SimBus.desync_notification_received.connect(_on_desync_notification_received)
	SimBus.local_game_outcome_observed.connect(_on_local_game_outcome_observed)
	SimBus.lagging_players_received.connect(_on_lagging_players_received)
	SimBus.void_drake_exp_drained.connect(_on_void_drake_exp_drained)


func _on_action_appended(tick: int, player_id: int, action_type: int, slot_length: int) -> void:
	var line_format: String = "action_appended tick=%d player_id=%d action_type=%d slot_length=%d"
	_write_line(line_format % [tick, player_id, action_type, slot_length])


func _on_action_dropped(tick: int, player_id: int, action_type: int, slot_length: int, host_state: int) -> void:
	var line_format: String = "action_dropped tick=%d player_id=%d action_type=%d slot_length=%d host_state=%d"
	_write_line(line_format % [tick, player_id, action_type, slot_length, host_state])


func _on_timeslot_sealed(tick: int, action_count: int, player_ids: Array[int], action_types: Array[int]) -> void:
	var action_list: PackedStringArray = []

	for index in range(action_count):
		action_list.append("%d:%d:%d" % [index, player_ids[index], action_types[index]])

	var line_format: String = "timeslot_sealed tick=%d action_count=%d actions=%s"
	_write_line(line_format % [tick, action_count, ",".join(action_list)])


func _on_timeslots_delivered(tick: int, player_id: int, batch_ticks: Array[int]) -> void:
	_write_line(_format_batch_line("timeslots_delivered", tick, player_id, batch_ticks))


func _on_timeslots_received(tick: int, player_id: int, batch_ticks: Array[int]) -> void:
	_write_line(_format_batch_line("timeslots_received", tick, player_id, batch_ticks))


func _on_tick_executed(
	tick: int,
	action_count: int,
	player_ids: Array[int],
	action_types: Array[int],
	paused: bool,
) -> void:
	var action_list: PackedStringArray = []

	for index in range(action_count):
		action_list.append("%d:%d:%d" % [index, player_ids[index], action_types[index]])

	var line_format: String = "tick_executed tick=%d action_count=%d actions=%s paused=%s"
	_write_line(line_format % [tick, action_count, ",".join(action_list), str(paused)])


func _on_simulation_stopped(tick: int, ticks_after_win: int) -> void:
	var line_format: String = "simulation_stopped tick=%d ticks_after_win=%d"
	_write_line(line_format % [tick, ticks_after_win])


func _on_checksum_sent(tick: int, checksum_hex: String) -> void:
	var line_format: String = "checksum_sent tick=%d checksum=%s"
	_write_line(line_format % [tick, checksum_hex])


func _on_host_state_changed(tick: int, host_state: int, lagging_player_ids: Array[int]) -> void:
	var id_list: PackedStringArray = []

	for lagging_player_id in lagging_player_ids:
		id_list.append(str(lagging_player_id))

	var line_format: String = "host_state_changed tick=%d host_state=%d lagging_count=%d lagging_player_ids=%s"
	_write_line(line_format % [tick, host_state, lagging_player_ids.size(), ",".join(id_list)])


func _on_economy_action_executed(
	player_id: int,
	action_type: int,
	tower_ids: Array[int],
	balances_before: Array[int],
	balances_after: Array[int],
) -> void:
	var line_format: String = "economy_action_executed player_id=%d action_type=%d tower_id=%d prev_tower_id=%d "
	line_format += "gold_centi=%d->%d tomes=%d->%d food=%d->%d"
	var line_values: Array = [
		player_id,
		action_type,
		tower_ids[0],
		tower_ids[1],
		balances_before[0],
		balances_after[0],
		balances_before[1],
		balances_after[1],
		balances_before[2],
		balances_after[2],
	]
	_write_line(line_format % line_values)


func _on_economy_action_rejected(
	player_id: int,
	action_type: int,
	tower_ids: Array[int],
	balances: Array[int],
) -> void:
	var line_format: String = "economy_action_rejected player_id=%d action_type=%d tower_id=%d prev_tower_id=%d "
	line_format += "gold_centi=%d tomes=%d food=%d"
	var line_values: Array = [player_id, action_type, tower_ids[0], tower_ids[1], balances[0], balances[1], balances[2]]
	_write_line(line_format % line_values)


func _on_balance_clamped(player_id: int, balance: String, requested: int, clamped: int) -> void:
	var line_format: String = "balance_clamped player_id=%d balance=%s requested=%d clamped=%d"
	_write_line(line_format % [player_id, balance, requested, clamped])


func _on_wave_income_paid(player_id: int, level: int, income_amounts: Array[int], gold_centi: Array[int]) -> void:
	var line_format: String = "wave_income_paid player_id=%d level=%d upkeep=%d interest=%d gold_centi=%d->%d"
	_write_line(line_format % [player_id, level, income_amounts[0], income_amounts[1], gold_centi[0], gold_centi[1]])


func _on_stash_changed(player_id: int, tower_id: int, count: int) -> void:
	var line_format: String = "stash_changed player_id=%d tower_id=%d count=%d"
	_write_line(line_format % [player_id, tower_id, count])


func _on_creep_spawned(player_id: int, level: int, creep_index: int, creep_count: int) -> void:
	var line_format: String = "creep_spawned player_id=%d level=%d creep_index=%d creep_count=%d"
	_write_line(line_format % [player_id, level, creep_index, creep_count])


func _on_creep_spawn_failed(player_id: int, level: int, creep_index: int, creep_count: int) -> void:
	var line_format: String = "creep_spawn_failed player_id=%d level=%d creep_index=%d creep_count=%d"
	_write_line(line_format % [player_id, level, creep_index, creep_count])


func _on_creep_removed(level: int, alive_count: int, wave_state: int) -> void:
	var line_format: String = "creep_removed level=%d alive_count=%d wave_state=%d"
	_write_line(line_format % [level, alive_count, wave_state])


func _on_creep_leaked(player_id: int, level: int, damage_to_portal: float, lives_after: float) -> void:
	var line_format: String = "creep_leaked player_id=%d level=%d damage_to_portal=%s lives_after=%s"
	_write_line(line_format % [player_id, level, str(damage_to_portal), str(lives_after)])


func _on_creep_killed(player_id: int, level: int, bounty: int, lives_after: float) -> void:
	var line_format: String = "creep_killed player_id=%d level=%d bounty=%d lives_after=%s"
	_write_line(line_format % [player_id, level, bounty, str(lives_after)])


func _on_game_won(level: int, lives: float, finished: bool) -> void:
	var line_format: String = "game_won level=%d lives=%s finished_before=%s"
	_write_line(line_format % [level, str(lives), str(finished)])


func _on_game_lost(level: int, lives: float, finished: bool) -> void:
	var line_format: String = "game_lost level=%d lives=%s finished_before=%s"
	_write_line(line_format % [level, str(lives), str(finished)])


func _on_buff_applied(caster_uid: int, target_uid: int, buff_type_name: String, values: Array, result: String) -> void:
	var line_format: String = "buff_applied caster_uid=%d target_uid=%d buff_type=%s level=%d time=%s result=%s"
	_write_line(line_format % [caster_uid, target_uid, buff_type_name, values[0], str(values[1]), result])


func _on_buff_removed(
	buff_type_name: String,
	target_uid: int,
	caster_uid: int,
	cause: String,
	cleanup_done: bool,
) -> void:
	var line_format: String = "buff_removed buff_type=%s target_uid=%d caster_uid=%d cause=%s cleanup_done_before=%s"
	_write_line(line_format % [buff_type_name, target_uid, caster_uid, cause, str(cleanup_done)])


func _on_buff_purge_selected(
	target_uid: int,
	friendly: bool,
	buff_count: int,
	selected_index: int,
	buff_type_name: String,
) -> void:
	var line_format: String = "buff_purge_selected target_uid=%d friendly=%s buff_count=%d "
	line_format += "selected_index=%d buff_type=%s"
	_write_line(line_format % [target_uid, str(friendly), buff_count, selected_index, buff_type_name])


func _on_aura_target_resolved(
	caster_uid: int,
	target_uid: int,
	buff_type_name: String,
	takeover_kind: String,
	target_appended: bool,
) -> void:
	var line_format: String = "aura_target_resolved caster_uid=%d target_uid=%d buff_type=%s "
	line_format += "takeover_kind=%s target_appended=%s"
	_write_line(line_format % [caster_uid, target_uid, buff_type_name, takeover_kind, str(target_appended)])


func _on_aura_tick_completed(caster_uid: int, buff_type_name: String, aura_values: Array, counts: Array) -> void:
	var line_format: String = "aura_tick_completed caster_uid=%d buff_type=%s level=%d tier=%d "
	line_format += "family=%d in_range_count=%d target_count=%d->%d"
	var fields: Array = [caster_uid, buff_type_name, aura_values[0], aura_values[1], aura_values[2]]
	fields.append_array(counts)
	_write_line(line_format % fields)


func _on_tower_lifecycle_action_executed(
	player_id: int,
	action_type: int,
	tower_identity: Array[int],
	preceding_uid: int,
) -> void:
	var line_format: String = "tower_lifecycle_action_executed player_id=%d action_type=%d tower_uid=%d "
	line_format += "tower_id=%d tier=%d family=%d level=%d preceding_uid=%d"
	var fields: Array = [player_id, action_type]
	fields.append_array(tower_identity)
	fields.append(preceding_uid)
	_write_line(line_format % fields)


func _on_unit_buff_added(target_uid: int, buff_type_name: String, buff_list_size: int, buff_map_size: int) -> void:
	var line_format: String = "unit_buff_added target_uid=%d buff_type=%s buff_list_size=%d buff_map_size=%d"
	_write_line(line_format % [target_uid, buff_type_name, buff_list_size, buff_map_size])


func _on_unit_buff_removed(target_uid: int, buff_type_name: String, buff_list_size: int, buff_map_size: int) -> void:
	var line_format: String = "unit_buff_removed target_uid=%d buff_type=%s buff_list_size=%d buff_map_size=%d"
	_write_line(line_format % [target_uid, buff_type_name, buff_list_size, buff_map_size])


func _on_checksums_verified(
	tick: int,
	mismatch_found: bool,
	desynced_player_ids: Array[int],
	indicator_player_id: int,
) -> void:
	var id_list: PackedStringArray = []

	for desynced_player_id in desynced_player_ids:
		id_list.append(str(desynced_player_id))

	var line_format: String = "checksums_verified tick=%d mismatch_found=%s desynced_count=%d "
	line_format += "desynced_player_ids=%s indicator_player_id=%d"
	var line_values: Array = [
		tick, str(mismatch_found), desynced_player_ids.size(), ",".join(id_list), indicator_player_id,
	]
	_write_line(line_format % line_values)


func _on_desync_notification_received(tick: int, player_id: int) -> void:
	_write_line("desync_notification_received tick=%d player_id=%d" % [tick, player_id])


func _on_local_game_outcome_observed(
	player_id: int,
	team_id: int,
	outcome: String,
	finished: bool,
	neverending: bool,
) -> void:
	var line_format: String = "local_game_outcome_observed player_id=%d team_id=%d outcome=%s "
	line_format += "finished=%s neverending=%s"
	_write_line(line_format % [player_id, team_id, outcome, str(finished), str(neverending)])


# NOTE: player names can hold spaces and commas, so
# each name is URI encoded and one trace line still
# reads as plain fields.
func _on_lagging_players_received(tick: int, player_id: int, lagging_player_names: Array[String]) -> void:
	var name_list: PackedStringArray = []

	for lagging_player_name in lagging_player_names:
		name_list.append(lagging_player_name.uri_encode())

	var line_format: String = "lagging_players_received tick=%d player_id=%d lagging_count=%d "
	line_format += "lagging_player_names=%s"
	_write_line(line_format % [tick, player_id, lagging_player_names.size(), ",".join(name_list)])


func _on_child_creep_created(player_id: int, level: int, kind: String) -> void:
	var line_format: String = "child_creep_created player_id=%d level=%d kind=%s"
	_write_line(line_format % [player_id, level, kind])


func _on_wave_started(player_id: int, level: int, source: String, dropped: bool) -> void:
	var line_format: String = "wave_started player_id=%d level=%d source=%s dropped=%s"
	_write_line(line_format % [player_id, level, source, str(dropped)])


func _on_lives_changed(amount: float, lives_before: float, lives_after: float, finished: bool) -> void:
	var line_format: String = "lives_changed amount=%s lives=%s->%s finished=%s"
	_write_line(line_format % [str(amount), str(lives_before), str(lives_after), str(finished)])


func _format_batch_line(event_name: String, tick: int, player_id: int, batch_ticks: Array[int]) -> String:
	var tick_list: PackedStringArray = []

	for batch_tick in batch_ticks:
		tick_list.append(str(batch_tick))

	var line_format: String = "%s tick=%d player_id=%d batch_count=%d batch_ticks=%s"
	return line_format % [event_name, tick, player_id, batch_ticks.size(), ",".join(tick_list)]


func _on_timeslots_acked(tick: int, player_id: int, acked_ticks: Array[int]) -> void:
	var tick_list: PackedStringArray = []

	for acked_tick in acked_ticks:
		tick_list.append(str(acked_tick))

	var line_format: String = "timeslots_acked tick=%d player_id=%d acked_count=%d acked_ticks=%s"
	_write_line(line_format % [tick, player_id, acked_ticks.size(), ",".join(tick_list)])


func _on_void_drake_exp_drained(
	tower_uid: int,
	tier: int,
	level_before: int,
	floor_exp: int,
	exp_before: int,
	exp_after: int,
	level_after: int,
) -> void:
	var line_format: String = "void_drake_exp_drained tower_uid=%d tier=%d level_before=%d floor_exp=%d exp_before=%d exp_after=%d level_after=%d"
	_write_line(line_format % [tower_uid, tier, level_before, floor_exp, exp_before, exp_after, level_after])


func _write_line(line: String) -> void:
	if _file != null:
		_file.store_line(line)
		_file.flush()
