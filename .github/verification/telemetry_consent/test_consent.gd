extends SceneTree

const Consent = preload("res://consent.gd")
const MockTransport = preload("res://mock_transport.gd")
const Settings = preload("res://settings.tscn")
const DIAGNOSTICS := Consent.DIAGNOSTICS
const GAMEPLAY := Consent.GAMEPLAY
const FIXTURE := "synthetic_solo_win"

class DeniedRemoval extends Consent:
	func _remove_grant(_path: String) -> Error:
		return ERR_FILE_CANT_WRITE


class FailedWithdrawal extends Consent:
	func set_grant(category: String, enabled: bool) -> Error:
		var result := super.set_grant(category, enabled)
		return result if enabled else ERR_FILE_CANT_WRITE


var _failures := 0


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	_test_storage()
	_test_settings()
	_test_eligibility()
	_test_withdrawal()
	_test_payloads_and_bounds()
	print("Telemetry consent scenarios complete")
	quit(0 if _failures == 0 else 1)


func _test_storage() -> void:
	var prefix := "user://storage_"
	var consent := Consent.new(prefix)
	_check(not consent.is_granted(DIAGNOSTICS), "diagnostics default off")
	_check(not consent.is_granted(GAMEPLAY), "gameplay default off")
	_write_config(prefix + DIAGNOSTICS + ".cfg", 0, true)
	_write_config(prefix + GAMEPLAY + ".cfg", Consent.POLICY_VERSION, "true")
	consent = Consent.new(prefix)
	_check(not consent.is_granted(DIAGNOSTICS), "old policy invalidates grant")
	_check(not consent.is_granted(GAMEPLAY), "malformed grant stays off")
	_write_config(prefix + GAMEPLAY + ".cfg", float(Consent.POLICY_VERSION), true)
	_check(not Consent.new(prefix).is_granted(GAMEPLAY), "version requires an integer")
	var incomplete := ConfigFile.new()
	incomplete.set_value("consent", "granted", true)
	_check(incomplete.save(prefix + DIAGNOSTICS + ".cfg") == OK, "write incomplete config")
	_check(not Consent.new(prefix).is_granted(DIAGNOSTICS), "missing version stays off")
	_check(consent.set_grant(DIAGNOSTICS, true) == OK, "save diagnostics grant")
	_check(consent.set_grant(GAMEPLAY, true) == OK, "save gameplay grant")
	consent = Consent.new(prefix)
	_check(consent.is_granted(DIAGNOSTICS), "diagnostics grant survives reload")
	_check(consent.is_granted(GAMEPLAY), "gameplay grant survives reload")
	_check(consent.set_grant(DIAGNOSTICS, false) == OK, "delete diagnostics grant")
	consent = Consent.new(prefix)
	_check(not consent.is_granted(DIAGNOSTICS), "diagnostics withdrawal survives reload")
	_check(consent.is_granted(GAMEPLAY), "diagnostics withdrawal preserves gameplay")
	var fallback := DeniedRemoval.new(prefix)
	_check(fallback.set_grant(GAMEPLAY, false) == OK, "fall back to explicit denial")
	_check(not Consent.new(prefix).is_granted(GAMEPLAY), "denial survives reload after failed delete")
	var unwritable := Consent.new("user://missing_directory/choice_")
	_check(unwritable.set_grant(GAMEPLAY, true) != OK, "failed save reports an error")
	_check(not unwritable.is_granted(GAMEPLAY), "failed save leaves capture disabled")


