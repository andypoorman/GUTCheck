extends RefCounted
## Fixture for the static-variable test in test_live_instrumentation.gd.
## Static state set before instrumentation must still be there afterwards,
## the same way an autoload that fills a static cache at startup expects.

static var total: int = 0
static var names: Array[String] = []


static func add(amount: int) -> int:
	total += amount
	return total


static func remember(name: String) -> void:
	names.append(name)
