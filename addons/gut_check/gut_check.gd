class_name GUTCheck
## Main facade for GUTCheck code coverage.
##
## Usage from hook scripts:
##   var gc = GUTCheck.new()
##   gc.instrument_scripts()    # in pre-run hook
##   gc.export_coverage()       # in post-run hook

const DEFAULT_CONFIG_PATH := "res://.gutcheck.json"

const DEFAULT_CONFIG := {
	"source_dirs": ["res://"],
	"exclude_patterns": ["**/test_*.gd", "**/addons/**"],
	"lcov_output": "res://coverage.lcov",
	"coverage_target": 0.0,
	"fail_on_skipped": false,
	"cobertura_output": "",
	"merge_inputs": [],
	"instrument_tool_scripts": false,
}

var _config: Dictionary = {}
var _registry: GUTCheckScriptRegistry
var _instrumenter: GUTCheckInstrumenter
var _skipped_scripts: Array[String] = []
var _tool_scripts: Array[String] = []


func _init():
	_registry = GUTCheckScriptRegistry.new()
	_instrumenter = GUTCheckInstrumenter.new()


## Load configuration from .gutcheck.json, merging with defaults.
func load_config(path: String = DEFAULT_CONFIG_PATH) -> Dictionary:
	_config = DEFAULT_CONFIG.duplicate(true)

	if not FileAccess.file_exists(path):
		return _config

	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		push_warning("GUTCheck: Could not open config file: %s" % path)
		return _config

	var json := JSON.new()
	var err := json.parse(file.get_as_text())
	file.close()

	if err != OK:
		push_warning("GUTCheck: Error parsing config: %s" % json.get_error_message())
		return _config

	if not (json.data is Dictionary):
		push_warning("GUTCheck: Config root in %s must be a JSON object — using defaults" % path)
		return _config

	var user_config: Dictionary = json.data
	for key: String in user_config:
		if not DEFAULT_CONFIG.has(key):
			push_warning("GUTCheck: Unknown config key '%s' in %s (typo?)" % [key, path])
			continue
		var value: Variant = user_config[key]
		if not _accept_config_value(key, value, path):
			continue
		if DEFAULT_CONFIG[key] is float:
			value = float(value)
			if key == "coverage_target" and (value < 0.0 or value > 100.0):
				# Clamp rather than fall back to the default: the default (0)
				# would silently disable the gate, hiding the config mistake.
				push_warning("GUTCheck: coverage_target %s is outside 0-100 in %s — clamping" % [str(value), path])
				value = clampf(value, 0.0, 100.0)
		_config[key] = value
	return _config


## True when a user-supplied config value has a usable type for `key`.
## Warns and returns false otherwise, so a mistyped value degrades to the
## default with a clear message instead of a typed-assignment script error.
func _accept_config_value(key: String, value: Variant, path: String) -> bool:
	var expected: Variant = DEFAULT_CONFIG[key]
	if expected is float:
		if value is float or value is int:
			return true
		return _reject_config_value(key, "a number", value, path)
	if expected is bool:
		if value is bool:
			return true
		return _reject_config_value(key, "true or false", value, path)
	if expected is String:
		if value is String:
			return true
		return _reject_config_value(key, "a string", value, path)
	if expected is Array:
		if not (value is Array):
			return _reject_config_value(key, "an array of strings", value, path)
		for item in value:
			if not (item is String):
				return _reject_config_value(key, "an array of strings", item, path)
		return true
	return true


func _reject_config_value(key: String, expected: String, value: Variant, path: String) -> bool:
	push_warning("GUTCheck: Config key '%s' in %s must be %s, got %s — using default" % [
		key, path, expected, type_string(typeof(value))])
	return false


