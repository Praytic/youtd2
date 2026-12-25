class_name TestGameOver extends Node

# Tests that game time stops after the game is over: after a
# victory, a defeat, in a match with multiple teams and in
# Neverending mode. Also tests that a pause doesn't use up
# the time which is left for fireworks after a victory and
# that manual casts do nothing after time stops.
#
# Enable by adding "config/run_test_game_over=true" to
# override.cfg

enum Outcome {
	PLAYING,
	WIN,
	LOSE,
	WIN_THEN_LOSE,
}

const FOREVER: int = -1
const WIN_TICKS: int = GameClient.TICKS_BEFORE_STOP_AFTER_WIN
# NOTE: needs to be bigger than WIN_TICKS
const MAX_TICKS: int = WIN_TICKS + 60
const PAUSE_TICKS: int = 50
# NOTE: Regenerating Well. It's autocast is immediate, so it
# can be casted without a target.
const CAST_TOWER_ID: int = 577
# NOTE: Arcane Script. Gives exp and gold for every cast.
const CAST_ITEM_ID: int = 251

static var _game_client: GameClient = null
static var _team_scene_parent: Node = null


class TestCaseGameOver extends TestTool.TestCase_base:
	var outcome_list: Array[Outcome]
	var neverending: bool
	var expected_ticks: int


	func _init(
		outcome_list_arg: Array[Outcome],
		neverending_arg: bool,
		expected_ticks_arg: int,
		description_arg: String,
	):
		outcome_list = outcome_list_arg
		neverending = neverending_arg
		expected_ticks = expected_ticks_arg
		description = description_arg


class TestCaseCast extends TestTool.TestCase_base:
	var outcome: Outcome
	var ticks_before_cast: int
	var expected_cast_count: int


	func _init(outcome_arg: Outcome, ticks_before_cast_arg: int, expected_cast_count_arg: int, description_arg: String):
		outcome = outcome_arg
		ticks_before_cast = ticks_before_cast_arg
		expected_cast_count = expected_cast_count_arg
		description = description_arg


# NOTE: ticks are done by this test, one by one, so that it
# doesn't depend on real time. That's why the game client is
# stopped while the test is running.
static func run(game_client: GameClient, team_scene_parent: Node):
	TestGameOver._game_client = game_client
	TestGameOver._team_scene_parent = team_scene_parent

	var original_wave_count: int = Globals.get_wave_count()
	var original_player_list: Array[Player] = PlayerManager.get_player_list()
	game_client.set_physics_process(false)
	game_client._game_time.set_enabled(true)

	_test_game_over()
	_test_pause_after_win()
	PlayerManager._player_list = original_player_list
	_test_manual_cast()

	PlayerManager._player_list = original_player_list
	Globals._wave_count = original_wave_count
	_reset_game_client()
	game_client._game_time.set_enabled(false)
	game_client.set_physics_process(true)

	TestTool.print_totals()


static func _test_game_over():
	var test_case_list: Array[TestCaseGameOver] = [
		TestCaseGameOver.new([Outcome.PLAYING], false, FOREVER, "Game is not over."),
		TestCaseGameOver.new([Outcome.WIN], false, WIN_TICKS, "Victory. Time stops after fireworks."),
		TestCaseGameOver.new([Outcome.LOSE], false, 0, "Defeat. Time stops right away."),
		TestCaseGameOver.new([Outcome.WIN_THEN_LOSE], false, 0, "Lives are lost after victory."),
		TestCaseGameOver.new([Outcome.LOSE, Outcome.PLAYING], false, FOREVER, "2 teams. One lost, other is playing."),
		TestCaseGameOver.new([Outcome.WIN, Outcome.PLAYING], false, FOREVER, "2 teams. One won, other is playing."),
		TestCaseGameOver.new([Outcome.LOSE, Outcome.LOSE], false, 0, "2 teams. Both lost."),
		TestCaseGameOver.new([Outcome.WIN, Outcome.LOSE], false, WIN_TICKS, "2 teams. One won, other lost."),
		TestCaseGameOver.new([Outcome.WIN], true, FOREVER, "Neverending. Game continues after victory."),
		TestCaseGameOver.new([Outcome.WIN_THEN_LOSE], true, 0, "Neverending. Defeat in bonus waves."),
	]

	TestTool.run("game over", test_case_list, _run_test_case)


static func _run_test_case(test_case: TestCaseGameOver):
	var team_list: Array[Team] = _setup_match(test_case)
	var actual_ticks: int = _count_ticks_until_stop()
	TestTool.compare(actual_ticks, test_case.expected_ticks, "Ticks before time stops.")
	_remove_teams(team_list)


static func _test_pause_after_win():
	var test_case_list: Array[TestCaseGameOver] = [
		TestCaseGameOver.new([Outcome.WIN], false, WIN_TICKS, "Pause after victory. Fireworks are not cut short."),
	]

	TestTool.run("game over", test_case_list, _run_pause_test_case)


static func _run_pause_test_case(test_case: TestCaseGameOver):
	var team_list: Array[Team] = _setup_match(test_case)

	_game_client.set_paused_by_host(true)
	for i in range(0, PAUSE_TICKS):
		TestTool.verify(!_do_tick(), "Time should not advance while paused.")
	_game_client.set_paused_by_host(false)

	var actual_ticks: int = _count_ticks_until_stop()
	TestTool.compare(actual_ticks, test_case.expected_ticks, "Ticks before time stops.")
	_remove_teams(team_list)