func _test_settings() -> void:
	var settings := Settings.instantiate()
	settings.consent = Consent.new("user://settings_")
	root.add_child(settings)
	var diagnostics: CheckButton = settings.get_node("Options/Diagnostics")
	var gameplay: CheckButton = settings.get_node("Options/Gameplay")
	_check(not diagnostics.button_pressed and not gameplay.button_pressed, "both toggles start off")
	diagnostics.button_pressed = true
	_check(settings.consent.is_granted(DIAGNOSTICS), "diagnostics control writes its grant")
	_check(not settings.consent.is_granted(GAMEPLAY), "diagnostics leaves gameplay off")
	gameplay.button_pressed = true
	diagnostics.button_pressed = false
	_check(not settings.consent.is_granted(DIAGNOSTICS), "diagnostics toggle withdraws its grant")
	_check(settings.consent.is_granted(GAMEPLAY), "gameplay control writes independent grant")
	settings.free()

	settings = Settings.instantiate()
	settings.consent = FailedWithdrawal.new("user://settings_withdrawal_")
	_check(settings.consent.set_grant(DIAGNOSTICS, true) == OK, "prepare enabled preference")
	root.add_child(settings)
	diagnostics = settings.get_node("Options/Diagnostics")
	diagnostics.button_pressed = false
	var status: Label = settings.get_node("Options/Status")
	_check(not settings.consent.is_granted(DIAGNOSTICS), "failed persistence leaves session off")
	_check(status.text.begins_with("Could not save"), "withdrawal error visible in settings")
	settings.free()


func _test_eligibility() -> void:
	var transport := MockTransport.new()
	var consent := Consent.new("user://eligibility_", transport)
	consent.start_match(true)
	_check(not consent.capture_fixture(FIXTURE), "new solo match starts disabled")
	_check(consent.set_grant(GAMEPLAY, true) == OK, "grant gameplay during solo match")
	_check(not consent.capture_fixture(FIXTURE), "midmatch grant waits until next solo match")
	consent.end_match()
	_check(not consent.capture_fixture(FIXTURE), "no gameplay capture between matches")
	consent.start_match(false)
	_check(not consent.capture_fixture(FIXTURE), "multiplayer gameplay stays off")
	_check(not consent.flush(GAMEPLAY), "multiplayer has no fixture queued")
	consent.start_match(true)
	_check(consent.capture_fixture(FIXTURE), "next solo match captures")
	consent.end_match()
	_check(not consent.capture_fixture(FIXTURE), "ended match cannot capture")
	_check(consent.flush(GAMEPLAY), "ended solo fixture can finish")
	var stale := transport.pending_callback(GAMEPLAY)
	consent.start_match(false)
	stale.call()
	_check(transport.delivered.is_empty(), "multiplayer transition cancels preceding work")
	_check(not consent.flush(GAMEPLAY), "multiplayer transition leaves an empty queue")


func _test_withdrawal() -> void:
	var transport := MockTransport.new()
	var consent := Consent.new("user://withdrawal_", transport)
	_check(consent.set_grant(DIAGNOSTICS, true) == OK, "grant diagnostics")
	_check(consent.set_grant(GAMEPLAY, true) == OK, "grant gameplay")
	consent.start_match(true)
	_check(consent.capture_fixture(FIXTURE), "capture gameplay before withdrawal")
	_check(consent.flush(GAMEPLAY), "send gameplay to mock transport")
	var old_gameplay := transport.pending_callback(GAMEPLAY)
	_check(consent.capture_fixture(FIXTURE), "queue gameplay behind in-flight request")
	_check(consent.capture_health({"slow_frames": 1}), "capture diagnostics before withdrawal")
	_check(consent.flush(DIAGNOSTICS), "send diagnostics to mock transport")
	_check(consent.capture_health({"slow_frames": 2}), "queue diagnostics behind request")
	var old_diagnostics := transport.pending_callback(DIAGNOSTICS)
	_check(consent.set_grant(DIAGNOSTICS, false) == OK, "withdraw diagnostics")
	_check(not transport.pending_callback(DIAGNOSTICS).is_valid(), "cancel diagnostics request")
	_check(not consent.capture_health({"slow_frames": 3}), "diagnostics capture stops immediately")
	old_diagnostics.call()
	_check(transport.delivered.is_empty(), "revoked diagnostics callback ignored")
	_check(consent.set_grant(DIAGNOSTICS, true) == OK, "regrant diagnostics")
	_check(not consent.flush(DIAGNOSTICS), "old diagnostics queue discarded")
	_check(consent.capture_health({"slow_frames": 4}), "new diagnostics captured after regrant")
	_check(consent.flush(DIAGNOSTICS), "send new diagnostics")
	old_diagnostics.call()
	_check(transport.delivered.is_empty(), "old callback cannot race new diagnostics")
	transport.complete(DIAGNOSTICS)
	_check(transport.delivered == [
		{"category": DIAGNOSTICS, "payload": {"slow_frames": 4}},
	], "only current diagnostics delivered")
	transport.complete(GAMEPLAY)
	_check(transport.delivered.size() == 2, "diagnostics withdrawal does not cancel gameplay")
	_check(consent.flush(GAMEPLAY), "send second gameplay fixture before withdrawal")
	old_gameplay = transport.pending_callback(GAMEPLAY)
	_check(consent.capture_fixture(FIXTURE), "queue one more gameplay fixture")
	_check(consent.set_grant(GAMEPLAY, false) == OK, "withdraw gameplay")
	_check(not transport.pending_callback(GAMEPLAY).is_valid(), "cancel gameplay request")
	_check(consent.set_grant(GAMEPLAY, true) == OK, "regrant gameplay")
	_check(not consent.capture_fixture(FIXTURE), "gameplay regrant waits for next solo match")
	_check(not consent.flush(GAMEPLAY), "old gameplay queue discarded")
	old_gameplay.call()
	_check(transport.delivered.size() == 2, "old gameplay callback ignored after regrant")
	_check(consent.capture_health({"retry_count": 0}), "gameplay withdrawal preserves diagnostics")


