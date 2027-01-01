extends GutTest
## Two related guarantees:
##
## 1. A `for` loop whose element type must be preserved (its body holds a
##    `:=`, or the file is on the conservative retry) is still measured: its header gets a plain line probe in front
##    (`hit(s,p);for x in typed:`), so the header reports how often the loop
##    was reached, and the loop variable keeps its type. Only the
##    empty/non-empty branch pair is unmeasurable and is dropped.
##
## 2. Any line GUTCheck could not instrument at all is EXCLUDED from coverage,
##    never reported as a permanent zero. (Found by the differential fuzz
##    suite: under the conservative retry, raw `for` headers used to emit
##    `DA:<line>,0`.)

const Harness = preload("res://test/support/coverage_harness.gd")

const SOURCE := """extends RefCounted

func go(xs: Array[int]) -> int:
	var total := 0
	for x in xs:
		var y := x + 1
		total += y
	for i in range(2):
		total += i
	return total
"""

var _snapshot: Dictionary


func before_each():
	_snapshot = GUTCheckCollector.snapshot()
	GUTCheckCollector.unlock()
	GUTCheckCollector.clear()


func after_each():
	GUTCheckCollector.restore_snapshot(_snapshot)


func test_normal_pass_front_probes_only_the_inferring_loop():
	# Wrapping the first loop's iterable would widen `x` to Variant and break
	# `var y := x + 1`, so that loop alone gets the front probe. The second
	# loop has no `:=` in its body and keeps its wrapper and branch pair.
	var result := Harness.instrument(SOURCE, 7100)
	var script := Harness.compile(result.source)
	assert_not_null(script, "normal pass compiles without the conservative retry")
	var src_lines: PackedStringArray = result.source.split("\n")
	assert_string_ends_with(src_lines[4], ";for x in xs:", "inferring loop: iterable left untouched")
	assert_string_contains(src_lines[7], "for i in GUTCheckCollector.", "plain loop: iterable still wrapped")

	var xs: Array[int] = [1, 2]
	GUTCheckCollector.enable()
	assert_eq(script.new().go(xs), 6)
	script.new().go([] as Array[int])
	GUTCheckCollector.disable()
	Harness.handle_tracked_errors(self)

	var da := Harness.da_lines(result, 7100)
	assert_eq(da.get(5), 2, "inferring for-header reached twice")
	assert_eq(da.get(6), 2, "inferring loop body ran twice in total")
	assert_eq(da.get(8), 2, "plain for-header reached twice")
	assert_eq(Harness.branch_hits(result, 7100, 5), [] as Array[int],
		"inferring loop: branch pair dropped, not zero")
	assert_eq(Harness.branch_hits(result, 7100, 8), [2, 0] as Array[int],
		"plain loop: entered twice, never empty")


func test_inferring_loop_emits_no_declined_warning():
	Harness.instrument(SOURCE, 7103)
	assert_push_warning_count(0, "leaving out an inferring loop's branch pair is expected, not a warning")


func test_inline_body_inference_is_front_probed():
	var source := "extends RefCounted\n\nfunc go(xs: Array[int]) -> int:\n\tvar total := 0\n\tfor x in xs: var y := x + 1; total += y\n\treturn total\n"
	var result := Harness.instrument(source, 7104)
	var script := Harness.compile(result.source)
	assert_not_null(script, "inline-body typed loop compiles on the normal pass")
	Harness.handle_tracked_errors(self)
	if script == null:
		return
	var xs: Array[int] = [1, 2]
	assert_eq(script.new().go(xs), 5)


func test_inference_after_the_loop_does_not_affect_it():
	var source := "extends RefCounted\n\nfunc go(xs: Array[int]) -> int:\n\tvar total := 0\n\tfor x in xs:\n\t\ttotal += x\n\n\t\t# still in the body\n\t\ttotal += 0\n\tvar doubled := total * 2\n\treturn doubled\n"
	var result := Harness.instrument(source, 7105)
	Harness.handle_tracked_errors(self)
	assert_string_contains(result.source.split("\n")[4], "for x in GUTCheckCollector.",
		"a `:=` after the loop body must not cost the loop its branch pair")


func test_conservative_for_headers_are_measured():
	var result := Harness.instrument(SOURCE, 7101, true)
	var script := Harness.compile(result.source)
	assert_not_null(script, "conservative instrumentation compiles")
	var xs: Array[int] = [1, 2]
	GUTCheckCollector.enable()
	assert_eq(script.new().go(xs), 6)
	script.new().go([] as Array[int])
	GUTCheckCollector.disable()
	Harness.handle_tracked_errors(self)

	var da := Harness.da_lines(result, 7101)
	assert_eq(da.get(5), 2, "typed for-header reached twice (once with an empty array)")
	assert_eq(da.get(8), 2, "untyped for-header reached twice")
	assert_eq(da.get(6), 2, "typed loop body ran twice in total")
	assert_eq(da.get(9), 4, "untyped loop body ran 2 x 2 times")
	assert_eq(Harness.branch_hits(result, 7101, 5), [] as Array[int],
		"empty/non-empty branch pair is unmeasurable without wrapping; dropped, not zero")


func test_conservative_header_is_a_separate_statement():
	var result := Harness.instrument(SOURCE, 7102, true)
	Harness.handle_tracked_errors(self)
	var line5: String = result.source.split("\n")[4]
	assert_string_starts_with(line5, "\tGUTCheckCollector.hit(7102,")
	assert_string_ends_with(line5, ";for x in xs:", "iterable left untouched")


func test_unmeasurable_lines_are_excluded_not_zero():
	# Drop every probe on line 7 to simulate a statement the wrappers declined,
	# then apply the instrumenter's exclusion pass.
	var src := "extends RefCounted\n\nfunc go() -> int:\n\tvar a := 1\n\tvar b := 2\n\treturn a + b\n"
	var result := Harness.instrument(src, 7103)
	var map: GUTCheckScriptMap = result.script_map
	for pid in map.probe_to_line.keys():
		if map.probe_to_line[pid] == 5:
			map.probe_to_line.erase(pid)
	map._mark_caches_dirty()
	GUTCheckInstrumenter.new()._exclude_unmeasurable_lines(map)

	assert_true(map.lines[5].excluded)
	assert_false(map.lines[4].excluded)
	var da := Harness.da_lines(result, 7103)
	assert_false(da.has(5), "declined line has no DA record")
	assert_true(da.has(4))
	var hits: PackedInt32Array = GUTCheckCollector.get_hits()[7103]
	var report := GUTCheckCoverageComputer.compute_script_coverage(map, hits)
	assert_eq(report.lines_found, 2, "declined line left out of the denominator")


func test_lines_measured_only_by_branches_are_not_excluded():
	var src := "extends RefCounted\n\nfunc go(c: bool) -> int:\n\tif c:\n\t\treturn 1\n\treturn 0\n"
	var result := Harness.instrument(src, 7104)
	assert_false(result.script_map.lines[4].excluded, "if-header has branch probes")
	assert_true(Harness.da_lines(result, 7104).has(4))