static func _test_manual_cast():
	var test_case_list: Array[TestCaseCast] = [
		TestCaseCast.new(Outcome.PLAYING, 1, 1, "Cast works while playing."),
		TestCaseCast.new(Outcome.WIN, WIN_TICKS - 1, 1, "Cast works in the last tick of fireworks."),
		TestCaseCast.new(Outcome.WIN, WIN_TICKS, 0, "Cast in the first stopped tick after victory."),
		TestCaseCast.new(Outcome.WIN, WIN_TICKS + 10, 0, "Cast after victory."),
		TestCaseCast.new(Outcome.LOSE, 0, 0, "Cast in the first stopped tick after defeat."),
		TestCaseCast.new(Outcome.LOSE, 10, 0, "Cast after defeat."),
	]

	TestTool.run("manual cast after game over", test_case_list, _run_cast_test_case)


# NOTE: the cast goes through a timeslot, same as in a real
# match, because actions are executed before the update.
static func _run_cast_test_case(test_case: TestCaseCast):
	_reset_game_client()
	Globals._wave_count = Constants.WAVE_COUNT_TRIAL

	var player: Player = PlayerManager.get_local_player()
	var original_team: Team = player._team
	var original_tick: int = _game_client._current_tick
	var original_timeslot_map: Dictionary = _game_client._timeslot_map
	_game_client._timeslot_map = {}

	var team: Team = Team.make(0)
	_team_scene_parent.add_child(team)
	player._team = team

	var tower: Tower = Tower.make(CAST_TOWER_ID, player)
	Utils.add_object_to_world(tower)
	var item: Item = Item.create(player, CAST_ITEM_ID, Vector3.ZERO)
	item.pickup(tower)

	_finish_game(team, test_case.outcome)

	for i in range(0, test_case.ticks_before_cast):
		_game_client._update_state()

	var autocast: Autocast = tower.get_autocast_list()[0]
	tower.set_mana(autocast.get_mana_cost())
	TestTool.verify(autocast.can_cast(), "Autocast should be ready.")

	var cast_count: Array[int] = [0]
	tower.spell_casted.connect(func(_event: Event): cast_count[0] += 1)
	var mana_before: float = tower.get_mana()
	var exp_before: float = tower.get_exp()
	var gold_before: float = player.get_gold()

	var action: Dictionary = ActionAutocast.make(autocast.get_uid(), 0, Vector2.ZERO).serialize()
	action[Action.Field.PLAYER_ID] = player.get_id()
#	NOTE: turn tick which is not a checksum tick
	_game_client._current_tick = _game_client._turn_length
	_game_client._timeslot_map[_game_client._current_tick] = [action]
	_game_client._do_tick()

	TestTool.compare(cast_count[0], test_case.expected_cast_count, "Spell events.")
	var expect_cast: bool = test_case.expected_cast_count > 0
	TestTool.compare(tower.get_mana() < mana_before, expect_cast, "Mana is spent.")
	TestTool.compare(tower.get_exp() > exp_before, expect_cast, "Exp is gained.")
	TestTool.compare(player.get_gold() > gold_before, expect_cast, "Gold is gained.")

	tower.remove_from_game()
	player._team = original_team
	team.free()
	_game_client._current_tick = original_tick
	_game_client._timeslot_map = original_timeslot_map


# Replaces real players with players which are used only by
# one test case
static func _setup_match(test_case: TestCaseGameOver) -> Array[Team]:
	_reset_game_client()
	Globals._wave_count = Constants.WAVE_COUNT_NEVERENDING if test_case.neverending else Constants.WAVE_COUNT_TRIAL

	var team_list: Array[Team] = []
	var player_list: Array[Player] = []

	for i in range(0, test_case.outcome_list.size()):
		var team: Team = Team.make(i)
		_team_scene_parent.add_child(team)
		team_list.append(team)

#		NOTE: player is not added to the tree because only
#		it's team is needed
		var player: Player = Player.make(i, -1, "")
		player._team = team
		player_list.append(player)

	PlayerManager._player_list = player_list

	for i in range(0, team_list.size()):
		_finish_game(team_list[i], test_case.outcome_list[i])

	return team_list


static func _finish_game(team: Team, outcome: Outcome):
	var is_win: bool = outcome == Outcome.WIN || outcome == Outcome.WIN_THEN_LOSE
	if is_win:
		team._do_game_win()

	var is_lose: bool = outcome == Outcome.LOSE || outcome == Outcome.WIN_THEN_LOSE
	if is_lose:
		team.modify_lives(-team.get_lives_percent())


static func _remove_teams(team_list: Array[Team]):
	for player in PlayerManager.get_player_list():
		player.free()

	PlayerManager._player_list = []

	for team in team_list:
		team.free()


static func _reset_game_client():
	_game_client._ticks_after_game_over = 0
	_game_client._simulation_is_stopped = false


# Returns true if game time advanced
static func _do_tick() -> bool:
	var time_before: float = _game_client._game_time.get_time()
	_game_client._update_state()
	var time_after: float = _game_client._game_time.get_time()

	return time_after > time_before


static func _count_ticks_until_stop() -> int:
	for i in range(0, MAX_TICKS):
		if !_do_tick():
			TestTool.verify(!_do_tick(), "Time should not start again.")

			return i

	return FOREVER
