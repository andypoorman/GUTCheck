extends RefCounted
## Fixture for test_preload_references.gd: the script that gets instrumented.
## Another script (preload_user.gd, outside source_dirs) holds it through a
## const preload() that was resolved BEFORE instrumentation ran.


static func static_value(x: int) -> int:
	if x > 0:
		return x * 2
	return 0


func value() -> int:
	return 7
