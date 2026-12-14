extends GutTest
## Regression tests for the coverage-inflation defect cluster: scripts that
## fail instrumentation must still be registered with the collector at 0%
## covered (zero-filled hits) so the summary, the LCOV export, and the
## coverage gate all count them. Previously they vanished from all output,
## so every skip inflated the reported percentage.
##
## The end-to-end skip trigger here is a script with a function on the call
## stack during instrumentation (the situation of a user-written hook
## script) — reloading such a script would corrupt the VM, so _reload_file
## refuses it. Scripts that merely have live instances (autoloads) are no
## longer skipped; see test_live_instrumentation.gd. Also covers the
## fail_on_skipped gate flag.

const LIVE_TARGET := "res://test/resources/live/live_instance_target.gd"

var _snapshot: Dictionary


func before_each():
	_snapshot = GUTCheckCollector.snapshot()
	GUTCheckCollector.unlock()
	GUTCheckCollector.clear()


func after_each():
	GUTCheckCollector.restore_snapshot(_snapshot)


# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

## Instrument the live/ resource dir from a callback invoked by the target
## script itself, so the target has a frame on the call stack — forcing the
## currently-executing skip path end to end, exactly like a user-written
## hook script that sits inside source_dirs.
## Returns the instance; callers must hold it for the duration of the test.
func _instrument_while_target_executing(gc: GUTCheck) -> RefCounted:
	var keeper: RefCounted = load(LIVE_TARGET).new()
	gc.load_config()
	gc._config["source_dirs"] = ["res://test/resources/live/"]
	gc._config["exclude_patterns"] = []
	keeper.run_while_executing(func(): gc.instrument_scripts())
	# instrument_scripts() enabled collection, but before_each wiped the
	# suite's real self-coverage registrations — disable so probes in
	# instrumented addon code don't index missing script ids while we assert.
	GUTCheckCollector.disable()
	assert_push_warning("currently executing",
		"skip warning should diagnose the executing script, not a compile failure")
	return keeper


func _find_script_id(path: String) -> int:
	var paths := GUTCheckCollector.get_script_paths()
	for sid: int in paths:
		if paths[sid] == path:
			return sid
	return -1


func _find_report_entry(report: Dictionary, path: String) -> Dictionary:
	for s in report.scripts:
		if s.path == path:
			return s
	return {}


func _count_nonzero(hits: PackedInt32Array) -> int:
	var nonzero := 0
	for h in hits:
		if h != 0:
			nonzero += 1
	return nonzero


## Register a script through the real pipeline (no live reload) and hit
## every probe so it reads as fully covered.
func _register_fully_covered(path: String, script_id: int) -> void:
	var file := FileAccess.open(path, FileAccess.READ)
	assert_not_null(file, "Should be able to read %s" % path)
	if file == null:
		return
	var source := file.get_as_text()
	file.close()

	var result := GUTCheckInstrumenter.new().instrument(source, script_id, path)
	assert_not_null(result, "Instrumentation should succeed for %s" % path)
	if result == null:
		return
	GUTCheckCollector.register_script(script_id, path, result.probe_count, result.script_map)
	GUTCheckCollector.enable()
	for i in range(result.probe_count):
		GUTCheckCollector.hit(script_id, i)
	GUTCheckCollector.disable()


# ===========================================================================
# End to end: a currently-executing script is skipped but still counted
# ===========================================================================


func test_executing_script_is_skipped_and_registered_zero_filled():
	var gc := GUTCheck.new()
	var keeper := _instrument_while_target_executing(gc)
	assert_not_null(keeper)

	assert_has(gc.get_skipped_scripts(), LIVE_TARGET,
		"script on the call stack should be reported as skipped")

	var sid := _find_script_id(LIVE_TARGET)
	assert_ne(sid, -1, "skipped script must still be registered with the collector")
	if sid == -1:
		return

	var hits: PackedInt32Array = GUTCheckCollector.get_hits()[sid]
	assert_gt(hits.size(), 0, "skipped script should have probe slots allocated")
	assert_eq(_count_nonzero(hits), 0, "skipped script hits must be zero-filled")


func test_skipped_script_appears_in_report_as_zero_percent():
	var gc := GUTCheck.new()
	var keeper := _instrument_while_target_executing(gc)
	assert_not_null(keeper)

	var report := gc._build_coverage_report()
	var entry := _find_report_entry(report, LIVE_TARGET)
	assert_false(entry.is_empty(), "skipped script must appear in the coverage report")
	if entry.is_empty():
		return
	assert_gt(entry.lines_found, 0, "skipped script should contribute its real line count")
	assert_eq(entry.lines_hit, 0, "skipped script should have no lines hit")
	assert_eq(entry.line_pct, 0.0, "skipped script should read as 0% covered")


func test_skipped_script_appears_in_lcov_with_zero_hits():
	var gc := GUTCheck.new()
	var keeper := _instrument_while_target_executing(gc)
	assert_not_null(keeper)

	# The live/ dir contains only the skipped script, so the tracefile has
	# exactly one record.
	var content := GUTCheckLcovExporter.new().generate_lcov()
	assert_string_contains(content, "live_instance_target.gd",
		"skipped script must appear in the LCOV export")
	assert_string_contains(content, "LH:0",
		"skipped script's LCOV record should show zero lines hit")
	assert_false(content.contains("LF:0"),
		"skipped script's LCOV record should have a real line count")


