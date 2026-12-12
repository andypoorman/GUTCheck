class_name GUTCheckCoverageComputer
## Pure computation utilities for coverage reports. Extracted from gut_check.gd
## so this logic can be instrumented for self-coverage.


## Compute line, branch, and function coverage for a single script.
static func compute_script_coverage(script_map, hits: PackedInt32Array) -> Dictionary:
	var context := build_script_context(script_map, hits)

	# Executable lines plus branch-only lines (else:, match arms), so the console
	# summary matches the LCOV/Cobertura output. See collect_da_lines.
	var all_da_lines: Array[int] = context.da_lines

	var lines_found := all_da_lines.size()
	var lines_hit := 0
	var uncovered_lines: Array[int] = []

	for ln in all_da_lines:
		var hit_count := context_line_hit_count(ln, context, hits)
		if hit_count > 0:
			lines_hit += 1
		else:
			uncovered_lines.append(ln)

	# Branch coverage
	var branches: Array = measurable_branches(script_map, hits)
	var branches_found: int = branches.size()
	var branches_hit := 0
	for b in branches:
		if get_branch_hit_count(b, hits) > 0:
			branches_hit += 1

	# Function coverage
	var funcs_found: int = script_map.functions.size()
	var funcs_hit := 0
	for func_info in script_map.functions:
		if function_hit_count(func_info, context, hits) > 0:
			funcs_hit += 1

	return {
		"lines_found": lines_found,
		"lines_hit": lines_hit,
		"line_pct": pct(lines_hit, lines_found, 100.0),
		"branches_found": branches_found,
		"branches_hit": branches_hit,
		"branch_pct": pct(branches_hit, branches_found, 100.0),
		"funcs_found": funcs_found,
		"funcs_hit": funcs_hit,
		"func_pct": pct(funcs_hit, funcs_found, 100.0),
		"uncovered_lines": uncovered_lines,
	}


## Aggregate multiple per-script coverage reports into totals.
static func aggregate_coverage(script_reports: Array) -> Dictionary:
	var total_lines_found := 0
	var total_lines_hit := 0
	var total_branches_found := 0
	var total_branches_hit := 0
	var total_funcs_found := 0
	var total_funcs_hit := 0

	for s in script_reports:
		total_lines_found += s.lines_found
		total_lines_hit += s.lines_hit
		total_branches_found += s.branches_found
		total_branches_hit += s.branches_hit
		total_funcs_found += s.funcs_found
		total_funcs_hit += s.funcs_hit

	return {
		"total_lines_found": total_lines_found,
		"total_lines_hit": total_lines_hit,
		"total_line_pct": pct(total_lines_hit, total_lines_found),
		"total_branches_found": total_branches_found,
		"total_branches_hit": total_branches_hit,
		"total_branch_pct": pct(total_branches_hit, total_branches_found),
		"total_funcs_found": total_funcs_found,
		"total_funcs_hit": total_funcs_hit,
		"total_func_pct": pct(total_funcs_hit, total_funcs_found),
	}


## Parse LCOV content string and extract per-file line coverage percentages.
## project_path is the result of ProjectSettings.globalize_path("res://").
## Returns {path: percentage, "_total_percentage": float}.
static func parse_lcov_content(content: String, project_path: String = "") -> Dictionary:
	var result: Dictionary = {}
	var current_path := ""
	var lf := 0
	var lh := 0
	var total_lf := 0
	var total_lh := 0

	for line in content.split("\n"):
		if line.begins_with("SF:"):
			current_path = line.substr(3)
			if project_path != "" and current_path.begins_with(project_path):
				current_path = "res://" + current_path.substr(project_path.length())
		elif line.begins_with("LF:"):
			lf = int(line.substr(3))
		elif line.begins_with("LH:"):
			lh = int(line.substr(3))
		elif line == "end_of_record":
			if current_path != "" and lf > 0:
				result[current_path] = pct(lh, lf)
			total_lf += lf
			total_lh += lh
			current_path = ""
			lf = 0
			lh = 0

	# Flush a final record that lacked a trailing end_of_record line. A normal
	# record resets current_path to "", so this only fires for a dangling one.
	if current_path != "" and lf > 0:
		result[current_path] = pct(lh, lf)
		total_lf += lf
		total_lh += lh

	if total_lf > 0:
		result["_total_percentage"] = pct(total_lh, total_lf)

	return result


## Format an array of line numbers into compact ranges like "5-8,12,15-20".
static func format_line_ranges(line_numbers: Array[int]) -> String:
	if line_numbers.is_empty():
		return ""

	var ranges: PackedStringArray = []
	var start: int = line_numbers[0]
	var end_num: int = line_numbers[0]

	for i in range(1, line_numbers.size()):
		if line_numbers[i] == end_num + 1:
			end_num = line_numbers[i]
		else:
			if start == end_num:
				ranges.append(str(start))
			else:
				ranges.append("%d-%d" % [start, end_num])
			start = line_numbers[i]
			end_num = line_numbers[i]

	if start == end_num:
		ranges.append(str(start))
	else:
		ranges.append("%d-%d" % [start, end_num])

	return ",".join(ranges)


