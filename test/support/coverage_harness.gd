extends RefCounted
## Shared plumbing for the oracle, corpus and fuzz suites: instrument a source
## string, compile both the original and the instrumented version, and read
## back per-line / per-branch hit counts exactly as the exporters would.
##
## Every suite that uses this must snapshot/restore the collector itself
## (before_each/after_each), because the collector is static state shared with
## GUTCheck's own self-coverage run.


## Instrument [param source] as script [param sid] and register it with the
## collector. Returns the GUTCheckInstrumentResult.
static func instrument(source: String, sid: int, conservative: bool = false) -> GUTCheckInstrumentResult:
	var instrumenter := GUTCheckInstrumenter.new()
	var path := "res://virtual_harness_%d.gd" % sid
	var result := instrumenter.instrument(source, sid, path, conservative)
	GUTCheckCollector.register_script(sid, path, result.probe_count, result.script_map)
	return result


## Compile a source string into a fresh, unnamed GDScript. Returns null when it
## does not compile. A class_name line is blanked first (same line count) so a
## script that is already registered globally can be compiled a second time.
static func compile(source: String) -> GDScript:
	var script := GDScript.new()
	script.source_code = strip_class_name(source)
	if script.reload() != OK:
		return null
	return script


## Blank a leading `class_name X` (keeping any `extends` on the same line), so
## re-compiling a project script does not collide with its global class.
static func strip_class_name(source: String) -> String:
	var re := RegEx.new()
	re.compile("(?m)^class_name\\s+[A-Za-z_][A-Za-z0-9_]*\\s*")
	return re.sub(source, "", true)


## {line_number: hit_count} for every line that gets a DA record — the same set
## and the same numbers the LCOV exporter emits.
static func da_lines(result: GUTCheckInstrumentResult, sid: int) -> Dictionary:
	var hits: PackedInt32Array = GUTCheckCollector.get_hits()[sid]
	var ctx := GUTCheckCoverageComputer.build_script_context(result.script_map, hits)
	var out: Dictionary = {}
	for ln: int in ctx.da_lines:
		out[ln] = GUTCheckCoverageComputer.get_line_hit_count(
			ln, ctx.line_probes, hits, ctx.branch_line_hits)
	return out


## Branch hit counts on [param line], ordered by (block_id, branch_id).
static func branch_hits(result: GUTCheckInstrumentResult, sid: int, line: int) -> Array[int]:
	var hits: PackedInt32Array = GUTCheckCollector.get_hits()[sid]
	var on_line: Array = []
	for b in result.script_map.branches:
		if b.line_number == line:
			on_line.append(b)
	on_line.sort_custom(func(a, b):
		return a.block_id < b.block_id or (a.block_id == b.block_id and a.branch_id < b.branch_id))
	var out: Array[int] = []
	for b in on_line:
		out.append(GUTCheckCoverageComputer.get_branch_hit_count(b, hits))
	return out


## {function_name: hit_count}, as FNDA records report them.
static func function_hits(result: GUTCheckInstrumentResult, sid: int) -> Dictionary:
	var hits: PackedInt32Array = GUTCheckCollector.get_hits()[sid]
	var ctx := GUTCheckCoverageComputer.build_script_context(result.script_map, hits)
	var out: Dictionary = {}
	for f in result.script_map.functions:
		out[GUTCheckCoverageComputer.qualified_func_name(f)] = \
			GUTCheckCoverageComputer.function_hit_count(f, ctx, hits)
	return out


