extends GutTest
## Property checks over a corpus of real-world GDScript. None of these need a
## human to decide the "right" answer; they are facts any correct source-to-
## source instrumenter must satisfy on every input:
##
##   1. line count is unchanged (line numbers in reports stay true)
##   2. removing the probe text gives back the original source: leading tabs
##      exact, and every non-whitespace character identical (instrumentation
##      only INSERTS probes, plus the occasional separating space, as in
##      `if(x):` -> `if GUTCheckCollector.hit_br2(..., (x)):`)
##   3. probe ids in the emitted source are exactly 0..probe_count-1, each
##      emitted once (no orphaned or duplicated probes)
##   4. if the original compiles, the instrumented source compiles — either
##      directly or through the conservative retry the real pipeline uses
##
## Corpus: GUTCheck's own addon and all of GUT (both shipped with this repo's
## test setup). Set GUTCHECK_CORPUS_DIR to an absolute directory to add an
## external project's scripts (checks 1-3 only: an external project's
## class_names are not registered here, so its scripts cannot be compiled).

const Harness = preload("res://test/support/coverage_harness.gd")

const PROJECT_DIRS := ["res://addons/gut_check/", "res://addons/gut/"]
const SID := 8800

var _snapshot: Dictionary


func before_each():
	_snapshot = GUTCheckCollector.snapshot()
	GUTCheckCollector.unlock()
	GUTCheckCollector.clear()


func after_each():
	GUTCheckCollector.restore_snapshot(_snapshot)


static func _collect(dir_path: String, out: Array[String]) -> void:
	var dir := DirAccess.open(dir_path)
	if dir == null:
		return
	dir.list_dir_begin()
	var name := dir.get_next()
	while name != "":
		if not name.begins_with("."):
			var full := dir_path.path_join(name)
			if dir.current_is_dir():
				_collect(full, out)
			elif name.ends_with(".gd"):
				out.append(full)
		name = dir.get_next()
	dir.list_dir_end()


static func project_corpus() -> Array[String]:
	var files: Array[String] = []
	for d in PROJECT_DIRS:
		_collect(d, files)
	files.sort()
	return files


static func external_corpus() -> Array[String]:
	var files: Array[String] = []
	var root := OS.get_environment("GUTCHECK_CORPUS_DIR")
	if root != "":
		_collect(root, files)
	files.sort()
	return files


static func _read(path: String) -> String:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return ""
	var s := f.get_as_text()
	f.close()
	return s


## Checks 1-3 for one file. Returns problem strings (empty == pass).
func _text_invariants(path: String, source: String) -> Array[String]:
	var problems: Array[String] = []
	GUTCheckCollector.clear()
	var result := Harness.instrument(source, SID)
	var src_lines := source.split("\n").size()
	var out_lines := result.source.split("\n").size()
	if out_lines != src_lines:
		problems.append("%s: line count %d -> %d" % [path, src_lines, out_lines])
	var stripped := Harness.strip_probes(result.source, SID)
	if _normalize(stripped.source) != _normalize(source):
		problems.append("%s: stripping probes does not restore the original (%s)" % [
			path, _first_diff(source, stripped.source)])
	var ids: Array = stripped.ids.duplicate()
	ids.sort()
	var expected: Array = range(result.probe_count)
	if ids != expected:
		problems.append("%s: emitted probe ids %s are not exactly 0..%d" % [
			path, _summarize_ids(ids), result.probe_count - 1])
	return problems


## Per line: the leading run of tabs (block structure) kept exactly; every
## space, and any tab after the first non-tab character, removed.
static func _normalize(source: String) -> String:
	var out := PackedStringArray()
	for line in source.split("\n"):
		var tabs := 0
		while tabs < line.length() and line[tabs] == "\t":
			tabs += 1
		var rest := line.substr(tabs).replace(" ", "").replace("\t", "")
		out.append("\t".repeat(tabs) + rest)
	return "\n".join(out)


