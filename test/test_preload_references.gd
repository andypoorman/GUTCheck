extends GutTest
## preload() references resolved BEFORE instrumentation must still execute
## the instrumented code. `const Target = preload(...)` holds the cached
## GDScript resource; instrumentation reloads that same object in place
## (reload(keep_state)), so the old reference sees the new bytecode. This
## pins that guarantee for the case that matters: test scripts and other
## out-of-scope scripts that preload a source script long before the pre-run
## hook instruments it.
##
## The fixtures live under res://test/isolated/, outside the
## res://test/resources/ tree that the facade tests instrument wholesale.

const TARGET := "res://test/isolated/preload/preload_target.gd"
const USER := "res://test/isolated/preload_user/preload_user.gd"

var _snapshot: Dictionary
var _target_source: String


func before_all():
	_target_source = FileAccess.get_file_as_string(TARGET)


func before_each():
	_restore_target()
	_snapshot = GUTCheckCollector.snapshot()
	GUTCheckCollector.unlock()
	GUTCheckCollector.clear()


func after_each():
	_restore_target()
	GUTCheckCollector.restore_snapshot(_snapshot)


## Put the cached target back to its on-disk source, so neither this file nor
## any other sees probes pointing at a registration that no longer exists.
func _restore_target() -> void:
	var script: GDScript = load(TARGET)
	if script.source_code != _target_source:
		script.source_code = _target_source
		script.reload(true)


func _instrument_target() -> int:
	var gc := GUTCheck.new()
	gc.load_config()
	gc._config["source_dirs"] = ["res://test/isolated/preload/"]
	gc._config["exclude_patterns"] = []
	gc.instrument_scripts()
	var paths := GUTCheckCollector.get_script_paths()
	for sid: int in paths:
		if paths[sid] == TARGET:
			return sid
	return -1


func _hits_on(sid: int, line: int) -> int:
	var map = GUTCheckCollector.get_script_maps()[sid]
	var hits: PackedInt32Array = GUTCheckCollector.get_hits()[sid]
	var ctx := GUTCheckCoverageComputer.build_script_context(map, hits)
	return GUTCheckCoverageComputer.get_line_hit_count(line, ctx.line_probes, hits, ctx.branch_line_hits)


func test_preload_resolved_before_instrumentation_records_coverage():
	# Resolve the preload and run through it BEFORE instrumenting, so the
	# user script's constant and compiled call sites predate the reload.
	var user: GDScript = load(USER)
	assert_eq(user.call_static(3), 6, "precondition")
	assert_eq(user.call_instance(), 7, "precondition")

	var sid := _instrument_target()
	assert_gt(sid, -1, "target instrumented and registered")
	assert_eq(GUTCheckCollector.get_skipped_paths(), [] as Array[String])

	assert_eq(user.call_static(3), 6, "behaviour unchanged")
	assert_eq(user.call_static(0), 0)
	assert_eq(user.call_instance(), 7)
	# Stop collecting before calling GUTCheck's own helpers: under
	# self-coverage they are instrumented too, and instrument_scripts() just
	# cleared their registrations, so a live probe in them would error.
	GUTCheckCollector.disable()

	assert_eq(_hits_on(sid, 8), 2, "static func if-header ran via the old preload twice")
	assert_eq(_hits_on(sid, 9), 1, "true branch body")
	assert_eq(_hits_on(sid, 10), 1, "fall-through return")
	assert_eq(_hits_on(sid, 14), 1, "instance method via preload")


func test_preload_constant_is_the_same_object_that_was_reloaded():
	var user: GDScript = load(USER)
	var before: GDScript = user.target_class()
	_instrument_target()
	assert_same(user.target_class(), before, "the const still names the same Script object")
	assert_same(before, load(TARGET), "...which is the cached resource GUTCheck reloaded")
	assert_string_contains(before.source_code, "GUTCheckCollector.", "and it now holds the instrumented source")
