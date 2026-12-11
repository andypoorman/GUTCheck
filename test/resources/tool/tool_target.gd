@tool
extends RefCounted
## Fixture for test_tool_scripts.gd: a @tool script, which GUTCheck leaves out
## of coverage unless instrument_tool_scripts is on.


func value() -> int:
	return 42