## Discover and instrument all source scripts based on config.
## Uses a two-phase approach so that GutCheck's own scripts can be
## instrumented: phase 1 tokenizes/classifies/instruments while instances
## exist, phase 2 frees those instances then reloads the modified scripts.
func instrument_scripts() -> void:
	if _config.is_empty():
		load_config()

	# Phase 2 nulls the pipeline (see below), so recreate it every run. The
	# registry starts past every script id this process has registered:
	# scripts still carrying a previous run's probes must never share an id
	# with a script this run registers (see the shadow step below).
	_registry = GUTCheckScriptRegistry.new(GUTCheckCollector.peek_next_script_id())
	_instrumenter = GUTCheckInstrumenter.new()

	GUTCheckCollector.clear()
	_skipped_scripts.clear()
	_tool_scripts.clear()
	var include_tool: bool = _config.get("instrument_tool_scripts", false)

	# Phase 1: tokenize, classify, instrument, register with collector.
	# The instrumenter/tokenizer/classifier instances are alive during this phase.
	var pending: Array = []  # Array of {path, source, script}
	var source_files := _discover_source_files()
	var inner_class_scripts: Array[String] = []
	for path in source_files:
		if _is_probe_runtime(path):
			continue
		if not include_tool and _is_tool_script(path):
			_tool_scripts.append(path)
			continue
		if _has_inner_classes(path):
			inner_class_scripts.append(path)
			continue
		var entry: Dictionary = _prepare_file(path)
		if not entry.is_empty():
			pending.append(entry)

	# Phase 1b: attempt inner-class scripts. These are risky because reload()
	# creates new type identities for inner classes, which can break typed
	# references in scripts outside source_dirs. We attempt instrumentation
	# but roll back on compile failure.
	for path in inner_class_scripts:
		var entry: Dictionary = _prepare_file(path)
		if not entry.is_empty():
			entry["has_inner_classes"] = true
			pending.append(entry)

	# Scripts instrumented by a previous run in this process but not selected
	# this run keep executing probes compiled with old script ids, which the
	# clear() above discarded. Give each old id a shadow hit array so those
	# probes land harmlessly instead of indexing a missing id or another
	# script's counters. (Selected scripts are re-instrumented below and
	# re-marked on success; the ones that end up skipped get their shadow in
	# _skip_script.)
	var reselected := {}
	for entry in pending:
		reselected[entry.path] = true
	for prev_path in GUTCheckCollector.get_instrumented_source_paths():
		if not reselected.has(prev_path):
			GUTCheckCollector.register_shadow_for(prev_path)

	# Free the instrumenter pipeline so no instances of GutCheck scripts
	# exist when we reload them. This is what allows self-instrumentation.
	_instrumenter = null
	_registry = null

	# Phase 2: reload all instrumented scripts now that the pipeline is freed.
	# Inner-class scripts are reloaded last so that if they break typed refs,
	# the non-inner-class scripts are already successfully reloaded.
	# Scripts with a function currently on the call stack (e.g. a user's own
	# hook script) must not be reloaded at all — see _reload_file.
	var executing_paths := _capture_executing_script_paths()
	var inner_class_entries: Array = []
	for entry in pending:
		if entry.get("has_inner_classes", false):
			inner_class_entries.append(entry)
		else:
			_reload_file(entry, executing_paths)
	for entry in inner_class_entries:
		_reload_file(entry, executing_paths)

	if not _tool_scripts.is_empty():
		print("GUTCheck: left %d @tool script(s) out of coverage (they also run in the editor); set \"instrument_tool_scripts\": true to include them" % _tool_scripts.size())

	GUTCheckCollector.enable()


## Scripts left out of coverage because they are @tool scripts (and
## instrument_tool_scripts is off). Not counted as skipped: excluding them is
## the configured behaviour, like an exclude pattern.
func get_tool_scripts() -> Array[String]:
	return _tool_scripts


## Return scripts that were skipped during instrumentation.
func get_skipped_scripts() -> Array[String]:
	return _skipped_scripts