func test_skipped_script_deflates_total_coverage_and_gate():
	# The reproduced inflation scenario: 1 fully covered file + 1 skipped file
	# used to report 100% and pass any gate because the skipped file vanished.
	var gc := GUTCheck.new()
	var keeper := _instrument_while_target_executing(gc)
	assert_not_null(keeper)

	_register_fully_covered("res://test/resources/coverage_target.gd", 7300)

	var report := gc._build_coverage_report()
	var covered := _find_report_entry(report, "res://test/resources/coverage_target.gd")
	var skipped := _find_report_entry(report, LIVE_TARGET)
	assert_false(covered.is_empty())
	assert_false(skipped.is_empty())
	if covered.is_empty() or skipped.is_empty():
		return

	assert_eq(report.total_lines_found, covered.lines_found + skipped.lines_found,
		"the total line denominator must include the skipped script")
	assert_lt(report.total_line_pct, 100.0,
		"a skipped script must lower the total instead of vanishing")

	# The gate must see the deflated total. With the old behavior the report
	# said 100% and any target passed.
	var gc2 := GUTCheck.new()
	gc2.load_config()
	gc2._config["coverage_target"] = 99.0
	assert_false(gc2.is_coverage_passing(),
		"the coverage gate must count skipped scripts in the denominator")


# ===========================================================================
# _reload_file failure paths (unit level, in-memory scripts)
# ===========================================================================


func test_reload_file_executing_script_registers_zero_and_keeps_source():
	var src := "extends RefCounted\n\nfunc f() -> int:\n\treturn 1\n"
	var script := GDScript.new()
	script.source_code = src
	assert_eq(script.reload(), OK)

	var path := "res://virtual_executing_target.gd"
	var result := GUTCheckInstrumenter.new().instrument(src, 7100, path)
	var gc := GUTCheck.new()
	gc.load_config()
	# Passing the path in executing_paths simulates the script having a frame
	# on the call stack; the guard must refuse before any reload is attempted,
	# so no engine error is printed and the source is never replaced.
	gc._reload_file({
		"path": path,
		"source": result.source,
		"original_source": src,
		"script": script,
		"script_id": 7100,
		"probe_count": result.probe_count,
		"script_map": result.script_map,
	}, {path: true})
	assert_push_warning("currently executing")

	assert_has(gc.get_skipped_scripts(), path,
		"executing script should be reported as skipped")
	assert_eq(script.source_code, src,
		"source must be untouched — the guard fires before any reload")
	assert_eq(_find_script_id(path), 7100,
		"executing script must still be registered with the collector")
	var hits: PackedInt32Array = GUTCheckCollector.get_hits().get(7100, PackedInt32Array())
	assert_eq(hits.size(), result.probe_count, "hit array should match the probe count")
	assert_eq(_count_nonzero(hits), 0)


func test_reload_file_compile_failure_registers_zero_and_restores_source():
	var src := "extends RefCounted\n\nfunc f() -> int:\n\treturn 2\n"
	var script := GDScript.new()
	script.source_code = src
	assert_eq(script.reload(), OK)

	# An addon-internal path skips the conservative retry, so a broken source
	# deterministically reaches the final failure branch. The reload of the
	# broken source prints engine parse errors; that's expected here.
	var path := "res://addons/gut_check/virtual_compile_fail.gd"
	var result := GUTCheckInstrumenter.new().instrument(src, 7200, path)
	var gc := GUTCheck.new()
	gc.load_config()
	gc._reload_file({
		"path": path,
		"source": "func broken(:\n",
		"original_source": src,
		"script": script,
		"script_id": 7200,
		"probe_count": result.probe_count,
		"script_map": result.script_map,
	})
	assert_engine_error("Parse Error")
	assert_push_warning("Failed to compile")

	assert_has(gc.get_skipped_scripts(), path,
		"compile-failed script should be reported as skipped")
	assert_eq(script.source_code, src,
		"original source must be restored after the failed reload")
	assert_eq(_find_script_id(path), 7200,
		"compile-failed script must still be registered with the collector")
	var hits: PackedInt32Array = GUTCheckCollector.get_hits().get(7200, PackedInt32Array())
	assert_eq(hits.size(), result.probe_count)
	assert_eq(_count_nonzero(hits), 0)


# ===========================================================================
# fail_on_skipped gate flag
# ===========================================================================


func test_fail_on_skipped_gate_sees_skips_from_a_fresh_instance():
	# The post-run hook builds its own GUTCheck, so the gate must read skip
	# state from the collector, not from the instance that instrumented.
	var gc := GUTCheck.new()
	var keeper := _instrument_while_target_executing(gc)
	assert_not_null(keeper)

	var gc2 := GUTCheck.new()
	gc2.load_config()
	gc2._config["coverage_target"] = 0.0

	gc2._config["fail_on_skipped"] = true
	assert_false(gc2.is_coverage_passing(),
		"fail_on_skipped should fail the gate when a script was skipped")
	var failures := gc2.gate_failures()
	assert_eq(failures.size(), 1)
	if failures.size() == 1:
		assert_string_contains(failures[0], "fail_on_skipped")

	gc2._config["fail_on_skipped"] = false
	assert_true(gc2.is_coverage_passing(),
		"skips should not fail the gate when fail_on_skipped is off (default)")


func test_fail_on_skipped_passes_when_nothing_skipped():
	var gc := GUTCheck.new()
	gc.load_config()
	gc._config["coverage_target"] = 0.0
	gc._config["fail_on_skipped"] = true
	assert_true(gc.is_coverage_passing(),
		"fail_on_skipped with no skips should pass")
	assert_eq(gc.gate_failures().size(), 0)