static func _first_diff(a: String, b: String) -> String:
	var al := _normalize(a).split("\n")
	var bl := _normalize(b).split("\n")
	for i in range(mini(al.size(), bl.size())):
		if al[i] != bl[i]:
			return "line %d:\n      original: %s\n      stripped: %s" % [i + 1, al[i].strip_edges(), bl[i].strip_edges()]
	return "length differs"


static func _summarize_ids(ids: Array) -> String:
	var seen: Dictionary = {}
	var dups: Array = []
	for i in ids:
		if seen.has(i):
			dups.append(i)
		seen[i] = true
	return "(%d ids, duplicates %s)" % [ids.size(), dups.slice(0, 5)]


func test_corpus_is_not_empty():
	# Guards the guard: a path change that empties the corpus would make
	# every invariant below vacuously true.
	assert_gt(project_corpus().size(), 100, "expected GUTCheck + GUT sources")


func test_project_corpus_text_invariants():
	var problems: Array[String] = []
	for path in project_corpus():
		problems.append_array(_text_invariants(path, _read(path)))
	Harness.handle_tracked_errors(self)
	assert_eq(problems, [] as Array[String], "\n".join(problems))


func test_project_corpus_compiles_when_original_compiles():
	var problems: Array[String] = []
	var compiled := 0
	for path in project_corpus():
		var source := _read(path)
		if Harness.compile(source) == null:
			continue  # not standalone-compilable; nothing to compare against
		compiled += 1
		GUTCheckCollector.clear()
		var result := Harness.instrument(source, SID)
		if Harness.compile(result.source) != null:
			continue
		GUTCheckCollector.clear()
		var retry := Harness.instrument(source, SID, true)
		if Harness.compile(retry.source) == null:
			problems.append("%s: instrumented source does not compile (normal or conservative)" % path)
	Harness.handle_tracked_errors(self)
	assert_gt(compiled, 80, "most of the corpus should compile standalone")
	assert_eq(problems, [] as Array[String], "\n".join(problems))


func test_external_corpus_text_invariants():
	var files := external_corpus()
	if files.is_empty():
		pass_test("GUTCHECK_CORPUS_DIR not set; skipped")
		return
	var problems: Array[String] = []
	for path in files:
		problems.append_array(_text_invariants(path, _read(path)))
	Harness.handle_tracked_errors(self)
	gut.p("external corpus: %d files" % files.size())
	assert_eq(problems, [] as Array[String], "\n".join(problems))


func test_strip_probes_is_identity_on_uninstrumented_source():
	var src := "func f(a):\n\tif a: return \"GUTCheck(\"\n\treturn (a)\n"
	assert_eq(Harness.strip_probes(src).source, src)


func test_strip_probes_unwraps_every_collector_form():
	var cases := {
		"\tGUTCheckCollector.hit(0,1);x()": "\tx()",
		"\tif GUTCheckCollector.hit_br2(0,1,2,3,a > (b)):": "\tif a > (b):",
		"\tfor i in GUTCheckCollector.hit_br2rng(0,1,2,3,range(3)):": "\tfor i in range(3):",
		"\tmatch GUTCheckCollector.br(0,4,s):": "\tmatch s:",
		"\tvar v = GUTCheckCollector.br2(0,5,6,c) if c else \"(\"": "\tvar v = c if c else \"(\"",
	}
	for k in cases:
		assert_eq(Harness.strip_probes(k).source, cases[k], k)


func test_strip_probes_ignores_brackets_and_quotes_in_comments():
	# A comment inside a wrapped multi-line expression must not be read as
	# syntax: its quote and bracket would otherwise unbalance the scan.
	var src := "\tfoo(GUTCheckCollector.br(0,1,[\n\t\t1, # don't ) here\n\t\t2]))"
	assert_eq(Harness.strip_probes(src).source, "\tfoo([\n\t\t1, # don't ) here\n\t\t2])")


func test_strip_probes_stops_on_unbalanced_call():
	# Must terminate (not restart from index 0) and leave the text visibly
	# unstripped so the round-trip invariant reports it.
	var src := "\tx = GUTCheckCollector.br(0,1,(a"
	assert_eq(Harness.strip_probes(src).source, src)
