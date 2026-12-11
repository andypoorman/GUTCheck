extends RefCounted
## Fixture for test_preload_references.gd: NOT instrumented. Its preload()
## constant is resolved when this script is first loaded — before
## instrumentation, which is the case the README was unsure about.

const Target = preload("res://test/isolated/preload/preload_target.gd")


static func call_static(x: int) -> int:
	return Target.static_value(x)


static func call_instance() -> int:
	return Target.new().value()


static func target_class() -> GDScript:
	return Target
