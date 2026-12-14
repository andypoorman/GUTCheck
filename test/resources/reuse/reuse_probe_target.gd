extends RefCounted
## Fixture for facade-reuse tests: a second source directory to switch to,
## so the first run's scripts fall out of the selection.


func ping() -> int:
	return 1
