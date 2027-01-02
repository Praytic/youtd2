extends RefCounted


func run(subject: Script, scenario: Dictionary) -> Array:
	var registry = subject.new()
	var tree: SceneTree = Engine.get_main_loop()
	var root: Node = tree.root.get_node("TestRunner")
	var snapshots: Array = []
	var last_id: int = 0

	for step in scenario.steps:
		var initial_id: int = last_id
		var scale_preserved: bool = true
		var old_id_is_dead: bool = true
		var monotonic: bool = true

		for i in range(int(step.cycles)):
			var effect := Node2D.new()
			effect.scale = Vector2(2.0, 3.0)
			var id: int = registry.register(effect)
			monotonic = monotonic and id > last_id
			old_id_is_dead = old_id_is_dead and registry.get_effect(last_id) == null
			last_id = id
			root.add_child(effect)
			effect.scale = Vector2.ONE
			scale_preserved = scale_preserved and registry.get_original_scale(id) == Vector2(2.0, 3.0)
			if step.parent_frees:
				# Attached effects die with the unit rather than the effect container.
				var container := Node2D.new()
				root.add_child(container)
				var attached := Node2D.new()
				var attached_id: int = registry.register(attached)
				container.add_child(attached)
				monotonic = monotonic and attached_id > last_id
				last_id = attached_id
				container.free()
			# Normal effect destruction, including explicit destroy calls.
			effect.free()

		# Inspect without looking up the dead effect: cleanup must be eager.
		var active: int = registry._effects.size()
		var scales: int = registry._original_scales.size()
		snapshots.append({
			"active": active,
			"scales": scales,
			"old_id_is_dead": old_id_is_dead,
			"monotonic": monotonic,
			"scale_preserved": scale_preserved,
			"ids_issued": last_id - initial_id,
		})

	return snapshots
