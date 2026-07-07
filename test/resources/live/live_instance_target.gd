extends RefCounted
## Fixture for the live-instance instrumentation tests. Tests hold a live
## instance of this script while instrumenting — the same situation as an
## autoload singleton at pre-run-hook time. Instrumentation reloads it with
## keep_state, so the instance survives and executes the instrumented code.
##
## run_while_executing() additionally puts this script ON THE CALL STACK
## during instrumentation — the situation of a user-written hook script —
## which must make instrumentation skip it (reloading would corrupt the VM).

var counter := 0


## Call back while this script's frame is on the call stack, so a callee
## that captures script backtraces sees this script as currently executing.
func run_while_executing(callable: Callable) -> Variant:
	return callable.call()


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
