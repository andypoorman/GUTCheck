class_name GUTCheckInstrumenter
## Transforms GDScript source code by injecting coverage probes.
## Pure string manipulation is delegated to GUTCheckProbeInjector.


var _tokenizer = GUTCheckTokenizer.new()
var _classifier = GUTCheckLineClassifier.new()


## Instrument a GDScript source string. Returns a GUTCheckInstrumentResult
## with the modified source and metadata.
##
## A `for` iterable is normally wrapped in a collector call, which returns
## Variant and so widens the loop variable's type. A body that infers a type
## from it (`for x in typed: var y := x.foo()`) then fails to compile, and
## GDScript can't preserve the element type through any wrapper. So a loop
## whose body holds a `:=` instead gets a plain line probe as a separate
## statement in front of the header (`GUTCheckCollector.hit(s,p);for x in
## typed:`), which counts how often the loop is reached without touching the
## iterable. What that cannot see is whether the iterable was empty, so that
## loop's empty/non-empty branch pair is dropped (excluded, not reported as
## zero). Loops without a `:=` in the body keep the wrapper and their branches.
##
## conservative=true uses the front probe for every `for` loop. It is the
## retry for a file that still fails to compile after the normal pass — a
## widened loop variable can break code the `:=` check does not see (for
## example when unsafe-access warnings are treated as errors).
func instrument(source: String, script_id: int, script_path: String = "", conservative: bool = false) -> GUTCheckInstrumentResult:
	var tokens: Array = _tokenizer.tokenize(source)
	# The tokenizer can detect an unterminated multiline string but has no
	# script path, so it is reported here — once per file (the conservative
	# retry re-tokenizes the same source, so it stays silent).
	if _tokenizer.unterminated_multiline_string and not conservative:
		push_warning(
			"GUTCheck: %s — unterminated multiline string opened at line %d; lines after it are excluded from coverage"
			% [script_path, _tokenizer.unterminated_multiline_start_line])
	# classify() returns STRUCTURE only (no probe IDs). The branch infos carry
	# block_id / true-false role; their probe_id is assigned below at injection.
	var script_map: GUTCheckScriptMap = _classifier.classify(tokens, script_path)

	var lines: PackedStringArray = source.split("\n")
	var result_lines: PackedStringArray = []
	result_lines.resize(lines.size())
	for i in range(lines.size()):
		result_lines[i] = lines[i]

	# Branch structure per line: line_num -> [BranchInfo, ...]. The wrappers
	# stamp freshly-allocated ids onto these infos as they inject.
	var line_to_branches: Dictionary = {}
	for branch_info in script_map.branches:
		var ln: int = branch_info.line_number
		if not line_to_branches.has(ln):
			line_to_branches[ln] = []
		line_to_branches[ln].append(branch_info)
	var structural_branch_count := script_map.branches.size()

	# The sole probe-ID authority. Every collector call emitted below pulls its
	# id from here at the moment of emission, so allocation == injection by
	# construction — a declined wrapper allocates nothing and leaves no orphan.
	var allocator := GUTCheckProbeAllocator.new()

	var sorted_line_numbers: Array[int] = []
	for ln: int in script_map.lines:
		sorted_line_numbers.append(ln)
	sorted_line_numbers.sort()

	var inferred_lines := _inferred_declaration_lines(tokens)
	# Branches deliberately left out for front-probed `for` loops; they are
	# expected, so they don't count toward the "could not instrument" warning.
	var front_probed_branches := 0

	for line_num in sorted_line_numbers:
		var i: int = line_num - 1
		if i < 0 or i >= lines.size():
			continue
		var line_info: GUTCheckLineInfo = script_map.lines[line_num]
		if not _is_injectable_line_type(line_info.type):
			continue

		var indent: String = GUTCheckProbeInjector.get_indent(lines[i])
		if indent.length() == 0:
			continue

		# A loop whose body infers a type from the loop variable (or every loop,
		# on the conservative pass) keeps its iterable untouched so the variable
		# keeps its element type; reaching the loop is counted with a line probe
		# in front of the header. Its branch probes are never allocated.
		if line_info.type == GUTCheckScriptMap.LineType.LOOP_FOR \
				and (conservative or _for_body_infers_type(lines, line_num, line_info.last_physical_line, inferred_lines)):
			allocator.begin_line(line_num)
			result_lines[i] = GUTCheckProbeInjector.prefix_line_probe(lines[i], script_id, allocator)
			front_probed_branches += line_to_branches.get(line_num, []).size()
			continue
		# Class-body statements can't take probes (the classifier already
		# excludes them; this is a safety net against classifier gaps).
		if line_info.function_name.is_empty() \
				and (line_info.type == GUTCheckScriptMap.LineType.EXECUTABLE \
					or line_info.type == GUTCheckScriptMap.LineType.EXECUTABLE_TERNARY):
			continue

		var branch_probes: Array = line_to_branches.get(line_num, [])
		var span: int = mini(line_info.last_physical_line, lines.size()) - line_num + 1
		# Attribute this line's line-probe allocations to line_num.
		allocator.begin_line(line_num)

		# A plain executable normally just gets a probe prepended to its first
		# physical line, so a multiline span needs no join. The exception is a
		# multi-statement line (`var x = [\n...\n]; bar(); baz()`): its trailing
		# `;`-separated statements live on a later physical line and would vanish
		# unless we join the span to reach them. Route those through the same
		# join/split path as the genuinely-spanning wrappers.
		var needs_span_join := _spans_are_instrumentable(line_info.type) \
			or (line_info.type == GUTCheckScriptMap.LineType.EXECUTABLE \
				and line_info.statement_count > 1)
		if span <= 1 or not needs_span_join:
			# Single-line statements, and multiline statements whose wrapper
			# only touches the first physical line (plain executables get a
			# probe prepended; the rest of the statement is unchanged).
			result_lines[i] = GUTCheckProbeInjector.instrument_line(
				lines[i], line_info.type, script_id, allocator,
				line_info.statement_count, branch_probes, line_info.has_inline_body)
			continue

		# Statements spanning physical lines — a branch/loop header wrapped across
		# lines, or a multi-statement executable whose trailing `;` parts sit on a
		# later line: join the span, instrument the whole logical statement, and
		# split back. Wrappers only insert text, so the physical line count must
		# survive the round trip — if it doesn't, abandon the statement AND roll
		# back the ids the wrapper just allocated, so the discarded text leaves no
		# orphaned probe behind.
		var sp := allocator.savepoint()
		var joined := "\n".join(lines.slice(i, i + span))
		var instrumented := GUTCheckProbeInjector.instrument_line(
			joined, line_info.type, script_id, allocator,
			line_info.statement_count, branch_probes, line_info.has_inline_body)
		var parts: PackedStringArray = instrumented.split("\n")
		if parts.size() != span:
			allocator.rollback_to(sp)
			continue
		for k in range(span):
			result_lines[i + k] = parts[k]

	var instrumented_source := "\n".join(result_lines)

	# Point each block else/pattern branch at its body's first line probe now
	# that every line probe is known (see resolve_derived). After this, every
	# surviving branch reads a real injected probe — no derivation at report time.
	allocator.resolve_derived(script_map.lines)

	# The injector is the sole probe-ID authority: every id in these structures
	# was handed out at an emit site, so there is nothing allocated-but-
	# uninjected to reconcile. This is what the old post-hoc scan/exclude pass
	# became — correctness by construction rather than after the fact.
	script_map.probe_to_line = allocator.probe_to_line
	script_map.branches = allocator.branches
	script_map.probe_count = allocator.probe_count
	script_map._mark_caches_dirty()

	# Surface anything GUTCheck classified as coverable but the wrappers could
	# not instrument (no block colon, a multiline round-trip mismatch, a dense
	# form). Such lines/branches are simply
	# absent from coverage rather than reported as a false zero.
	var declined := _count_declined(script_map, structural_branch_count - front_probed_branches)
	_exclude_unmeasurable_lines(script_map)
	if declined.lines > 0 or declined.branches > 0:
		push_warning(
			"GUTCheck: %s — %d line(s) and %d branch(es) could not be instrumented and were excluded from coverage" \
			% [script_path, declined.lines, declined.branches])

	var result := GUTCheckInstrumentResult.new()
	result.source = instrumented_source
	result.script_map = script_map
	result.probe_count = script_map.probe_count
	return result