func _test_payloads_and_bounds() -> void:
	var transport := MockTransport.new()
	var consent := Consent.new("user://payloads_", transport)
	_check(not consent.capture_health({"slow_frames": 1}), "default-off health capture")
	_check(not consent.flush(DIAGNOSTICS), "default-off dispatch")
	_check(consent.set_grant(DIAGNOSTICS, true) == OK, "grant diagnostics for allowlist")
	_check(not consent.capture_health({
		"retry_count": "7", "slow_frames": -1, "chat": "private",
	}), "malformed counters and raw chat rejected")
	_check(not consent.capture_health({"slow_frames": Consent.MAX_COUNTER + 1}), "counter cap")
	var health := {"retry_count": 0, "slow_frames": 2, "email": "private", "chat": "private"}
	_check(consent.capture_health(health), "valid counters accepted")
	health["slow_frames"] = 99
	_check(consent.flush(DIAGNOSTICS), "valid counters dispatch")
	for index: int in range(Consent.MAX_PENDING):
		_check(consent.capture_health({"slow_frames": index}), "queue within the bound")
	_check(not consent.capture_health({"slow_frames": 10}), "queue rejects excess")
	_check(not consent.flush(DIAGNOSTICS), "one request per category in flight")
	transport.complete(DIAGNOSTICS)
	_check(transport.delivered == [
		{"category": DIAGNOSTICS, "payload": {"retry_count": 0, "slow_frames": 2}},
	], "mock receives only scrubbed counters")
	_check(consent.set_grant(GAMEPLAY, true) == OK, "grant gameplay for allowlist")
	consent.start_match(true)
	_check(not consent.capture_fixture("user identifier"), "unknown fixture rejected")
	_check(consent.capture_fixture(FIXTURE), "known fixture accepted")
	_check(consent.flush(GAMEPLAY), "known fixture dispatch")
	var completion := transport.pending_callback(GAMEPLAY)
	transport.complete(GAMEPLAY)
	completion.call()
	_check(transport.delivered.size() == 2, "repeated callback ignored")
	_check(transport.delivered.back() == {
		"category": GAMEPLAY, "payload": {"fixture": FIXTURE},
	}, "fixture identifier is the complete gameplay payload")


func _write_config(path: String, version: Variant, granted: Variant) -> void:
	var config := ConfigFile.new()
	config.set_value("consent", "policy_version", version)
	config.set_value("consent", "granted", granted)
	_check(config.save(path) == OK, "write synthetic config")


func _check(condition: bool, description: String) -> void:
	if not condition:
		_failures += 1
		printerr("Telemetry consent scenario failed: " + description)
