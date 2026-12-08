extends GutTest
## @tool scripts also run inside the editor, so instrumenting them by default
## would put probe calls into editor-time code. GUTCheck leaves them out of
## coverage unless "instrument_tool_scripts" is true. They are not "skipped"
## (no 0% entry, no fail_on_skipped failure): leaving them out is configured
## behaviour, like an exclude pattern.

const TOOL_DIR := "res://test/resources/tool/"
const TOOL_PATH := "res://test/resources/tool/tool_target.gd"

var _snapshot: Dictionary


func before_each():
	_snapshot = GUTCheckCollector.snapshot()
	GUTCheckCollector.unlock()
	GUTCheckCollector.clear()


func after_each():
	GUTCheckCollector.restore_snapshot(_snapshot)


func _gc(include_tool: bool) -> GUTCheck:
	var gc := GUTCheck.new()
	gc.load_config()
	gc._config["source_dirs"] = [TOOL_DIR]
	gc._config["exclude_patterns"] = []
	gc._config["instrument_tool_scripts"] = include_tool
	return gc


func test_tool_scripts_left_out_by_default():
	var gc := _gc(false)
	gc.instrument_scripts()
	assert_eq(gc.get_tool_scripts(), [TOOL_PATH] as Array[String])
	assert_false(GUTCheckCollector.get_script_paths().values().has(TOOL_PATH), "not registered")
	assert_eq(gc.get_skipped_scripts(), [] as Array[String], "not counted as skipped")


func test_tool_scripts_instrumented_when_opted_in():
	var gc := _gc(true)
	gc.instrument_scripts()
	assert_eq(gc.get_tool_scripts(), [] as Array[String])
	assert_true(GUTCheckCollector.get_script_paths().values().has(TOOL_PATH), "registered")


func test_default_config_has_the_option_off():
	assert_eq(GUTCheck.DEFAULT_CONFIG.instrument_tool_scripts, false)
