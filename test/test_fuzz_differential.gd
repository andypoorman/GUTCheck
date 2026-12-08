extends GutTest
## Differential fuzz test: GUTCheck's coverage numbers vs. ground truth taken
## from the engine itself.
##
## program_generator.gd builds random-but-valid GDScript in which every simple
## statement appends its own line number to a trace array. Running the
## ORIGINAL program measures exactly how many times each line ran, with no
## GUTCheck involved. The same program is then instrumented, run with the same
## inputs, and every number GUTCheck reports is checked against that trace:
##
##   1. the instrumented program compiles (normal pass, or the conservative
##      retry — exactly what the real pipeline does)
##   2. it behaves identically: same trace, element for element
##   3. every trace line's DA hit count == how often the line really ran
##   4. compound headers: if/match/for hit == times reached, while hit ==
##      reached + iterations, and an if's TRUE branch == times its body ran
##
## Seeds: a fixed set runs on every CI build. To hunt for new bugs, set
## GUTCHECK_FUZZ_SEEDS=<count> (random seeds, printed on failure) or
## GUTCHECK_FUZZ_SEED=<n> to replay one.

const Harness = preload("res://test/support/coverage_harness.gd")
const Generator = preload("res://test/support/program_generator.gd")

const FIXED_SEED_COUNT := 60
const INPUTS := [0, 1, 2, 3, 4, 5]
const SID_BASE := 9000

var _snapshot: Dictionary


func before_each():
	_snapshot = GUTCheckCollector.snapshot()
	GUTCheckCollector.unlock()
	GUTCheckCollector.clear()


func after_each():
	GUTCheckCollector.restore_snapshot(_snapshot)


static func seeds() -> Array[int]:
	var one := OS.get_environment("GUTCHECK_FUZZ_SEED")
	if one != "":
		return [int(one)]
	var out: Array[int] = []
	var count_env := OS.get_environment("GUTCHECK_FUZZ_SEEDS")
	if count_env != "":
		var rng := RandomNumberGenerator.new()
		rng.randomize()
		for _i in range(int(count_env)):
			out.append(rng.randi())
		return out
	for s in range(FIXED_SEED_COUNT):
		out.append(s)
	return out


func _run_all(script: GDScript, functions: Array) -> Array:
	var trace: Array = []
	var obj = script.new()
	for fname in functions:
		for n in INPUTS:
			obj.call(fname, trace, n)
	return trace


## Runs one generated program through the whole check. Returns a list of
## mismatch descriptions (empty == pass) so one test can report every
## problem in a program at once.
func _check_program(seed_value: int, typed_loops: bool) -> Array[String]:
	var gen := Generator.new()
	gen.typed_loops = typed_loops
	var prog := gen.generate(seed_value)
	var source: String = prog.source
	var problems: Array[String] = []

	var plain := Harness.compile(source)
	if plain == null:
		return ["generator emitted invalid GDScript (generator bug)"]
	var truth := _run_all(plain, prog.functions)

	var sid := SID_BASE + (seed_value % 1000)
	var result := Harness.instrument(source, sid)
	var conservative := false
	var inst := Harness.compile(result.source)
	if inst == null:
		conservative = true
		GUTCheckCollector.clear()
		result = Harness.instrument(source, sid, true)
		inst = Harness.compile(result.source)
	if inst == null:
		return ["instrumented source does not compile, even conservatively"]

	GUTCheckCollector.enable()
	var observed := _run_all(inst, prog.functions)
	GUTCheckCollector.disable()

	if observed != truth:
		problems.append("behaviour changed: trace differs from the uninstrumented run")

	var counts: Dictionary = {}
	for ln in truth:
		counts[ln] = counts.get(ln, 0) + 1
	var da := Harness.da_lines(result, sid)

	for ln: int in prog.trace_lines:
		var want: int = counts.get(ln, 0)
		var got: int = da.get(ln, -1)
		if got != want:
			problems.append("line %d: ran %d times, GUTCheck reports %s" % [ln, want, "no DA record" if got < 0 else str(got)])

	for c: Dictionary in prog.checks:
		var reach: int = counts.get(c.reach, 0)
		var header: int = c.header
		var got_header: int = da.get(header, -1)
		match c.kind:
			"if":
				if got_header != reach:
					problems.append("if at %d: reached %d times, reported %d" % [header, reach, got_header])
				var body: int = counts.get(c.body, 0)
				var br := Harness.branch_hits(result, sid, header)
				if br.size() < 2 or br[0] != body or br[1] != reach - body:
					problems.append("if at %d: branches should be [%d, %d], got %s" % [header, body, reach - body, br])
			"for":
				if conservative:
					# The conservative retry leaves for-headers uninstrumented
					# and must then exclude them rather than report a zero.
					if got_header != -1:
						problems.append("for at %d: conservative pass should exclude the header, got %d" % [header, got_header])
				elif got_header != reach:
					problems.append("for at %d: reached %d times, reported %d" % [header, reach, got_header])
			"while":
				var want_eval: int = reach + counts.get(c.body, 0)
				if got_header != want_eval:
					problems.append("while at %d: condition evaluated %d times, reported %d" % [header, want_eval, got_header])
			"match":
				if got_header != reach:
					problems.append("match at %d: reached %d times, reported %d" % [header, reach, got_header])
	return problems


