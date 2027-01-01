extends RefCounted

var _timeouts: int = 0


func run(subject: Script, scenario: Dictionary) -> Array:
	var timer = subject.new()
	var snapshots: Array = []
	timer.timeout.connect(_on_timeout)
	timer.one_shot = scenario.given.one_shot
	timer.start(scenario.given.duration)

	for step in scenario.steps:
		if step.has("paused"):
			timer.paused = step.paused
		timer.update(step.delta)
		snapshots.append({
			"remaining": timer.time_left,
			"stopped": timer.is_stopped(),
			"timeouts": _timeouts,
		})

	timer.free()

	return snapshots


func _on_timeout():
	_timeouts += 1
