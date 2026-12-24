class_name Action


# Wraps Dictionary which needs to be passed through RPC.
# Need to pass Dictionaries through RPC because Godot RPC
# doesn't support passing custom classes.
#
# Parameters -> Action:
#     var action: Action = ActionFoo.make(bar, baz)
#
# Action -> Dictionary:
#     var serialized_action: Dictionary = action.serialize()

enum Field {
	TYPE,
	PLAYER_ID,
	CHAT_MESSAGE,
	TOWER_ID,
	POSITION,
	UID,
	UID_2,
	UID_LIST,
	BUILDER_ID,
	SRC_ITEM_CONTAINER_UID,
	DEST_ITEM_CONTAINER_UID,
	CLICKED_INDEX,
	BUFFGROUP,
	BUFFGROUP_MODE,
	ELEMENT,
	WISDOM_UPGRADES,
}
enum Type {
	NONE,
	IDLE,
	CHAT,
	SET_PLAYER_NAME,
	BUILD_TOWER,
	UPGRADE_TOWER,
	TRANSFORM_TOWER,
	SELL_TOWER,
	SELECT_BUILDER,
	SELECT_WISDOM_UPGRADES,
	TOGGLE_AUTOCAST,
	CONSUME_ITEM,
	DROP_ITEM,
	MOVE_ITEM,
	SWAP_ITEMS,
	AUTOFILL,
	TRANSMUTE,
	RESEARCH_ELEMENT,
	ROLL_TOWERS,
	START_NEXT_WAVE,
	AUTOCAST,
	FOCUS_TARGET,
	CHANGE_BUFFGROUP,
	SELECT_UNIT,
	SORT_ITEM_STASH,
}

var _data: Dictionary

#########################
###     Built-in      ###
#########################


func _init(data: Dictionary):
	_data = data


#########################
###       Public      ###
#########################


func serialize() -> Dictionary:
	return _data


# Reads the player balances an economy action event
# carries: gold in centiunits, tomes and food. Reads
# them only when a SimBus subscriber listens for an
# economy action event, so a normal game pays one
# connection check per economy action and the
# returned array stays empty.
static func capture_balances(player: Player) -> Array[int]:
	if (not SimBus.economy_action_executed.get_connections().is_empty()
			|| not SimBus.economy_action_rejected.get_connections().is_empty()):
		return [roundi(player.get_gold() * 100), player.get_tomes(), player.get_food()]

	return []


# Announces an economy action that passed its verify
# step and ran, with the balances from before the
# action and the balances the player holds now. Does
# nothing when capture_balances read nothing, which
# is the case whenever no subscriber listens.
static func emit_economy_action_executed(
	player: Player,
	action_type: Type,
	tower_id: int,
	prev_tower_id: int,
	balances_before: Array[int],
) -> void:
	if balances_before.is_empty():
		return

	var balances_after: Array[int] = [roundi(player.get_gold() * 100), player.get_tomes(), player.get_food()]
	var tower_ids: Array[int] = [tower_id, prev_tower_id]
	SimBus.economy_action_executed.emit(
		player.get_id(),
		action_type,
		tower_ids,
		balances_before,
		balances_after,
	)


# Announces an economy action that failed its verify
# step and ran nothing. Does nothing when
# capture_balances read nothing, which is the case
# whenever no subscriber listens.
static func emit_economy_action_rejected(
	player: Player,
	action_type: Type,
	tower_id: int,
	prev_tower_id: int,
	balances: Array[int],
) -> void:
	if balances.is_empty():
		return

	var tower_ids: Array[int] = [tower_id, prev_tower_id]
	SimBus.economy_action_rejected.emit(
		player.get_id(),
		action_type,
		tower_ids,
		balances,
	)


# Reads the tower identity a tower lifecycle event
# carries: tower uid, tower id, tier, family and
# tower level. Reads it only when a SimBus subscriber
# listens for the event, so a normal game pays one
# connection check per tower action and the
# returned array stays empty.
static func capture_tower_identity(tower: Tower) -> Array[int]:
	if not SimBus.tower_lifecycle_action_executed.get_connections().is_empty():
		return [tower.get_uid(), tower.get_id(), tower.get_tier(), tower.get_family(), tower.get_level()]

	return []


# Announces a tower build, upgrade, transform or sell
# that passed its verify step and ran, with the tower
# identity the producer captured and the uid of the
# tower it replaced, or -1 when it replaced none.
# Does nothing when capture_tower_identity read
# nothing, which is the case whenever no subscriber
# listens.
static func emit_tower_lifecycle_action_executed(
	player: Player,
	action_type: Type,
	tower_identity: Array[int],
	preceding_uid: int,
) -> void:
	if tower_identity.is_empty():
		return

	SimBus.tower_lifecycle_action_executed.emit(player.get_id(), action_type, tower_identity, preceding_uid)