## Export coverage data to LCOV file. When `merge_inputs` lists other LCOV
## tracefiles (e.g. from parallel or sharded test runs), this run's coverage is
## merged with them into a single combined tracefile at lcov_output.
func export_coverage() -> int:
	GUTCheckCollector.disable()

	var output_path: String = _config.get("lcov_output", DEFAULT_CONFIG.lcov_output)
	var exporter := GUTCheckLcovExporter.new()

	var merge_inputs: Array = _config.get("merge_inputs", [])
	if merge_inputs.is_empty():
		return exporter.export_lcov(output_path)

	# Combine this run's coverage with the listed tracefiles. add_content takes
	# the live LCOV first so its records are present even if an input is missing.
	var merger := GUTCheckLcovMerger.new()
	merger.add_content(exporter.generate_lcov())
	var input_err := OK
	for input_path in merge_inputs:
		var add_err := merger.add_file(input_path)
		if add_err != OK and input_err == OK:
			input_err = add_err
	# Always write the best-effort merge, but surface an unreadable input so a
	# misconfigured CI job can detect a partial merge rather than silently
	# shipping incomplete coverage. A write error takes precedence.
	var write_err := merger.write_merged(output_path)
	return write_err if write_err != OK else input_err


## Export coverage data to Cobertura XML file.
func export_cobertura() -> int:
	var output_path: String = _config.get("cobertura_output", "")
	if output_path.is_empty():
		return OK  # Not configured, skip silently
	var exporter := GUTCheckCoberturaExporter.new()
	return exporter.export_cobertura(output_path)


## Print a coverage summary. Pass a GUT logger for integration, or null for print().
## When a previous LCOV file exists at the configured lcov_output path, the
## summary also shows the delta from that run.
func print_summary(logger = null) -> void:
	var output_path: String = _config.get("lcov_output", DEFAULT_CONFIG.lcov_output)
	var previous := _parse_previous_lcov(output_path)
	var report := _build_coverage_report()

	# Coverage output always goes to print() so it's visible regardless of
	# GUT log level. The logger is only used for warnings.
	var log_fn := func(msg: String) -> void:
		print(msg)

	var warn_fn := func(msg: String) -> void:
		if logger != null and logger.has_method("warn"):
			logger.warn(msg)
		else:
			print(msg)

	# Header
	var delta_str := ""
	if not previous.is_empty():
		var prev_pct: float = previous.get("_total_percentage", 0.0)
		var diff: float = report.total_line_pct - prev_pct
		if abs(diff) >= 0.05:
			delta_str = " (%s%.1f%%)" % ["+" if diff > 0 else "", diff]
	log_fn.call("GUTCheck: %d/%d lines covered (%.1f%%)%s" % [
		report.total_lines_hit, report.total_lines_found, report.total_line_pct, delta_str])

	if report.total_branches_found > 0:
		log_fn.call("GUTCheck: %d/%d branches covered (%.1f%%)" % [
			report.total_branches_hit, report.total_branches_found, report.total_branch_pct])

	log_fn.call("GUTCheck: %d/%d functions covered (%.1f%%)" % [
		report.total_funcs_hit, report.total_funcs_found, report.total_func_pct])

	# Table header
	log_fn.call("")
	var header := "%-40s | %7s | %7s | %7s | %s" % ["File", "% Lines", "% Branch", "% Funcs", "Uncovered Lines"]
	log_fn.call(header)
	var sep := "%s-|-%s-|-%s-|-%s-|-%s" % [
		"-".repeat(40), "-".repeat(7), "-".repeat(8), "-".repeat(7), "-".repeat(20)]
	log_fn.call(sep)

	# Sort scripts by line coverage ascending (worst first)
	var sorted_scripts: Array = report.scripts.duplicate()
	sorted_scripts.sort_custom(func(a, b): return a.line_pct < b.line_pct)

	for s in sorted_scripts:
		var short_path: String = s.path
		short_path = GUTCheckPathUtil.strip_res_prefix(short_path)
		if short_path.length() > 40:
			short_path = "..." + short_path.right(37)

		var uncovered_str: String = _format_line_ranges(s.uncovered_lines)
		if uncovered_str.length() > 40:
			uncovered_str = uncovered_str.left(37) + "..."

		var branch_str := "   N/A " if s.branches_found == 0 else "%6.1f%%" % s.branch_pct

		var line_delta := ""
		if previous.has(s.path):
			var prev_pct: float = previous[s.path]
			var diff: float = s.line_pct - prev_pct
			if abs(diff) >= 0.05:
				line_delta = " %s%.1f" % ["+" if diff > 0 else "", diff]

		var line_str := "%5.1f%%%s" % [s.line_pct, line_delta]

		log_fn.call("%-40s | %7s | %8s | %6.1f%% | %s" % [
			short_path, line_str, branch_str, s.func_pct, uncovered_str])

	log_fn.call(sep)

	# Totals row
	var total_branch_str := "   N/A " if report.total_branches_found == 0 else "%6.1f%%" % report.total_branch_pct
	log_fn.call("%-40s | %6.1f%% | %8s | %6.1f%% |" % [
		"All files", report.total_line_pct, total_branch_str, report.total_func_pct])

	# Warn about top uncovered files
	if sorted_scripts.size() > 0 and sorted_scripts[0].line_pct < 50.0:
		warn_fn.call("")
		warn_fn.call("GUTCheck: Files with lowest coverage:")
		var count := 0
		for s in sorted_scripts:
			if count >= 5 or s.line_pct >= 50.0:
				break
			var short_path: String = s.path
			short_path = GUTCheckPathUtil.strip_res_prefix(short_path)
			warn_fn.call("  %5.1f%%  %s" % [s.line_pct, short_path])
			count += 1


