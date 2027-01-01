extends GutTest
## Tests for instrumenting scripts that have live instances (autoload
## singletons, or anything instantiated before the pre-run hook fires).
## _reload_file uses reload(keep_state = true), which swaps in the
## instrumented code while preserving the instances: members keep their
## values, and the instances execute the instrumented source afterwards, so
## their coverage is recorded. Verified against real project-settings
## autoloads on Godot 4.7.
##
## The one situation that still cannot be instrumented — a script with a
## function currently on the call stack — is covered in
## test_skipped_scripts.gd.

const LIVE_TARGET := "res://test/resources/live/live_instance_target.gd"
const STATIC_TARGET := "res://test/resources/statics/static_state_target.gd"
const REUSE_TARGET := "res://test/resources/reuse/reuse_probe_target.gd"

var _snapshot: Dictionary
var _live_target_source: String
var _reuse_target_source: String
var _static_target_source: String


func before_all():
	var file := FileAccess.open(LIVE_TARGET, FileAccess.READ)
	_live_target_source = file.get_as_text()
	file.close()
	file = FileAccess.open(REUSE_TARGET, FileAccess.READ)
	_reuse_target_source = file.get_as_text()
	file.close()
	_static_target_source = FileAccess.get_file_as_string(STATIC_TARGET)


func before_each():
	_snapshot = GUTCheckCollector.snapshot()
	GUTCheckCollector.unlock()
	GUTCheckCollector.clear()


func after_each():
	# Un-instrument the cached fixture scripts so test order never matters:
	# a later test (or file) must not see a script whose embedded probes
	# point at registrations this file's snapshot restore wipes out.
	_restore_fixture(LIVE_TARGET, _live_target_source)
	_restore_fixture(STATIC_TARGET, _static_target_source)
	_restore_fixture(REUSE_TARGET, _reuse_target_source)
	GUTCheckCollector.restore_snapshot(_snapshot)


func _restore_fixture(path: String, original: String) -> void:
	var script: GDScript = load(path)
	if script.source_code != original:
		script.source_code = original
		script.reload(true)
	GUTCheckCollector.unmark_instrumented_source(path)


func _find_script_id(path: String) -> int:
	var paths := GUTCheckCollector.get_script_paths()
	for sid: int in paths:
		if paths[sid] == path:
			return sid
	return -1


func _count_nonzero(hits: PackedInt32Array) -> int:
	var nonzero := 0
	for h in hits:
		if h != 0:
			nonzero += 1
	return nonzero


# ===========================================================================
# End to end: a script with a live instance is instrumented, the instance
# survives with its state, and its calls are recorded as coverage
# ===========================================================================


func test_live_instance_script_is_instrumented_not_skipped():
	var keeper: RefCounted = load(LIVE_TARGET).new()
	keeper.increment()
	keeper.increment()
	assert_eq(keeper.counter, 2, "precondition: instance has state before instrumentation")

	var gc := GUTCheck.new()
	gc.load_config()
	gc._config["source_dirs"] = ["res://test/resources/live/"]
	gc._config["exclude_patterns"] = []
	gc.instrument_scripts()

	assert_does_not_have(gc.get_skipped_scripts(), LIVE_TARGET,
		"a live instance must no longer cause a skip")
	assert_eq(GUTCheckCollector.get_skipped_paths().size(), 0,
		"nothing should be marked skipped in the collector")

	var sid := _find_script_id(LIVE_TARGET)
	assert_ne(sid, -1, "script must be registered with the collector")

	# State was preserved through the keep_state reload, and the pre-existing
	# instance now executes the instrumented source: hits get recorded.
	assert_eq(keeper.counter, 2, "member state must survive the reload")
	assert_eq(keeper.increment(), 3, "live instance keeps working from its old state")
	assert_eq(keeper.describe(50), "big", "live instance executes instrumented code correctly")
	GUTCheckCollector.disable()

	if sid == -1:
		return
	var hits: PackedInt32Array = GUTCheckCollector.get_hits()[sid]
	assert_gt(_count_nonzero(hits), 0,
		"calls on the pre-existing instance must record coverage")


func test_live_instance_coverage_shows_in_report():
	var keeper: RefCounted = load(LIVE_TARGET).new()

	var gc := GUTCheck.new()
	gc.load_config()
	gc._config["source_dirs"] = ["res://test/resources/live/"]
	gc._config["exclude_patterns"] = []
	gc.instrument_scripts()

	keeper.increment()
	keeper.describe(5)
	keeper.sum_to(3)
	GUTCheckCollector.disable()

	var report := gc._build_coverage_report()
	var entry := {}
	for s in report.scripts:
		if s.path == LIVE_TARGET:
			entry = s
	assert_false(entry.is_empty(), "instrumented live script must appear in the report")
	if entry.is_empty():
		return
	assert_gt(entry.lines_hit, 0, "lines exercised through the live instance must count as hit")
	assert_gt(entry.line_pct, 0.0, "live script must no longer be pinned at 0%")