## Check if source text contains inner class definitions.
## Uses the tokenizer to avoid false positives from "class " inside strings.
static func has_inner_classes_in_source(source: String) -> bool:
	var tokenizer := GUTCheckTokenizer.new()
	var tokens: Array = tokenizer.tokenize(source)
	for token in tokens:
		if token.type == GUTCheckToken.Type.KW_CLASS:
			return true
	return false


## True when [param source]'s leading annotations include @tool. Only the
## prologue before the first non-annotation token is read, so a later `@tool`
## inside a string or comment cannot match. Comments, blank lines and
## annotation argument lists (which may span lines and contain quoted `)`)
## are skipped.
static func is_tool_script_source(source: String) -> bool:
	var n := source.length()
	var i := 0
	while i < n:
		var c := source[i]
		if c == " " or c == "\t" or c == "\n" or c == "\r" or c == "\\":
			i += 1
		elif c == "#":
			var nl := source.find("\n", i)
			i = n if nl < 0 else nl
		elif c == "@":
			var name_end := i + 1
			while name_end < n and (source[name_end] == "_" or source[name_end].is_valid_identifier()
					or source[name_end].is_valid_int()):
				name_end += 1
			if source.substr(i + 1, name_end - i - 1) == "tool":
				return true
			i = name_end
			while i < n and (source[i] == " " or source[i] == "\t"):
				i += 1
			if i < n and source[i] == "(":
				i = _skip_annotation_args(source, i)
				if i < 0:
					return false  # unclosed argument list
		else:
			return false  # first real statement: the prologue is over
	return false


## Index just past the `)` closing the `(` at [param open], skipping string
## literals and comments; -1 when it never closes.
static func _skip_annotation_args(source: String, open: int) -> int:
	var n := source.length()
	var depth := 0
	var i := open
	while i < n:
		var c := source[i]
		if c == "\"" or c == "'":
			i += 1
			while i < n and source[i] != c:
				i += 2 if source[i] == "\\" else 1
		elif c == "#":
			var nl := source.find("\n", i)
			i = n if nl < 0 else nl
			continue
		elif c == "(":
			depth += 1
		elif c == ")":
			depth -= 1
			if depth == 0:
				return i + 1
		i += 1
	return -1


## Check if a path matches any exclusion pattern.
static func is_excluded(path: String, patterns: Array) -> bool:
	for pattern: String in patterns:
		if path.match(pattern):
			return true
	return false


# -- Shared helpers (used by exporters too) --

static func build_script_context(script_map, hits: PackedInt32Array) -> Dictionary:
	var exec_lines: Array[int] = script_map.get_executable_lines_sorted()
	return {
		"script_map": script_map,
		"line_probes": build_line_probes(script_map),
		"exec_lines": exec_lines,
		"da_lines": collect_da_lines(script_map, exec_lines),
		"branch_line_hits": build_branch_line_hits(script_map, hits),
	}


## The lines that get a DA record: executable lines plus branch-only lines
## (else:, match arms) that carry a BRDA but are not themselves "executable".
## De-duplicated and sorted. Single source of truth for the line denominator,
## shared by compute_script_coverage and both exporters so LCOV, Cobertura and
## the console summary can never disagree on which lines count.
static func collect_da_lines(script_map, exec_lines: Array[int]) -> Array[int]:
	var seen: Dictionary = {}
	for ln in exec_lines:
		seen[ln] = true
	var da_lines: Array[int] = exec_lines.duplicate()
	for b in script_map.branches:
		if not seen.has(b.line_number):
			seen[b.line_number] = true
			da_lines.append(b.line_number)
	da_lines.sort()
	return da_lines

## Build a mapping of line_number -> [probe_ids] for a script map.
static func build_line_probes(script_map) -> Dictionary:
	var line_probes: Dictionary = {}
	for probe_id: int in script_map.probe_to_line:
		var ln: int = script_map.probe_to_line[probe_id]
		if not line_probes.has(ln):
			line_probes[ln] = []
		line_probes[ln].append(probe_id)
	return line_probes


## Get the hit count for a line, falling back to branch probe hits.
static func get_line_hit_count(line_num: int, line_probes: Dictionary, hits: PackedInt32Array, branch_line_hits: Dictionary = {}) -> int:
	var hit_count := 0
	if line_probes.has(line_num):
		var probes: Array = line_probes[line_num]
		hit_count = hits[probes[0]] if probes[0] < hits.size() else 0
		for j in range(1, probes.size()):
			if probes[j] < hits.size():
				hit_count = mini(hit_count, hits[probes[j]])
	# Branch lines (if/elif/while/for) only fire branch probes, not line
	# probes.  Fall back to the sum of branch probe hits for such lines.
	if hit_count == 0 and branch_line_hits.has(line_num):
		hit_count = branch_line_hits[line_num]
	return hit_count