## Build a detailed coverage report from collector data.
func _build_coverage_report() -> Dictionary:
	var script_paths := GUTCheckCollector.get_script_paths()
	var all_hits := GUTCheckCollector.get_hits()
	var all_maps := GUTCheckCollector.get_script_maps()

	var script_reports: Array = []
	for sid: int in script_paths:
		var path: String = script_paths[sid]
		var hits: PackedInt32Array = all_hits.get(sid, PackedInt32Array())
		var script_map = all_maps.get(sid)
		if script_map == null:
			continue
		var s: Dictionary = GUTCheckCoverageComputer.compute_script_coverage(script_map, hits)
		s["path"] = path
		script_reports.append(s)

	var totals: Dictionary = GUTCheckCoverageComputer.aggregate_coverage(script_reports)
	totals["scripts"] = script_reports
	return totals


## Parse a previous LCOV file to extract per-file line coverage percentages.
## Returns {path: percentage, "_total_percentage": float} or empty dict if unavailable.
func _parse_previous_lcov(lcov_path: String) -> Dictionary:
	if not FileAccess.file_exists(lcov_path):
		return {}
	var file := FileAccess.open(lcov_path, FileAccess.READ)
	if file == null:
		return {}
	var content := file.get_as_text()
	file.close()
	var project_path := ProjectSettings.globalize_path("res://")
	return GUTCheckCoverageComputer.parse_lcov_content(content, project_path)


## Format an array of line numbers into compact ranges like "5-8,12,15-20".
func _format_line_ranges(line_numbers: Array[int]) -> String:
	return GUTCheckCoverageComputer.format_line_ranges(line_numbers)


## Check whether coverage meets the configured target.
func is_coverage_passing() -> bool:
	return gate_failures().is_empty()