# ===========================================================================
# _reload_file unit level: live instances through the retry and restore paths
# ===========================================================================


func test_reload_file_instruments_script_with_live_instance():
	var src := "extends RefCounted\n\nfunc f() -> int:\n\treturn 1\n"
	var script := GDScript.new()
	script.source_code = src
	assert_eq(script.reload(), OK)
	# Kept in a local so it stays alive; not passed to any assert (GUT's
	# formatting of a non-resource script instance triggers an inst_to_dict
	# engine error).
	var inst: RefCounted = script.new()

	var path := "res://virtual_live_ok.gd"
	var result := GUTCheckInstrumenter.new().instrument(src, 7500, path)
	var gc := GUTCheck.new()
	gc.load_config()
	gc._reload_file({
		"path": path,
		"source": result.source,
		"original_source": src,
		"script": script,
		"script_id": 7500,
		"probe_count": result.probe_count,
		"script_map": result.script_map,
	})

	assert_does_not_have(gc.get_skipped_scripts(), path,
		"live-instance script must not be skipped")
	assert_eq(script.source_code, result.source,
		"instrumented source must stay in place after a successful reload")
	assert_eq(_find_script_id(path), 7500, "script must be registered")

	GUTCheckCollector.enable()
	assert_eq(inst.f(), 1, "pre-existing instance runs the instrumented code")
	GUTCheckCollector.disable()
	var hits: PackedInt32Array = GUTCheckCollector.get_hits().get(7500, PackedInt32Array())
	assert_gt(_count_nonzero(hits), 0, "the instance's call must record hits")


func test_reload_file_live_instance_compile_failure_recovers_conservatively():
	var src := "extends RefCounted\n\nfunc f() -> int:\n\treturn 3\n"
	var script := GDScript.new()
	script.source_code = src
	assert_eq(script.reload(), OK)
	var inst: RefCounted = script.new()
	assert_true(inst != null, "should create a live instance")

	# A non-addon path takes the conservative retry, which re-instruments the
	# original source — that compiles, so the retry's keep_state reload must
	# succeed despite the live instance. The broken first attempt prints an
	# engine parse error; that's expected here.
	var path := "res://virtual_live_retry.gd"
	var full := GUTCheckInstrumenter.new().instrument(src, 7600, path)
	var gc := GUTCheck.new()
	gc.load_config()
	gc._reload_file({
		"path": path,
		"source": "func broken(:\n",
		"original_source": src,
		"script": script,
		"script_id": 7600,
		"probe_count": full.probe_count,
		"script_map": full.script_map,
	})
	assert_engine_error("Parse Error")
	assert_push_warning("conservative instrumentation")

	assert_does_not_have(gc.get_skipped_scripts(), path,
		"conservative retry must rescue the live-instance script")
	assert_eq(_find_script_id(path), 7600, "script must be registered")

	GUTCheckCollector.enable()
	assert_eq(inst.f(), 3, "instance still works after the failed attempt and retry")
	GUTCheckCollector.disable()
	var hits: PackedInt32Array = GUTCheckCollector.get_hits().get(7600, PackedInt32Array())
	assert_gt(_count_nonzero(hits), 0, "retry instrumentation must record hits")


func test_reload_file_live_instance_unfixable_source_restores_and_skips():
	var src := "extends RefCounted\n\nfunc f() -> int:\n\treturn 4\n"
	var script := GDScript.new()
	script.source_code = src
	assert_eq(script.reload(), OK)
	var inst: RefCounted = script.new()
	assert_true(inst != null, "should create a live instance")

	# An addon-internal path skips the conservative retry, so a broken source
	# deterministically reaches the final restore branch — which must also
	# use keep_state, or the live instance would be left with a broken script.
	var path := "res://addons/gut_check/virtual_live_fail.gd"
	var full := GUTCheckInstrumenter.new().instrument(src, 7700, path)
	var gc := GUTCheck.new()
	gc.load_config()
	gc._reload_file({
		"path": path,
		"source": "func broken(:\n",
		"original_source": src,
		"script": script,
		"script_id": 7700,
		"probe_count": full.probe_count,
		"script_map": full.script_map,
	})
	assert_engine_error("Parse Error")
	assert_push_warning("Failed to compile")

	assert_has(gc.get_skipped_scripts(), path, "unfixable script should be skipped")
	assert_eq(script.source_code, src, "original source must be restored")
	assert_eq(inst.f(), 4, "live instance must still work after the rollback")
	var hits: PackedInt32Array = GUTCheckCollector.get_hits().get(7700, PackedInt32Array())
	assert_eq(hits.size(), full.probe_count, "skip must register zero-filled hits")
	assert_eq(_count_nonzero(hits), 0)


# ===========================================================================
# The executing-paths capture itself
# ===========================================================================


