extends RefCounted
## Seeded random GDScript program generator for the coverage fuzz suite.
##
## The trick that makes the fuzz suite self-checking: every "probe-able" simple
## statement the generator emits appends ITS OWN LINE NUMBER to a trace array
## (`t.append(<line>)`). Running the ORIGINAL, uninstrumented program therefore
## yields ground truth for free — the number of times line L ran is
## `trace.count(L)`, measured by the engine itself, not by GUTCheck. The suite
## then checks GUTCheck's numbers against that.
##
## Besides the source, generate() returns `checks`: structural facts about
## compound statements that let the suite derive expected header/branch counts
## from the same trace:
##   {"kind": "if",    "header": H, "reach": M, "body": B}
##       if-header H is reached exactly as often as marker line M runs (M is
##       the statement right before the `if`); its TRUE branch is taken as
##       often as the first body line B runs.
##   {"kind": "for",   "header": H, "reach": M, "body": B}
##       the iterable is evaluated once per reach; the body runs B times.
##   {"kind": "while", "header": H, "reach": M, "body": B}
##       the condition is evaluated reach + body times (it runs once more than
##       the body for every entry, since no generated loop breaks).
##   {"kind": "match", "header": H, "reach": M}
## and `lines`: every line number that appends itself to the trace.
##
## Typed loops (`for x: int in ...` with `:=` inference in the body) are only
## emitted when `typed_loops` is true, because they exercise a known
## limitation that the instrumenter handles via its conservative retry.

const INDENT := "\t"

var _rng := RandomNumberGenerator.new()
var _lines: PackedStringArray = []
var _trace_lines: Array[int] = []
var _checks: Array[Dictionary] = []
var _counter := 0
var typed_loops := false
var max_depth := 3


func generate(seed_value: int, function_count: int = 3) -> Dictionary:
	_rng.seed = seed_value
	_lines = PackedStringArray()
	_trace_lines = []
	_checks = []
	_counter = 0
	_emit(0, "extends RefCounted")
	_emit(0, "")
	var names: Array[String] = []
	for k in range(function_count):
		var fname := "f%d" % k
		names.append(fname)
		_emit(0, "")
		_emit(0, "func %s(t: Array, n: int) -> void:" % fname)
		_block(1, ["n"], 0)
	return {
		"source": "\n".join(_lines) + "\n",
		"functions": names,
		"trace_lines": _trace_lines,
		"checks": _checks,
	}


# --- emission helpers --------------------------------------------------------

func _next_line() -> int:
	return _lines.size() + 1


func _emit(depth: int, text: String) -> int:
	_lines.append(INDENT.repeat(depth) + text if text != "" else "")
	return _lines.size()


## A plain `t.append(<own line>)`. Every block starts with one so each
## compound statement has a known "first body line".
func _simple(depth: int) -> int:
	var ln := _next_line()
	_emit(depth, "t.append(%d)" % ln)
	_trace_lines.append(ln)
	return ln


func _fresh(prefix: String) -> String:
	_counter += 1
	return "%s%d" % [prefix, _counter]


## A deterministic int condition over the in-scope variables.
func _cond(vars: Array) -> String:
	var v: String = vars[_rng.randi_range(0, vars.size() - 1)]
	match _rng.randi_range(0, 3):
		0:
			return "(%s + %d) %% %d == 0" % [v, _rng.randi_range(0, 3), _rng.randi_range(2, 3)]
		1:
			return "%s > %d" % [v, _rng.randi_range(0, 4)]
		2:
			var w: String = vars[_rng.randi_range(0, vars.size() - 1)]
			return "%s %% 2 == 0 and %s < %d" % [v, w, _rng.randi_range(1, 5)]
		_:
			return "not (%s == %d)" % [v, _rng.randi_range(0, 3)]


# --- statements ----------------------------------------------------------------

func _block(depth: int, vars: Array, nesting: int) -> void:
	_simple(depth)
	for _i in range(_rng.randi_range(0, 2)):
		_statement(depth, vars, nesting)


func _statement(depth: int, vars: Array, nesting: int) -> void:
	var can_nest := nesting < max_depth
	var roll := _rng.randi_range(0, 11 if can_nest else 4)
	match roll:
		0, 1:
			_simple(depth)
		2:
			_ternary(depth, vars)
		3:
			_multiline_call(depth)
		4:
			_semicolons(depth)
		5, 6:
			_if(depth, vars, nesting)
		7:
			_for(depth, vars, nesting)
		8:
			_while(depth, vars, nesting)
		9:
			_match(depth, vars, nesting)
		10:
			_multiline_if(depth, vars, nesting)
		_:
			_lambda(depth, vars)