## Human-readable reasons the coverage gate fails, empty when passing.
## Reads skip state from the collector rather than this instance so the
## post-run hook's fresh GUTCheck sees skips recorded by the pre-run hook.
func gate_failures() -> Array[String]:
	var failures: Array[String] = []

	if _config.get("fail_on_skipped", false):
		var skipped := GUTCheckCollector.get_skipped_paths()
		if not skipped.is_empty():
			failures.append("%d script(s) could not be instrumented and fail_on_skipped is enabled" % skipped.size())

	var target: float = _config.get("coverage_target", 0.0)
	if target > 0.0:
		var merge_inputs: Array = _config.get("merge_inputs", [])
		if merge_inputs.is_empty():
			var report := _build_coverage_report()
			if report.total_line_pct < target:
				failures.append("line coverage %.1f%% is below target %.1f%%" % [report.total_line_pct, target])
		else:
			# In a sharded run one shard's live coverage says nothing about
			# the suite — gate on the same merged totals export_coverage()
			# writes, or a shard that covers its own slice well would pass a
			# target the combined run misses (and vice versa).
			var merged_pct := _merged_line_pct(merge_inputs)
			if merged_pct < target:
				failures.append("merged line coverage %.1f%% is below target %.1f%% (this run + %d merge input(s))" % [
					merged_pct, target, merge_inputs.size()])

	return failures


## Total line coverage of this run's collector data combined with the
## merge_inputs tracefiles — the same merge export_coverage() produces.
func _merged_line_pct(merge_inputs: Array) -> float:
	var merger := GUTCheckLcovMerger.new()
	merger.add_content(GUTCheckLcovExporter.new().generate_lcov())
	for input_path in merge_inputs:
		# Unreadable inputs are already surfaced by export_coverage(); the
		# gate just evaluates whatever can be merged.
		merger.add_file(input_path)
	var parsed: Dictionary = GUTCheckCoverageComputer.parse_lcov_content(
		merger.generate_merged(), ProjectSettings.globalize_path("res://"))
	return parsed.get("_total_percentage", 0.0)


func _discover_source_files() -> Array[String]:
	var source_dirs: Array = _config.get("source_dirs", DEFAULT_CONFIG.source_dirs)
	var exclude_patterns: Array = _config.get("exclude_patterns", DEFAULT_CONFIG.exclude_patterns)
	var files: Array[String] = []
	var seen: Dictionary = {}

	for dir_path: String in source_dirs:
		_scan_directory(dir_path, files, exclude_patterns, seen)

	return files


func _scan_directory(dir_path: String, files: Array[String], exclude_patterns: Array, seen: Dictionary) -> void:
	var dir := DirAccess.open(dir_path)
	if dir == null:
		push_warning("GUTCheck: Could not open directory: %s" % dir_path)
		return

	# Respect .gdignore — Godot's convention for ignoring directories
	if dir.file_exists(".gdignore"):
		return

	dir.list_dir_begin()
	var file_name := dir.get_next()

	while file_name != "":
		var full_path := dir_path.path_join(file_name)

		if dir.current_is_dir():
			if not file_name.begins_with("."):
				_scan_directory(full_path, files, exclude_patterns, seen)
		elif file_name.ends_with(".gd"):
			if not _is_excluded(full_path, exclude_patterns) and not seen.has(full_path):
				seen[full_path] = true
				files.append(full_path)

		file_name = dir.get_next()

	dir.list_dir_end()


func _is_excluded(path: String, patterns: Array) -> bool:
	return GUTCheckCoverageComputer.is_excluded(path, patterns)


## Scripts that must be excluded from instrumentation:
## - coverage_collector.gd: called by every probe, would cause infinite recursion
## - gut_check.gd: the facade is executing instrument_scripts(), can't reload self
## - Data classes (line_info, function_info, class_info, branch_info, script_map,
##   instrument_result): live instances exist in the pending instrumentation queue
##   and in the collector's script maps — hot-reloading the objects that carry
##   the probe bookkeeping mid-instrumentation isn't worth the risk
##
## Uses path-based detection: files must be under the gut_check addon directory.
## Previous versions matched by filename alone, which could accidentally exclude
## user scripts with the same name (e.g., a user's "script_map.gd").
const _PROBE_RUNTIME_PATHS: Array[String] = [
	"gut_check/collector/coverage_collector.gd",
	"gut_check/gut_check.gd",
	"gut_check/parser/line_info.gd",
	"gut_check/parser/function_info.gd",
	"gut_check/parser/class_info.gd",
	"gut_check/parser/branch_info.gd",
	"gut_check/parser/script_map.gd",
	"gut_check/instrumenter/instrument_result.gd",
]

