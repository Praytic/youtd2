extends MarginContainer

const Consent = preload("res://consent.gd")

var consent := Consent.new()

@onready var _diagnostics: CheckButton = $Options/Diagnostics
@onready var _gameplay: CheckButton = $Options/Gameplay
@onready var _status: Label = $Options/Status


func _ready() -> void:
	_diagnostics.set_pressed_no_signal(consent.is_granted(Consent.DIAGNOSTICS))
	_gameplay.set_pressed_no_signal(consent.is_granted(Consent.GAMEPLAY))
	_diagnostics.toggled.connect(_set_grant.bind(Consent.DIAGNOSTICS, _diagnostics))
	_gameplay.toggled.connect(_set_grant.bind(Consent.GAMEPLAY, _gameplay))


func _set_grant(enabled: bool, category: String, button: CheckButton) -> void:
	var result := consent.set_grant(category, enabled)
	button.set_pressed_no_signal(consent.is_granted(category))
	if result != OK:
		_status.text = "Could not save. Off for now. Check again after restarting."
	elif enabled:
		_status.text = "%s enabled." % button.text
	else:
		_status.text = "%s disabled. Pending records were cleared." % button.text
