extends RefCounted
## Consent and buffering for the synthetic pilot. All calls run on Godot's main thread.

const MockTransport = preload("res://mock_transport.gd")
const DIAGNOSTICS := "diagnostics"
const GAMEPLAY := "gameplay"
const POLICY_VERSION := 1
const MAX_PENDING := 8
const MAX_COUNTER := 1_000_000
const HEALTH_COUNTERS := ["slow_frames", "retry_count"]
const GAMEPLAY_FIXTURES := ["synthetic_solo_win", "synthetic_solo_loss"]


class CategoryState:
	var granted := false
	var epoch := 0
	var pending: Array[Dictionary] = []
	var request_id := 0
	var in_flight := false


var _states := {DIAGNOSTICS: CategoryState.new(), GAMEPLAY: CategoryState.new()}
var _storage_prefix: String
var _transport: MockTransport
var _capture_solo := false


func _init(
	storage_prefix := "user://telemetry_consent_",
	transport: MockTransport = null,
) -> void:
	_storage_prefix = storage_prefix
	_transport = transport if transport != null else MockTransport.new()
	for category: String in _states:
		var config := ConfigFile.new()
		if config.load(_path(category)) == OK:
			var version: Variant = config.get_value("consent", "policy_version", 0)
			var granted: Variant = config.get_value("consent", "granted", false)
			_states[category].granted = (
				typeof(version) == TYPE_INT and version == POLICY_VERSION
				and typeof(granted) == TYPE_BOOL and granted
			)


func is_granted(category: String) -> bool:
	var state: CategoryState = _states.get(category)
	return state != null and state.granted


func set_grant(category: String, enabled: bool) -> Error:
	var state: CategoryState = _states.get(category)
	if state == null:
		return ERR_INVALID_PARAMETER
	if not enabled:
		if state.granted:
			state.granted = false
			state.epoch += 1
			_discard(category, state)
		if category == GAMEPLAY:
			_capture_solo = false
		# Removing the grant makes a missing file behave like a new profile.
		var path := _path(category)
		if not FileAccess.file_exists(path) or _remove_grant(path) == OK:
			return OK
		# A writable file can live in a directory that forbids deletion.
		var denial := ConfigFile.new()
		denial.set_value("consent", "policy_version", POLICY_VERSION)
		denial.set_value("consent", "granted", false)
		return denial.save(path)
	if state.granted:
		return OK
	var config := ConfigFile.new()
	config.set_value("consent", "policy_version", POLICY_VERSION)
	config.set_value("consent", "granted", true)
	var temp_path := _path(category) + ".tmp"
	var result := config.save(temp_path)
	if result == OK:
		result = DirAccess.rename_absolute(temp_path, _path(category))
	if result == OK:
		state.granted = true
	elif FileAccess.file_exists(temp_path):
		DirAccess.remove_absolute(temp_path)
	return result


func start_match(solo: bool) -> void:
	var state: CategoryState = _states[GAMEPLAY]
	_discard(GAMEPLAY, state)
	_capture_solo = solo and state.granted


func end_match() -> void:
	_capture_solo = false


func capture_fixture(fixture: String) -> bool:
	if not _capture_solo or fixture not in GAMEPLAY_FIXTURES:
		return false
	return _enqueue(GAMEPLAY, {"fixture": fixture})


func capture_health(counters: Dictionary) -> bool:
	if not is_granted(DIAGNOSTICS):
		return false
	var payload := {}
	for key: String in HEALTH_COUNTERS:
		var value: Variant = counters.get(key)
		if typeof(value) == TYPE_INT and value >= 0 and value <= MAX_COUNTER:
			payload[key] = value
	if payload.is_empty():
		return false
	return _enqueue(DIAGNOSTICS, payload)


func flush(category: String) -> bool:
	var state: CategoryState = _states.get(category)
	if state == null or not state.granted or state.in_flight or state.pending.is_empty():
		return false
	var payload: Dictionary = state.pending.pop_front()
	state.request_id += 1
	state.in_flight = true
	_transport.submit(
		category, _complete.bind(category, state.epoch, state.request_id, payload)
	)
	return true


func _complete(category: String, epoch: int, request_id: int, payload: Dictionary) -> void:
	var state: CategoryState = _states[category]
	if not state.granted or state.epoch != epoch or state.request_id != request_id:
		return
	if state.in_flight:
		state.in_flight = false
		_transport.record(category, payload)


func _enqueue(category: String, payload: Dictionary) -> bool:
	var state: CategoryState = _states[category]
	if not state.granted or state.pending.size() >= MAX_PENDING:
		return false
	state.pending.append(payload)
	return true


func _discard(category: String, state: CategoryState) -> void:
	state.pending.clear()
	state.in_flight = false
	state.request_id += 1
	_transport.cancel(category)


func _remove_grant(path: String) -> Error:
	return DirAccess.remove_absolute(path)


func _path(category: String) -> String:
	return _storage_prefix + category + ".cfg"