## Line types the injection loop processes. Everything else (non-executable,
## continuation, func/class def, property accessor) is skipped — and crucially,
## continuation lines are skipped so a multiline statement's already-written
## physical lines are not clobbered by re-processing.
static func _is_injectable_line_type(line_type: GUTCheckScriptMap.LineType) -> bool:
	return line_type == GUTCheckScriptMap.LineType.EXECUTABLE \
		or line_type == GUTCheckScriptMap.LineType.EXECUTABLE_TERNARY \
		or line_type == GUTCheckScriptMap.LineType.BRANCH_IF \
		or line_type == GUTCheckScriptMap.LineType.BRANCH_ELIF \
		or line_type == GUTCheckScriptMap.LineType.BRANCH_ELSE \
		or line_type == GUTCheckScriptMap.LineType.LOOP_WHILE \
		or line_type == GUTCheckScriptMap.LineType.LOOP_FOR \
		or line_type == GUTCheckScriptMap.LineType.BRANCH_MATCH \
		or line_type == GUTCheckScriptMap.LineType.BRANCH_PATTERN


## Lines that hold an inferred declaration (`:=`), as {line_number: true}. The
## tokenizer emits `:=` as a COLON directly followed by an ASSIGN, so a `:=`
## inside a string or comment is not counted.
static func _inferred_declaration_lines(tokens: Array) -> Dictionary:
	var found: Dictionary = {}
	for t in range(tokens.size() - 1):
		if tokens[t].type == GUTCheckToken.Type.COLON \
				and tokens[t + 1].type == GUTCheckToken.Type.ASSIGN \
				and tokens[t].line == tokens[t + 1].line:
			found[tokens[t].line] = true
	return found