## Build a mapping of line_number -> total branch hits for that line.
## Used so branch lines (if/elif/while/for) count as covered even though
## the injector fires br2() instead of hit().
static func build_branch_line_hits(script_map, hits: PackedInt32Array) -> Dictionary:
	var result: Dictionary = {}
	for b in script_map.branches:
		var h := get_branch_hit_count(b, hits)
		if h > 0:
			result[b.line_number] = result.get(b.line_number, 0) + h
	return result


## Branches whose coverage is measurable this run. The collector cannot
## classify the emptiness of a custom iterable (_iter_init objects) without
## consuming it, so such a for-loop execution records no branch probe at all.
## A for-loop pair whose line executed while neither side ever fired therefore
## only ever iterated unclassifiable iterables: it is excluded from branch
## coverage rather than reported as a permanently-uncoverable 0/2 — the same
## "excluded honestly" rule resolve_derived applies to unbindable blocks. A
## pair on a line that never executed is kept: that is genuinely uncovered
## code. Shared by the console report and both exporters so every format
## agrees on the branch set.
static func measurable_branches(script_map, hits: PackedInt32Array) -> Array:
	# Sum branch hits per for-loop pair.
	var pair_hits: Dictionary = {}
	for b in script_map.branches:
		if _is_for_branch(script_map, b):
			var key := "%d:%d" % [b.line_number, b.block_id]
			pair_hits[key] = pair_hits.get(key, 0) + get_branch_hit_count(b, hits)
	if pair_hits.is_empty():
		return script_map.branches

	# Line-probe hit totals, to tell "never classified" from "never executed".
	var line_hits: Dictionary = {}
	for pid: int in script_map.probe_to_line:
		if pid < hits.size():
			var ln: int = script_map.probe_to_line[pid]
			line_hits[ln] = line_hits.get(ln, 0) + hits[pid]

	var result: Array = []
	for b in script_map.branches:
		if _is_for_branch(script_map, b):
			var key := "%d:%d" % [b.line_number, b.block_id]
			if pair_hits.get(key, 0) == 0 and line_hits.get(b.line_number, 0) > 0:
				continue
		result.append(b)
	return result


static func _is_for_branch(script_map, branch_info) -> bool:
	var li = script_map.lines.get(branch_info.line_number)
	return li != null and li.type == GUTCheckScriptMap.LineType.LOOP_FOR


## Hit count for a branch — just its probe's count. Every branch points at a
## real injected probe: if/elif/while/for/ternary and inline else/pattern fire
## their own; a block else:/pattern: has its probe_id bound to the first body
## line by the allocator (GUTCheckProbeAllocator.resolve_derived). So there is no
## report-time derivation — a branch is covered iff the probe proving it ran is.
static func get_branch_hit_count(branch_info, hits: PackedInt32Array) -> int:
	var pid: int = branch_info.probe_id
	if pid >= 0 and pid < hits.size():
		return hits[pid]
	return 0


## First line at which to measure a function's execution. For a block-bodied
## lambda the definition line is shared with the enclosing statement's probe
## (it fires when the lambda is DEFINED, not called), so measure from the
## first body line instead. Named functions/accessors start at their def line,
## which is non-executable anyway, so this is a no-op for them.
static func function_search_start(func_info) -> int:
	if String(func_info.name).begins_with("<lambda"):
		return func_info.start_line + 1
	return func_info.start_line


## get_line_hit_count with the probe structures read straight out of a
## build_script_context() dictionary — the form every context-holding caller
## wants, so they don't each unpack line_probes/branch_line_hits locally.
static func context_line_hit_count(line_num: int, context: Dictionary, hits: PackedInt32Array) -> int:
	return get_line_hit_count(line_num, context.line_probes, hits, context.branch_line_hits)


## Hit count for a function: the hit count of its first executable line within
## the function's range (see function_search_start). Shared by the report
## computer and the LCOV exporter so funcs_hit and FNDA agree.
static func function_hit_count(func_info, context: Dictionary, hits: PackedInt32Array) -> int:
	var search_start := function_search_start(func_info)
	for ln: int in context.exec_lines:
		if ln >= search_start and (func_info.end_line == -1 or ln <= func_info.end_line):
			return context_line_hit_count(ln, context, hits)
	return 0


## Fully-qualified function name: "Class.name" for a method inside an inner
## class, or just "name" at the top level. Shared by the LCOV FN/FNDA records
## and the Cobertura method records so both stay in agreement.
static func qualified_func_name(func_info) -> String:
	if func_info.cls_name != "":
		return "%s.%s" % [func_info.cls_name, func_info.name]
	return func_info.name


## Percentage: hit / total * 100, or default_val when total <= 0. Callers pass
## default_val = 100.0 where "nothing found" should read as fully covered.
static func pct(hit: int, total: int, default_val: float = 0.0) -> float:
	if total <= 0:
		return default_val
	return float(hit) / float(total) * 100.0