func test_capture_executing_script_paths_sees_the_whole_stack():
	var keeper: RefCounted = load(LIVE_TARGET).new()
	var paths: Dictionary = keeper.run_while_executing(
		func(): return GUTCheck.new()._capture_executing_script_paths())
	assert_true(paths.has(LIVE_TARGET),
		"capture must see the fixture frame below the callback")
	assert_true(paths.has("res://test/test_live_instrumentation.gd"),
		"capture must see this test script's frames")


# ===========================================================================
# Static variables keep their values through instrumentation
# ===========================================================================


func test_static_variables_survive_instrumentation():
	var script: GDScript = load(STATIC_TARGET)
	script.total = 0
	script.names.clear()
	script.add(40)
	script.remember("before")

	var gc := GUTCheck.new()
	gc.load_config()
	gc._config["source_dirs"] = ["res://test/resources/statics/"]
	gc._config["exclude_patterns"] = []
	gc.instrument_scripts()

	assert_does_not_have(gc.get_skipped_scripts(), STATIC_TARGET)
	assert_eq(script.total, 40, "static int must keep its value through the reload")
	assert_eq(script.names, ["before"] as Array[String],
		"static array must keep its contents through the reload")
	assert_eq(script.add(2), 42, "instrumented static func continues from the old value")
	GUTCheckCollector.disable()

	var sid := _find_script_id(STATIC_TARGET)
	assert_ne(sid, -1, "script must be registered with the collector")
	if sid == -1:
		return
	assert_gt(_count_nonzero(GUTCheckCollector.get_hits()[sid]), 0,
		"the call after instrumentation must record coverage")


# ===========================================================================
# Facade reuse: instrument_scripts() must be callable more than once on one
# instance. It nulls the pipeline for phase 2, so a second call previously
# wiped the collector and then null-crashed in _prepare_file, leaving an
# empty-but-"successful" export.
# ===========================================================================


func test_instrument_scripts_can_run_twice_on_one_instance():
	var gc := GUTCheck.new()
	gc.load_config()
	gc._config["source_dirs"] = ["res://test/resources/live/"]
	gc._config["exclude_patterns"] = []
	gc.instrument_scripts()
	GUTCheckCollector.disable()
	assert_ne(_find_script_id(LIVE_TARGET), -1, "first run must register the script")

	gc.instrument_scripts()
	GUTCheckCollector.disable()
	var sid := _find_script_id(LIVE_TARGET)
	assert_ne(sid, -1, "second run on the same instance must register the script again")
	assert_eq(GUTCheckCollector.get_skipped_paths().size(), 0,
		"a clean re-run must not report skips")
	if sid == -1:
		return

	# The second run's instrumentation must be live: new instances record
	# hits against the re-registered script id.
	var keeper: RefCounted = load(LIVE_TARGET).new()
	GUTCheckCollector.enable()
	keeper.increment()
	GUTCheckCollector.disable()
	var hits: PackedInt32Array = GUTCheckCollector.get_hits()[sid]
	assert_gt(_count_nonzero(hits), 0, "second-run probes must record coverage")


func test_second_run_shadows_scripts_dropped_from_selection():
	var gc := GUTCheck.new()
	gc.load_config()
	gc._config["source_dirs"] = ["res://test/resources/live/"]
	gc._config["exclude_patterns"] = []
	gc.instrument_scripts()
	GUTCheckCollector.disable()
	var old_sid := _find_script_id(LIVE_TARGET)
	assert_ne(old_sid, -1, "first run must register the live script")
	var keeper: RefCounted = load(LIVE_TARGET).new()

	# The second run selects a different directory, dropping the
	# still-instrumented live script from coverage.
	gc._config["source_dirs"] = ["res://test/resources/reuse/"]
	gc.instrument_scripts()

	assert_eq(_find_script_id(LIVE_TARGET), -1,
		"the dropped script must not be part of the second run's report")
	var new_sid := _find_script_id(REUSE_TARGET)
	assert_ne(new_sid, -1, "second run must register the newly selected script")
	assert_ne(new_sid, old_sid, "script ids must never collide across runs")

	# The dropped script's instance still executes probes compiled with the
	# old id; they must land in a shadow array, not in a missing id or the
	# newly selected script's counters.
	keeper.increment()
	keeper.describe(50)
	GUTCheckCollector.disable()

	assert_true(GUTCheckCollector.get_hits().has(old_sid),
		"the old id must keep a backing array for the dropped script's probes")
	if GUTCheckCollector.get_hits().has(old_sid):
		assert_gt(_count_nonzero(GUTCheckCollector.get_hits()[old_sid]), 0,
			"the dropped script's probes must land in the shadow array")
	if new_sid != -1:
		assert_eq(_count_nonzero(GUTCheckCollector.get_hits()[new_sid]), 0,
			"nothing may leak into the newly selected script's counters")

	var lcov := GUTCheckLcovExporter.new().generate_lcov()
	assert_false(lcov.contains("live_instance_target"),
		"the shadow registration must stay out of exports")