func _report(seed_value: int, typed_loops: bool, problems: Array[String]) -> void:
	if problems.is_empty():
		return
	var gen := Generator.new()
	gen.typed_loops = typed_loops
	var source: String = gen.generate(seed_value).source
	var numbered := PackedStringArray()
	var src_lines := source.split("\n")
	for i in range(src_lines.size()):
		numbered.append("%4d  %s" % [i + 1, src_lines[i]])
	fail_test("seed %d (typed_loops=%s):\n  %s\n--- program ---\n%s" % [
		seed_value, typed_loops, "\n  ".join(problems), "\n".join(numbered)])


func test_untyped_programs_match_engine_ground_truth():
	var failures := 0
	for s in seeds():
		var problems := _check_program(s, false)
		if not problems.is_empty():
			failures += 1
			_report(s, false, problems)
	Harness.handle_tracked_errors(self)
	assert_eq(failures, 0, "programs with coverage mismatches (see failures above)")


func test_typed_loop_programs_match_engine_ground_truth():
	var failures := 0
	for s in seeds():
		var problems := _check_program(s, true)
		if not problems.is_empty():
			failures += 1
			_report(s, true, problems)
	Harness.handle_tracked_errors(self)
	assert_eq(failures, 0, "programs with coverage mismatches (see failures above)")


func test_generator_is_deterministic_per_seed():
	var a: Dictionary = Generator.new().generate(1234)
	var b: Dictionary = Generator.new().generate(1234)
	assert_eq(a.source, b.source)
	assert_ne(a.source, Generator.new().generate(1235).source)


func test_generated_programs_cover_every_construct():
	# Guard against the generator silently degenerating (e.g. a refactor that
	# stops emitting matches): across the fixed seeds every construct appears.
	var seen: Dictionary = {}
	for s in range(FIXED_SEED_COUNT):
		var gen := Generator.new()
		gen.typed_loops = true
		var src: String = gen.generate(s).source
		for needle in ["if ", "elif ", "else:", "else: t.append", "for ", "while ", "match ",
				" if ", "\n\t\tor ", "; t.append", "t.append(\n", ".call(", ": Array[int]"]:
			if src.contains(needle):
				seen[needle] = true
	for needle in ["if ", "elif ", "else:", "else: t.append", "for ", "while ", "match ",
			" if ", "; t.append", "t.append(\n", ".call(", ": Array[int]"]:
		assert_true(seen.has(needle), "no generated program contains %s" % needle.c_escape())