## Undo instrumentation textually: drop every `GUTCheckCollector.hit(sid,p);`
## prefix and unwrap every `GUTCheckCollector.<fn>(sid, ids..., EXPR)` back to
## EXPR. Only calls whose first argument is [param sid] are probes, so source
## that itself mentions GUTCheckCollector (GUTCheck's own code) is left alone.
## Returns {"source": String, "ids": Array[int]} where ids lists every probe id
## found, in source order (repeats included).
static func strip_probes(instrumented: String, sid: int = -1) -> Dictionary:
	var ids: Array[int] = []
	var out := ""
	var i := 0
	var re := RegEx.new()
	var sid_pat := str(sid) if sid >= 0 else "\\d+"
	re.compile("GUTCheckCollector\\.(hit_br2rng|hit_br2|br2rng|hit|br2|br|rng)\\(" + sid_pat + ",")
	while i < instrumented.length():
		var m := re.search(instrumented, i)
		if m == null:
			out += instrumented.substr(i)
			break
		var at := m.get_start()
		out += instrumented.substr(i, at - i)
		var fn_name := m.get_string(1)
		var paren := at + "GUTCheckCollector.".length() + fn_name.length()
		var close := _matching_paren(instrumented, paren)
		if close < 0:
			# Unbalanced: keep the rest verbatim so the round-trip check
			# reports a mismatch instead of looping from index 0.
			out += instrumented.substr(at)
			break
		var args := _split_top_level(instrumented.substr(paren + 1, close - paren - 1))
		# hit(sid, pid) carries no wrapped expression; everything else wraps
		# its LAST argument and returns it unchanged.
		var id_args: Array = args.slice(1) if fn_name == "hit" else args.slice(1, args.size() - 1)
		for a in id_args:
			ids.append(int(a.strip_edges()))
		if fn_name == "hit":
			var after := close + 1
			if after < instrumented.length() and instrumented[after] == ";":
				after += 1
			i = after
		else:
			# Re-strip the wrapped expression: it can itself contain probes
			# (a lambda body inside a call argument, a nested ternary).
			var inner := strip_probes(args[args.size() - 1].trim_prefix(" "), sid)
			ids.append_array(inner.ids)
			out += inner.source
			i = close + 1
	return {"source": out, "ids": ids}


## Index of the `)` closing the `(` at [param open], skipping string literals.
static func _matching_paren(s: String, open: int) -> int:
	var depth := 0
	var i := open
	var quote := ""
	while i < s.length():
		var c := s[i]
		if quote != "":
			if c == "\\":
				i += 2
				continue
			if s.substr(i, quote.length()) == quote:
				i += quote.length()
				quote = ""
				continue
		elif c == "#":
			i = _skip_comment(s, i)
			continue
		elif c == "\"" or c == "'":
			quote = c.repeat(3) if s.substr(i, 3) == c.repeat(3) else c
			i += quote.length()
			continue
		elif c == "(" or c == "[" or c == "{":
			depth += 1
		elif c == ")" or c == "]" or c == "}":
			depth -= 1
			if depth == 0:
				return i
		i += 1
	return -1


## Index of the newline ending the `#` comment that starts at [param at]
## (or the end of [param s]), so comment text is never read as syntax.
static func _skip_comment(s: String, at: int) -> int:
	var nl := s.find("\n", at)
	return s.length() if nl < 0 else nl


## Split a call's argument text on top-level commas (not inside brackets or
## strings). Keeps whitespace so the wrapped expression round-trips exactly.
static func _split_top_level(args: String) -> Array[String]:
	var parts: Array[String] = []
	var depth := 0
	var start := 0
	var i := 0
	var quote := ""
	while i < args.length():
		var c := args[i]
		if quote != "":
			if c == "\\":
				i += 2
				continue
			if args.substr(i, quote.length()) == quote:
				i += quote.length()
				quote = ""
				continue
		elif c == "#":
			i = _skip_comment(args, i)
			continue
		elif c == "\"" or c == "'":
			quote = c.repeat(3) if args.substr(i, 3) == c.repeat(3) else c
			i += quote.length()
			continue
		elif c == "(" or c == "[" or c == "{":
			depth += 1
		elif c == ")" or c == "]" or c == "}":
			depth -= 1
		elif c == "," and depth == 0:
			parts.append(args.substr(start, i - start))
			start = i + 1
		i += 1
	parts.append(args.substr(start))
	return parts


## Mark every error GUT tracked during the current test as handled. Corpus and
## fuzz suites compile code on purpose and assert on the result themselves; a
## compile failure is reported by their own asserts, not as a stray engine
## error.
static func handle_tracked_errors(test: GutTest) -> void:
	for e in test.get_errors():
		e.handled = true
