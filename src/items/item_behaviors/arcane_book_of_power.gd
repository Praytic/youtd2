extends ItemBehavior


func on_consume():
	var player: Player = item.get_player()
	var observing: bool = not SimBus.arcane_book_tomes_awarded.get_connections().is_empty()
	var tomes_before: int = 0
	if observing:
		tomes_before = player.get_tomes()

	player.add_tomes(8)

	if observing:
		SimBus.arcane_book_tomes_awarded.emit(player.get_id(), item.get_uid(), tomes_before, player.get_tomes())