## True when a `for` loop's body holds an inferred declaration, which may be
## inferring from the loop variable. The body is the header's own lines (an
## inline body) plus the following lines indented deeper than the header;
## blank and comment-only lines don't end it. A wrong answer is safe either
## way: a false positive only drops that loop's branch pair, and a miss falls
## back to the conservative retry.
static func _for_body_infers_type(lines: PackedStringArray, header_line: int, last_header_line: int, inferred_lines: Dictionary) -> bool:
	var last_line: int = maxi(header_line, mini(last_header_line, lines.size()))
	for ln in range(header_line, last_line + 1):
		if inferred_lines.has(ln):
			return true
	var header_indent: int = GUTCheckProbeInjector.get_indent(lines[header_line - 1]).length()
	var idx: int = last_line  # 0-based index of the first line after the header
	while idx < lines.size():
		var text: String = lines[idx]
		var stripped: String = text.strip_edges()
		if not stripped.is_empty() and not stripped.begins_with("#") \
				and GUTCheckProbeInjector.get_indent(text).length() <= header_indent:
			break
		if inferred_lines.has(idx + 1):
			return true
		idx += 1
	return false


## Count coverable-but-uninstrumented lines/branches for the diagnostic warning.
## A declined line is an executable line that received no line probe; a declined
## branch is one the structure expected but the injector never allocated.
func _count_declined(script_map, structural_branch_count: int) -> Dictionary:
	var instrumented_lines: Dictionary = {}
	for pid: int in script_map.probe_to_line:
		instrumented_lines[script_map.probe_to_line[pid]] = true
	var declined_lines := 0
	for ln in script_map.get_executable_lines_sorted():
		if not instrumented_lines.has(ln):
			declined_lines += 1
	return {
		"lines": declined_lines,
		"branches": structural_branch_count - script_map.branches.size(),
	}


## Mark executable lines that received no probe of any kind as excluded, so
## they drop out of the DA set instead of reading as a permanent zero. A line
## that has no line probe but does carry branch probes (its hits come from the
## branch fallback in GUTCheckCoverageComputer.get_line_hit_count) is still
## measurable and is left alone.
func _exclude_unmeasurable_lines(script_map) -> void:
	var measured: Dictionary = {}
	for pid: int in script_map.probe_to_line:
		measured[script_map.probe_to_line[pid]] = true
	for b in script_map.branches:
		measured[b.line_number] = true
	var changed := false
	for ln in script_map.get_executable_lines_sorted():
		if not measured.has(ln):
			script_map.lines[ln].excluded = true
			changed = true
	if changed:
		script_map._mark_caches_dirty()


## Statement types whose probe wrapper needs the full logical statement
## (condition/iterable/expression wrapping). Plain EXECUTABLE statements are
## excluded: their probe is prepended to the first physical line, which is
## already line-count safe.
static func _spans_are_instrumentable(line_type: GUTCheckScriptMap.LineType) -> bool:
	return line_type == GUTCheckScriptMap.LineType.BRANCH_IF \
		or line_type == GUTCheckScriptMap.LineType.BRANCH_ELIF \
		or line_type == GUTCheckScriptMap.LineType.LOOP_WHILE \
		or line_type == GUTCheckScriptMap.LineType.LOOP_FOR \
		or line_type == GUTCheckScriptMap.LineType.BRANCH_MATCH \
		or line_type == GUTCheckScriptMap.LineType.EXECUTABLE_TERNARY \
		or line_type == GUTCheckScriptMap.LineType.BRANCH_ELSE \
		or line_type == GUTCheckScriptMap.LineType.BRANCH_PATTERN
