class_name CreepPathIndicator extends Node2D


# Draws moving arrows along the path which creeps will take
# towards the portal of the local player. Purely visual, so
# it doesn't affect gameplay and doesn't need to be synced
# in multiplayer.
#
# Path is visible in these cases:
# 1. Before first wave. Both ground and air paths are drawn.
# 2. While player is choosing where to build a tower. Both
#    ground and air paths are drawn.
# 3. While a creep is selected. Only the path of that creep
#    is drawn.
#
# Ground path is drawn on the ground, below creeps. Air path
# is drawn above floors and decorations but below towers,
# because air creeps fly over them. See map.gd for
# explanation of z_index values.


const ARROW_SPACING: float = 160.0
const ARROW_SPEED: float = 120.0
const ARROW_LENGTH: float = 44.0
const ARROW_HALF_WIDTH: float = 34.0
const ARROW_LINE_WIDTH: float = 9.0
const ARROW_OUTLINE_WIDTH: float = 15.0
# Arrows fade in and out near ends of the path
const FADE_DISTANCE: float = 320.0
const GROUND_COLOR: Color = Color(1.0, 0.82, 0.25, 0.85)
const AIR_COLOR: Color = Color(0.45, 0.75, 1.0, 0.7)
const OUTLINE_COLOR: Color = Color(0.0, 0.0, 0.0, 0.45)
const GROUND_Z_INDEX: int = 5
const AIR_Z_INDEX: int = 19


var _ground_path: Path2D = null
var _air_path: Path2D = null
var _selected_creep_path: Path2D = null
var _selected_creep_is_air: bool = false
var _air_layer: Node2D = null
var _build_is_in_progress: bool = false
var _first_wave_started: bool = false
var _arrow_offset: float = 0.0


#########################
###     Built-in      ###
#########################

func _ready():
	z_index = GROUND_Z_INDEX

	_air_layer = Node2D.new()
	_air_layer.z_as_relative = false
	_air_layer.z_index = AIR_Z_INDEX
	_air_layer.draw.connect(_on_air_layer_draw)
	add_child(_air_layer)

	EventBus.player_started_build_process.connect(_on_player_started_build_process)
	EventBus.player_stopped_build_process.connect(_on_player_stopped_build_process)


func _process(delta: float):
	visible = !_get_visible_path_list().is_empty()

	if !visible:
		return

	_arrow_offset = fmod(_arrow_offset + ARROW_SPEED * delta, ARROW_SPACING)
	queue_redraw()
	_air_layer.queue_redraw()


func _draw():
	for path in _get_visible_path_list():
		if !_path_is_air(path):
			_draw_path(self, path, GROUND_COLOR)


#########################
###       Public      ###
#########################

func connect_to_local_player(local_player: Player):
	_ground_path = Utils.find_creep_path(local_player, false)
	_air_path = Utils.find_creep_path(local_player, true)

	var local_team: Team = local_player.get_team()
	local_team.started_first_wave.connect(_on_started_first_wave)


# NOTE: save only the path and not the creep because creep
# can get removed from the game at any moment.
func set_selected_unit(unit: Unit):
	var creep: Creep = unit as Creep

	if creep != null:
		_selected_creep_path = creep.get_move_path()
		_selected_creep_is_air = creep.get_size() == CreepSize.enm.AIR
	else:
		_selected_creep_path = null


#########################
###      Private      ###
#########################

func _get_visible_path_list() -> Array[Path2D]:
	var path_list: Array[Path2D] = []

	var indicator_is_enabled: bool = Settings.get_bool_setting(Settings.SHOW_CREEP_PATH)
	if !indicator_is_enabled:
		return path_list

	var show_local_paths: bool = _build_is_in_progress || !_first_wave_started

	if show_local_paths:
		if _ground_path != null:
			path_list.append(_ground_path)
		if _air_path != null:
			path_list.append(_air_path)

	if _selected_creep_path != null && !path_list.has(_selected_creep_path):
		path_list.append(_selected_creep_path)

	return path_list


# NOTE: creep of another player can also be selected, so need
# to check more than just the air path of local player.
func _path_is_air(path: Path2D) -> bool:
	return path == _air_path || (path == _selected_creep_path && _selected_creep_is_air)


func _draw_path(canvas: CanvasItem, path: Path2D, color: Color):
	var curve: Curve2D = path.curve
	var path_length: float = curve.get_baked_length()
	var distance: float = _arrow_offset

	while distance < path_length:
		var pos: Vector2 = curve.sample_baked(distance)
		var pos_behind: Vector2 = curve.sample_baked(max(0.0, distance - ARROW_LENGTH / 2))
		var pos_ahead: Vector2 = curve.sample_baked(min(path_length, distance + ARROW_LENGTH / 2))
		var distance_to_end: float = min(distance, path_length - distance)
		var alpha: float = clampf(distance_to_end / FADE_DISTANCE, 0.0, 1.0)

		_draw_arrow(canvas, pos, pos_ahead - pos_behind, color, alpha)

		distance += ARROW_SPACING


# NOTE: arrow shape is calculated in top down coordinates
# and then converted to canvas, so that arrow looks like
# it's lying on the ground.
func _draw_arrow(canvas: CanvasItem, pos: Vector2, direction_canvas: Vector2, color: Color, alpha: float):
	if direction_canvas.is_zero_approx():
		return

	var forward: Vector2 = VectorUtils.canvas_to_top_down(direction_canvas).normalized()
	var side: Vector2 = forward.orthogonal()
	var tip: Vector2 = forward * ARROW_LENGTH / 2
	var tail: Vector2 = -forward * ARROW_LENGTH / 2

	var point_list: PackedVector2Array = [
		pos + VectorUtils.top_down_to_canvas(tail + side * ARROW_HALF_WIDTH),
		pos + VectorUtils.top_down_to_canvas(tip),
		pos + VectorUtils.top_down_to_canvas(tail - side * ARROW_HALF_WIDTH),
	]

	canvas.draw_polyline(point_list, Color(OUTLINE_COLOR, OUTLINE_COLOR.a * alpha), ARROW_OUTLINE_WIDTH, true)
	canvas.draw_polyline(point_list, Color(color, color.a * alpha), ARROW_LINE_WIDTH, true)


#########################
###     Callbacks     ###
#########################

func _on_air_layer_draw():
	for path in _get_visible_path_list():
		if _path_is_air(path):
			_draw_path(_air_layer, path, AIR_COLOR)


func _on_player_started_build_process():
	_build_is_in_progress = true


func _on_player_stopped_build_process():
	_build_is_in_progress = false


func _on_started_first_wave():
	_first_wave_started = true
