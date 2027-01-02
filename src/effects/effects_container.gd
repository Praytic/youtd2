extends Node2D


# Stores effects as children and also maps them to id's. Use
# globally via Effects autoload.


# Map active effects to integer id's
# 
# NOTE: effect id's start from id 1 (instead of 0) so that
# when effect id is 0 it is treated as invalid. 0 needs to
# be invalid because some tower scripts require that by
# initializing effect id vars to 0.
const EffectRegistry = preload("res://src/effects/effect_registry.gd")
var _registry = EffectRegistry.new()


#########################
###       Public      ###
#########################

# NOTE: effect must be an AnimatedSprite2D scene
func create_animated(effect_path: String, effect_pos: Vector3, _facing: float) -> int:
	var id: int = _create_internal(effect_path)
	var effect: Node2D = _registry.get_effect(id)
	var pos_canvas: Vector2 = VectorUtils.wc3_to_canvas(effect_pos)
	effect.position = pos_canvas
	add_child(effect)
	effect.play()

	return id


func create_simple_at_unit_attached(effect_path: String, unit: Unit, body_part: Unit.BodyPart, z_offset: float) -> int:
	var id: int = _create_internal(effect_path)
	var effect: Node2D = _registry.get_effect(id)

	var body_part_offset: Vector2 = unit.get_body_part_offset(body_part)
	body_part_offset.y -= z_offset
	effect.offset += body_part_offset / effect.scale.y

	var unit_visual: Node2D = unit.get_visual_node()
	if unit_visual != null:
		unit_visual.add_child(effect)
		effect.play()
	else:
		push_error("Couldn't add effect to unit because unit_visual is null. Make sure that Unit._set_visual_node() is called before any possible effects.")
		_registry.forget(id)
		effect.queue_free()

		return 0

	return id


func get_effect(effect_id: int) -> Node2D:
	return _registry.get_effect(effect_id)


func get_effect_original_scale(effect_id: int) -> Vector2:
	return _registry.get_original_scale(effect_id)


#########################
###      Private      ###
#########################

func _create_internal(effect_path: String) -> int:
	var effect_path_exists: bool = ResourceLoader.exists(effect_path)

	var effect_scene: PackedScene
	if effect_path_exists:
		effect_scene = load(effect_path)
	else:
		effect_scene = Preloads.placeholder_effect_scene

		push_error("Invalid effect path:", effect_path, ". Using placeholder effect.")

	var effect: Node2D = effect_scene.instantiate()

	if !effect is AnimatedSprite2D:
		print_debug("Effect scene must be AnimatedSprite2D. Effect path with problem:", effect_path, ". Using placeholder effect.")

		effect.queue_free()
		effect = Preloads.placeholder_effect_scene.instantiate()

#	Silence SFX children of effect node, if SFX are disabled
#	in settings
	var sfx_are_enabled: bool = Settings.get_bool_setting(Settings.ENABLE_SFX)
	if !sfx_are_enabled:
		var effect_child_list: Array[Node] = effect.get_children()

		for effect_child in effect_child_list:
			if effect_child is AudioStreamPlayer2D || effect_child is AudioStreamPlayer:
				effect_child.autoplay = false

	var enable_vfx: bool = Settings.get_bool_setting(Settings.ENABLE_VFX)
	effect.visible = enable_vfx

	return _registry.register(effect)
