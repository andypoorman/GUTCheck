extends RefCounted
## Fixture for test_inner_classes.gd: NOT instrumented. Holds typed
## references to the instrumented script's inner class.

const Outer = preload("res://test/isolated/inner/inner_outer.gd")


static func read(item: Outer.Item) -> int:
	return item.doubled()


static func make_typed() -> Outer.Item:
	return Outer.Item.new()
