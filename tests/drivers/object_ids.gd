extends RefCounted


func run(subject: Script, scenario: Dictionary) -> Array:
	var tracker = subject.new()
	var snapshots: Array = []

	for step in scenario.steps:
		if step.get("reset", false):
			tracker.reset()
		var kind: int = tracker.Type[step.kind]
		var id: int = tracker.get_uid_max_and_increment(kind)
		snapshots.append({ "id": id, "next_id": tracker.get_uid_max(kind) })

	tracker.free()

	return snapshots
