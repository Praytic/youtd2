extends RefCounted


func run(subject: Script, scenario: Dictionary) -> Array:
	var clock = subject.new()
	var snapshots: Array = []

	for step in scenario.steps:
		if step.has("enabled"):
			clock.set_enabled(step.enabled)
		clock.update(step.delta)
		snapshots.append({ "elapsed": clock.get_time() })

	clock.free()

	return snapshots