func _is_probe_runtime(path: String) -> bool:
	if "addons/gut_check/" not in path:
		return false
	for suffix in _PROBE_RUNTIME_PATHS:
		if path.ends_with(suffix):
			return true
	return false


## True if the script is a @tool script. The annotation must precede the
## class body, so only the leading annotations are inspected (comments and
## blank lines skipped; `@tool extends Node` on one line counts).
func _is_tool_script(path: String) -> bool:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return false
	var source := file.get_as_text()
	file.close()
	return GUTCheckCoverageComputer.is_tool_script_source(source)


## Check if a source file contains inner class definitions. Scripts with inner
## classes cannot be safely reloaded at runtime because Godot creates new type
## identities for the inner classes, breaking typed references in other scripts.
func _has_inner_classes(path: String) -> bool:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return false
	var source := file.get_as_text()
	file.close()
	return GUTCheckCoverageComputer.has_inner_classes_in_source(source)


## Record a script that instrumentation had to skip. When a script map is
## available, the script is registered with the collector anyway — its hits
## stay zero-filled, so it shows up as 0% covered in the summary and exports
## instead of silently dropping out of the denominator, which would inflate
## the reported coverage.
func _skip_script(path: String, script_id: int, probe_count: int, script_map) -> void:
	_skipped_scripts.append(path)
	GUTCheckCollector.mark_skipped(path)
	if script_map != null:
		GUTCheckCollector.register_script(script_id, path, probe_count, script_map)
	# If a previous run left this script instrumented (it couldn't be restored
	# this run — e.g. it is currently executing), its old probes still fire;
	# give their old id a shadow array. No-op when the script was never
	# instrumented or its old id is this run's own registration.
	GUTCheckCollector.register_shadow_for(path)


## Phase 1: tokenize, classify, instrument a file. Returns a dict with
## {path, source, script} on success, or empty dict on failure.
func _prepare_file(path: String) -> Dictionary:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		# No source means no line structure to register — the file only shows
		# up in the skip warnings and the fail_on_skipped gate.
		push_warning("GUTCheck: Could not read file: %s" % path)
		_skip_script(path, -1, 0, null)
		return {}

	var source := file.get_as_text()
	file.close()

	var script_id := _registry.register(path)

	var result: GUTCheckInstrumentResult
	result = _instrumenter.instrument(source, script_id, path)
	if result == null:
		push_warning("GUTCheck: Instrumentation failed for: %s (skipping)" % path)
		# Classify the raw source so the file still registers with its
		# executable-line structure at 0% covered. If classification fails
		# too, the map is null and _skip_script only records the skip.
		var fallback_map: GUTCheckScriptMap = GUTCheckLineClassifier.new().classify(
			GUTCheckTokenizer.new().tokenize(source), path)
		_skip_script(path, script_id, 0, fallback_map)
		return {}

	# A script with no instrumentable lines (e.g. a declaration-only data
	# class: only var/const/signal/enum members) legitimately yields zero
	# probes. Register it so it still appears in coverage output as having
	# no coverable lines — don't treat it as a failure or reload it.
	if result.probe_count == 0:
		GUTCheckCollector.register_script(script_id, path, 0, result.script_map)
		return {}

	# Get the cached GDScript object — don't reload yet.
	var script = load(path) as GDScript
	if script == null:
		push_warning("GUTCheck: Could not load script for instrumentation: %s (skipping)" % path)
		_skip_script(path, script_id, result.probe_count, result.script_map)
		return {}

	return {
		"path": path,
		"source": result.source,
		"original_source": source,
		"script": script,
		"script_id": script_id,
		"probe_count": result.probe_count,
		"script_map": result.script_map,
	}


