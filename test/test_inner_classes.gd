extends GutTest
## Scripts with inner classes used to be the riskiest case: a plain reload()
## gave the inner class a new type identity, breaking typed references
## elsewhere (`func f(x: Outer.Item)`), so the README told users to move
## inner classes into their own files. Since instrumentation reloads with
## keep_state (see test_live_instrumentation.gd), the inner class keeps its
## identity. This pins that end to end: an instance created before
## instrumentation, a typed parameter and a typed return in an
## uninstrumented script all keep working, and the inner class's method is
## measured.

const OUTER := "res://test/isolated/inner/inner_outer.gd"
const USER := "res://test/isolated/inner_user/inner_user.gd"

var _snapshot: Dictionary
var _outer_source: String


func before_all():
	_outer_source = FileAccess.get_file_as_string(OUTER)


func before_each():
	_restore_outer()
	_snapshot = GUTCheckCollector.snapshot()
	GUTCheckCollector.unlock()
	GUTCheckCollector.clear()


func after_each():
	_restore_outer()
	GUTCheckCollector.restore_snapshot(_snapshot)


func _restore_outer() -> void:
	var script: GDScript = load(OUTER)
	if script.source_code != _outer_source:
		script.source_code = _outer_source
		script.reload(true)


func _instrument_outer() -> int:
	var gc := GUTCheck.new()
	gc.load_config()
	gc._config["source_dirs"] = ["res://test/isolated/inner/"]
	gc._config["exclude_patterns"] = []
	gc.instrument_scripts()
	var paths := GUTCheckCollector.get_script_paths()
	for sid: int in paths:
		if paths[sid] == OUTER:
			return sid
	return -1


## Hits of the first probe on [param line], read straight from the collector
## arrays (no GUTCheck helpers: under self-coverage they are instrumented and
## instrument_scripts() just cleared their registrations).
func _raw_line_hits(sid: int, line: int) -> int:
	var map = GUTCheckCollector.get_script_maps()[sid]
	var hits: PackedInt32Array = GUTCheckCollector.get_hits()[sid]
	var best := -1
	for pid: int in map.probe_to_line:
		if map.probe_to_line[pid] == line and (best < 0 or pid < best):
			best = pid
	return hits[best] if best >= 0 else -1


func test_inner_class_identity_survives_instrumentation():
	var outer: GDScript = load(OUTER)
	var user: GDScript = load(USER)
	var item_class = outer.Item
	var early = outer.make(3)
	assert_eq(user.read(early), 6, "precondition")

	var sid := _instrument_outer()
	assert_gt(sid, -1, "instrumented and registered")
	assert_eq(GUTCheckCollector.get_skipped_paths(), [] as Array[String], "not rolled back")
	assert_true(outer.source_code.contains("GUTCheckCollector."), "holds instrumented source")

	assert_same(outer.Item, item_class, "inner class keeps its identity")
	assert_true(is_instance_of(early, outer.Item), "pre-existing instance still is-a Item")
	assert_eq(user.read(early), 6, "typed param accepts a pre-instrumentation instance")
	assert_eq(user.read(outer.make(0)), 0, "and a new one")
	assert_eq(user.make_typed().doubled(), 2, "typed return still works")
	GUTCheckCollector.disable()

	# doubled(): line 10 if-header ran 3 times; true body (11) twice; line 12 once.
	assert_eq(_raw_line_hits(sid, 10), 3, "inner method if-header")
	assert_eq(_raw_line_hits(sid, 11), 2, "inner method true body")
	assert_eq(_raw_line_hits(sid, 12), 1, "inner method fall-through")
