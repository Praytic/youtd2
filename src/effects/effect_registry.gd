extends RefCounted


# Keep metadata only for effects that are still active. IDs are monotonic:
# delayed timers or buff cleanup may still reference an old, freed effect.
var _next_id: int = 1
var _effects: Dictionary = {}
var _original_scales: Dictionary = {}


func register(effect: Node2D) -> int:
	var id: int = _next_id
	_next_id += 1
	_effects[id] = effect
	_original_scales[id] = effect.scale
	effect.tree_exiting.connect(forget.bind(id), CONNECT_ONE_SHOT)

	return id


func forget(id: int) -> void:
	_effects.erase(id)
	_original_scales.erase(id)


func get_effect(id: int) -> Node2D:
	var effect = _effects.get(id)
	if !is_instance_valid(effect):
		forget(id)

		return null

	return effect


func get_original_scale(id: int) -> Vector2:
	if !_original_scales.has(id):
		push_error("Failed to find original effect scale")

		return Vector2.ONE

	return _original_scales[id]
