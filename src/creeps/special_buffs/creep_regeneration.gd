class_name CreepRegeneration extends BuffType


var _regen_ratio_map: Dictionary = {
	CreepSize.enm.MASS: 0.05,
	CreepSize.enm.NORMAL: 0.025,
	CreepSize.enm.AIR: 0.0285,
	CreepSize.enm.CHAMPION: 0.022,
	CreepSize.enm.BOSS: 0.007,
	CreepSize.enm.CHALLENGE_MASS: 0.0,
	CreepSize.enm.CHALLENGE_BOSS: 0.0,
}


func _init(parent: Node):
	super("creep_regeneration", 0, 0, true, parent)
	add_event_on_create(on_create)


func on_create(event: Event):
	var creep: Unit = null
	var creep_hp: float = 0.0
	var regen_before: float = 0.0
	if not SimBus.creep_regeneration_applied.get_connections().is_empty():
		creep = event.get_buff().get_buffed_unit()
		creep_hp = creep.get_overall_health()
		regen_before = creep.get_base_health_regen_bonus()

	CreepRegeneration.regen_special_on_create(event, _regen_ratio_map)

	if creep != null:
		SimBus.creep_regeneration_applied.emit(
			creep.get_uid(), creep.get_size_including_challenge_sizes(), creep_hp,
			regen_before, creep.get_base_health_regen_bonus(),
		)


static func regen_special_on_create(event: Event, regen_ratio_map: Dictionary):
	var buff: Buff = event.get_buff()
	var creep: Unit = buff.get_buffed_unit()
	var creep_size: CreepSize.enm = creep.get_size_including_challenge_sizes()
	var creep_hp: float = creep.get_overall_health()
	var regen_ratio: float = regen_ratio_map[creep_size]
	var regen_value: float = creep_hp * regen_ratio

	creep.modify_property(ModificationType.enm.MOD_HP_REGEN, regen_value)