## Paths of scripts that have a function somewhere on the script call stack
## right now. Reloading one of those corrupts the VM mid-call (verified:
## SIGSEGV on Godot 4.7), so _reload_file refuses
## them. In a GUT run the stack at hook time is GUT itself plus the hook
## script, so this only triggers for a user-written hook inside source_dirs.
func _capture_executing_script_paths() -> Dictionary:
	var paths := {}
	for bt in Engine.capture_script_backtraces():
		for i in range(bt.get_frame_count()):
			paths[bt.get_frame_file(i)] = true
	return paths


## Phase 2: reload a previously instrumented script and register with collector.
func _reload_file(entry: Dictionary, executing_paths: Dictionary = {}) -> void:
	var path: String = entry.path
	var script: GDScript = entry.script
	# Restore from the on-disk text _prepare_file read, not from
	# script.source_code: when an instance is reused for a second run, the
	# script object still holds the previous run's instrumented source, whose
	# probes reference script ids the collector no longer has.
	var original_source: String = entry.original_source

	# Never hot-reload a script whose function is currently executing — the
	# running frame's bytecode and members are replaced under it.
	if executing_paths.has(path):
		push_warning("GUTCheck: %s is currently executing (a custom hook script?); cannot instrument (skipping)" % path)
		_skip_script(path, entry.script_id, entry.probe_count, entry.script_map)
		return

	# keep_state=true lets scripts with live instances be instrumented — true
	# for every autoload singleton, and for anything instantiated before the
	# pre-run hook. Godot swaps in the instrumented code while preserving the
	# instances: members keep their values, _ready() does not re-run, signal
	# connections survive, and the instances execute the instrumented source
	# afterwards, so their coverage is recorded. For a script with no
	# instances this is identical to a plain reload(). One engine-enforced
	# side effect: an instance suspended on `await` has that call canceled
	# (Godot warns "Canceling suspended execution"). Verified on 4.7.
	script.source_code = entry.source
	var err := script.reload(true)
	if err == OK:
		GUTCheckCollector.register_script(
			entry.script_id, path, entry.probe_count, entry.script_map)
		GUTCheckCollector.mark_instrumented_source(path, entry.script_id, entry.probe_count)
		return

	# The fully-instrumented source didn't compile. The usual culprit is a
	# `for x in typed: var y := x.foo()` whose loop var was widened to Variant
	# by iterable wrapping (GDScript can't infer `:=` from Variant). Retry with
	# conservative instrumentation (every for-loop header gets a line probe in
	# front instead of a wrapped iterable, losing only its branch pair) so the file keeps
	# all its other coverage instead of rolling back entirely.
	#
	# Skip the retry for GUTCheck's own scripts: re-instrumenting needs a fresh
	# instrumenter instance, and creating one mid self-instrumentation could
	# leave a live instance during the instrumenter script's own reload. (Our
	# own source compiles, so it never reaches here in practice.)
	if "addons/gut_check/" not in path:
		var retry := GUTCheckInstrumenter.new().instrument(
			original_source, entry.script_id, path, true)
		if retry != null and retry.probe_count > 0:
			script.source_code = retry.source
			if script.reload(true) == OK:
				push_warning("GUTCheck: %s — used conservative instrumentation (for-loop branches not measured) to avoid a compile failure" % path)
				GUTCheckCollector.register_script(
					entry.script_id, path, retry.probe_count, retry.script_map)
				GUTCheckCollector.mark_instrumented_source(path, entry.script_id, retry.probe_count)
				return

	# Still failing — restore the original source and skip the file. The
	# restore must also keep state: a plain reload() would refuse a script
	# with live instances and leave them running no code at all.
	push_warning("GUTCheck: Failed to compile instrumented script: %s (skipping)" % path)
	script.source_code = original_source
	if script.reload(true) == OK:
		# Only a successful restore means the old probes are gone; otherwise
		# the mark stays and _skip_script shadows the old id.
		GUTCheckCollector.unmark_instrumented_source(path)
	_skip_script(path, entry.script_id, entry.probe_count, entry.script_map)
