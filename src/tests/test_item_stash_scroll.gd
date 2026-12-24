class_name TestItemStashScroll extends Node

# Tests that the item stash keeps its scroll position when
# items change and resets it when a filter changes.
#
# Enable by adding "config/run_test_item_stash_scroll=true"
# to override.cfg

enum Change {
	ADD_ITEM,
	REMOVE_ITEM,
	RARITY_FILTER,
	ITEM_TYPE_FILTER,
	LOCK_FILTER,
}

# NOTE: needs to be enough items to make the stash scrollable
# while a filter is active
const ITEM_COUNT: int = 120
const SCROLL_POSITION: int = 100
const LAYOUT_DELAY: float = 0.1

static var _player: Player = null
static var _menu: ItemStashMenu = null
static var _item_id: int = 0


class TestCaseScroll extends TestTool.TestCase_base:
	var change: Change
	var scroll_is_kept: bool


	func _init(change_arg: Change, scroll_is_kept_arg: bool, description_arg: String):
		change = change_arg
		scroll_is_kept = scroll_is_kept_arg
		description = description_arg


static func run(hud: HUD, player: Player):
	TestItemStashScroll._player = player
	TestItemStashScroll._menu = hud._item_stash_menu

	var common_item_list: Array = ItemProperties.get_item_id_list().filter(
		func(id: int) -> bool:
			var is_regular: bool = ItemProperties.get_type(id) == ItemType.enm.REGULAR
			var is_common: bool = ItemProperties.get_rarity(id) == Rarity.enm.COMMON

			return is_regular && is_common
	)
	TestItemStashScroll._item_id = common_item_list[0]

	var item_stash: ItemContainer = player.get_item_stash()
	for i in range(0, ITEM_COUNT):
		var item: Item = Item.make(_item_id, player)
		item.toggle_horadric_lock()
		item_stash.add_item(item)

	_menu.show()

	await _test_change(Change.ADD_ITEM, true, "Item is added.")
	await _test_change(Change.REMOVE_ITEM, true, "Item is removed.")
	await _test_change(Change.RARITY_FILTER, false, "Rarity filter is changed.")
	await _test_change(Change.ITEM_TYPE_FILTER, false, "Item type filter is changed.")
	await _test_change(Change.LOCK_FILTER, false, "Lock filter is changed.")

	_menu.hide()
	TestTool.print_totals()


static func _test_change(change: Change, scroll_is_kept: bool, description: String):
	_reset_filters()

#	NOTE: need to wait for the scroll container to update its
#	size after filters change
	await _menu.get_tree().create_timer(LAYOUT_DELAY).timeout

	var test_case_list: Array[TestCaseScroll] = [TestCaseScroll.new(change, scroll_is_kept, description)]
	TestTool.run("item stash scroll", test_case_list, _run_test_case)


static func _run_test_case(test_case: TestCaseScroll):
	var scroll_container: ScrollContainer = _menu._item_scroll_container
	scroll_container.scroll_vertical = SCROLL_POSITION
	TestTool.compare(scroll_container.scroll_vertical, SCROLL_POSITION, "Stash should be scrollable.")

	var item_stash: ItemContainer = _player.get_item_stash()

	match test_case.change:
		Change.ADD_ITEM:
			item_stash.add_item(Item.make(_item_id, _player))
		Change.REMOVE_ITEM:
			var item: Item = item_stash.get_item_list().back()
			item_stash.remove_item(item)
			item.queue_free()
		Change.RARITY_FILTER:
			_get_filter_button(_menu._rarity_filter, 1).button_pressed = true
		Change.ITEM_TYPE_FILTER:
			_get_filter_button(_menu._item_type_filter_container, 2).button_pressed = true
		Change.LOCK_FILTER:
			_menu._lock_filter_button.button_pressed = true

	var expected_scroll: int = SCROLL_POSITION if test_case.scroll_is_kept else 0
	TestTool.compare(scroll_container.scroll_vertical, expected_scroll, "Scroll position.")


# Leaves only the item type filter active. It matches all
# items which are used in this test.
# NOTE: a filter must be active because without one the scroll
# position was never reset.
static func _reset_filters():
	_menu._lock_filter_button.button_pressed = false
	_get_filter_button(_menu._rarity_filter, 0).button_pressed = true
	_get_filter_button(_menu._item_type_filter_container, 1).button_pressed = true


static func _get_filter_button(filter: Node, index: int) -> Button:
	return filter.get_child(index) as Button
