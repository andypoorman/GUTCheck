extends RefCounted
## Fixture for test_inner_classes.gd: a script with an inner class that other
## scripts reference by type.


class Item:
	var amount := 1

	func doubled() -> int:
		if amount > 0:
			return amount * 2
		return 0


static func make(amount: int) -> Item:
	var item := Item.new()
	item.amount = amount
	return item
