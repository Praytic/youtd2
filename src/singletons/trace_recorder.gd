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
	SimBus.checksum_sent.connect(_on_checksum_sent)
	SimBus.host_state_changed.connect(_on_host_state_changed)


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


func _on_checksum_sent(tick: int, checksum_hex: String) -> void:
	var line_format: String = "checksum_sent tick=%d checksum=%s"
	_write_line(line_format % [tick, checksum_hex])


func _on_host_state_changed(tick: int, host_state: int, lagging_player_ids: Array[int]) -> void:
	var id_list: PackedStringArray = []

	for lagging_player_id in lagging_player_ids:
		id_list.append(str(lagging_player_id))

	var line_format: String = "host_state_changed tick=%d host_state=%d lagging_count=%d lagging_player_ids=%s"
	_write_line(line_format % [tick, host_state, lagging_player_ids.size(), ",".join(id_list)])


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


func _write_line(line: String) -> void:
	if _file != null:
		_file.store_line(line)
		_file.flush()
