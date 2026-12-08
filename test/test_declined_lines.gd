extends GutTest
## A line GUTCheck could not instrument must be EXCLUDED from coverage, never
## reported as a permanent zero. Found by the differential fuzz suite: under the
## conservative retry, every `for` header in the file was left raw but still
## emitted a `DA:<line>,0` record, so typed-loop files showed loops that could
## never be covered.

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


func test_conservative_for_headers_get_no_da_record():
	var result := Harness.instrument(SOURCE, 7101, true)
	var script := Harness.compile(result.source)
	assert_not_null(script, "conservative instrumentation compiles")
	var xs: Array[int] = [1, 2]
	GUTCheckCollector.enable()
	assert_eq(script.new().go(xs), 6)
	GUTCheckCollector.disable()
	Harness.handle_tracked_errors(self)

	var da := Harness.da_lines(result, 7101)
	assert_false(da.has(5), "raw typed for-header must be excluded, not DA 0")
	assert_false(da.has(8), "raw untyped for-header must be excluded, not DA 0")
	assert_eq(da.get(6), 2, "typed loop body still measured")
	assert_eq(da.get(9), 2, "untyped loop body still measured")


func test_excluded_lines_drop_out_of_the_summary_denominator():
	var result := Harness.instrument(SOURCE, 7102, true)
	Harness.handle_tracked_errors(self)
	var hits: PackedInt32Array = GUTCheckCollector.get_hits()[7102]
	var report := GUTCheckCoverageComputer.compute_script_coverage(result.script_map, hits)
	# Lines 4,6,7,9,10 are measurable; the two raw for-headers are not.
	assert_eq(report.lines_found, 5)
	assert_false(report.uncovered_lines.has(5))
	assert_false(report.uncovered_lines.has(8))


func test_lcov_has_no_record_for_excluded_lines():
	var result := Harness.instrument(SOURCE, 7103, true)
	Harness.handle_tracked_errors(self)
	var lcov := GUTCheckLcovExporter.new().generate_lcov()
	assert_false(lcov.contains("DA:5,"), "no DA for raw typed for-header")
	assert_false(lcov.contains("DA:8,"), "no DA for raw untyped for-header")
	assert_true(lcov.contains("DA:6,"), "body lines still exported")
	assert_gt(result.probe_count, 0)


func test_normal_pass_keeps_instrumented_for_headers():
	# Without the conservative retry the untyped header is instrumented and
	# must keep its DA record.
	var src := "extends RefCounted\n\nfunc go() -> int:\n\tvar t := 0\n\tfor i in range(3):\n\t\tt += i\n\treturn t\n"
	var result := Harness.instrument(src, 7104)
	var script := Harness.compile(result.source)
	GUTCheckCollector.enable()
	assert_eq(script.new().go(), 3)
	GUTCheckCollector.disable()
	assert_eq(Harness.da_lines(result, 7104).get(5), 1, "for header reached once")
