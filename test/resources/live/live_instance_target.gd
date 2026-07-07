extends RefCounted
## Fixture for the skipped-script regression tests. Tests hold a live
## instance of this script while instrumenting, which makes reload() fail
## with ERR_ALREADY_IN_USE — the same failure mode as an autoload singleton.

var counter := 0


func increment() -> int:
	counter += 1
	return counter


func describe(value: int) -> String:
	if value > 10:
		return "big"
	elif value > 0:
		return "small"
	else:
		return "non-positive"


func sum_to(n: int) -> int:
	var total := 0
	for i in range(n):
		total += i
	return total


func reset() -> void:
	counter = 0