func _ternary(depth: int, vars: Array) -> void:
	var ln := _next_line()
	_emit(depth, "t.append(%d if %s else %d)" % [ln, _cond(vars), ln])
	_trace_lines.append(ln)


func _multiline_call(depth: int) -> void:
	var ln := _next_line()
	_emit(depth, "t.append(")
	_emit(depth + 1, "%d" % ln)
	_emit(depth, ")")
	_trace_lines.append(ln)


func _semicolons(depth: int) -> void:
	var ln := _next_line()
	var v := _fresh("_s")
	_emit(depth, "var %s := %d; t.append(%d)" % [v, ln, ln])
	_trace_lines.append(ln)


func _if(depth: int, vars: Array, nesting: int) -> void:
	var reach := _simple(depth)
	var header := _emit(depth, "if %s:" % _cond(vars))
	var body := _next_line()
	_block(depth + 1, vars, nesting + 1)
	_checks.append({"kind": "if", "header": header, "reach": reach, "body": body})
	if _rng.randi_range(0, 1) == 1:
		_emit(depth, "elif %s:" % _cond(vars))
		_block(depth + 1, vars, nesting + 1)
	match _rng.randi_range(0, 2):
		0:
			pass
		1:
			_emit(depth, "else:")
			_block(depth + 1, vars, nesting + 1)
		_:
			var ln := _next_line()
			_emit(depth, "else: t.append(%d)" % ln)
			_trace_lines.append(ln)


func _multiline_if(depth: int, vars: Array, nesting: int) -> void:
	var reach := _simple(depth)
	var header := _emit(depth, "if (%s" % _cond(vars))
	_emit(depth + 2, "or %s):" % _cond(vars))
	var body := _next_line()
	_block(depth + 1, vars, nesting + 1)
	_checks.append({"kind": "if", "header": header, "reach": reach, "body": body})


func _for(depth: int, vars: Array, nesting: int) -> void:
	var reach := _simple(depth)
	var v := _fresh("i")
	var header: int
	var inner: Array = vars.duplicate()
	inner.append(v)
	if typed_loops and _rng.randi_range(0, 1) == 1:
		var arr := _fresh("arr")
		_emit(depth, "var %s: Array[int] = [%d, %d]" % [arr, _rng.randi_range(0, 3), _rng.randi_range(0, 3)])
		# `reach` must be a trace line directly before the header.
		reach = _simple(depth)
		header = _emit(depth, "for %s in %s:" % [v, arr])
		var body := _next_line()
		_simple(depth + 1)
		# `:=` inference from the element type — the typed-loop limitation.
		var y := _fresh("_y")
		_emit(depth + 1, "var %s := %s + 1" % [y, v])
		for _i in range(_rng.randi_range(0, 1)):
			_statement(depth + 1, inner, nesting + 1)
		_checks.append({"kind": "for", "header": header, "reach": reach, "body": body})
		return
	header = _emit(depth, "for %s in range(%d):" % [v, _rng.randi_range(0, 3)])
	var body := _next_line()
	_block(depth + 1, inner, nesting + 1)
	_checks.append({"kind": "for", "header": header, "reach": reach, "body": body})


func _while(depth: int, vars: Array, nesting: int) -> void:
	var w := _fresh("w")
	_emit(depth, "var %s := 0" % w)
	var reach := _simple(depth)
	var header := _emit(depth, "while %s < %d:" % [w, _rng.randi_range(0, 3)])
	var body := _next_line()
	var inner: Array = vars.duplicate()
	inner.append(w)
	_block(depth + 1, inner, nesting + 1)
	_emit(depth + 1, "%s += 1" % w)
	_checks.append({"kind": "while", "header": header, "reach": reach, "body": body})


func _match(depth: int, vars: Array, nesting: int) -> void:
	var reach := _simple(depth)
	var v: String = vars[_rng.randi_range(0, vars.size() - 1)]
	var header := _emit(depth, "match %s %% 3:" % v)
	_emit(depth + 1, "0:")
	_block(depth + 2, vars, nesting + 1)
	var ln := _next_line()
	_emit(depth + 1, "1: t.append(%d)" % ln)
	_trace_lines.append(ln)
	_emit(depth + 1, "_:")
	_block(depth + 2, vars, nesting + 1)
	_checks.append({"kind": "match", "header": header, "reach": reach})


func _lambda(depth: int, vars: Array) -> void:
	# Single-line lambda defined, then called on the next line, which appends
	# its own line number either through the lambda or directly.
	var f := _fresh("_fn")
	# The definition line is executable but not a trace line.
	_emit(depth, "var %s := func(x: int) -> int: return x" % f)
	var call_ln := _next_line()
	_emit(depth, "t.append(%s.call(%d) if %s else %d)" % [f, call_ln, _cond(vars), call_ln])
	_trace_lines.append(call_ln)
