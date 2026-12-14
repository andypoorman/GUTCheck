class_name GUTCheckCollector
## Static coverage data collector. Instrumented scripts call hit(), br(), and
## rng() on this class to record line execution. Uses PackedInt32Array for
## fast indexed access.
##
## This class is entirely static so that instrumented scripts can reference it
## by class_name without needing an instance or autoload.
##
## NOT thread-safe. All instrumented code must run on the main thread.
## Loading instrumented scripts on background threads (e.g., ResourceLoader)
## may corrupt coverage data.


## script_id -> PackedInt32Array of hit counts (indexed by probe_id)
static var _hits: Dictionary = {}

## script_id -> source file path (res:// path)
static var _script_paths: Dictionary = {}

## script_id -> GUTCheckScriptMap
static var _script_maps: Dictionary = {}

## Paths of scripts that could not be instrumented. Kept here (not on the
## GUTCheck instance) because the pre-run and post-run hooks each build their
## own GUTCheck facade — this is the state that crosses that boundary so the
## post-run gate can react to skips.
static var _skipped_paths: Array[String] = []

## Whether collection is active
static var _enabled: bool = false

## When locked, clear() preserves instrumentation registrations and keeps
## collection enabled. Used for self-coverage so test cleanup doesn't
## destroy production instrumentation state.
static var _locked: bool = false


## Register a script for coverage tracking. Must be called before any hits
## are recorded for this script_id.
static func register_script(script_id: int, path: String, probe_count: int, script_map) -> void:
	var hits := PackedInt32Array()
	hits.resize(probe_count)
	_hits[script_id] = hits
	_script_paths[script_id] = path
	_script_maps[script_id] = script_map
	_next_script_id = maxi(_next_script_id, script_id + 1)


## Record a script that instrumentation had to skip.
static func mark_skipped(path: String) -> void:
	if not _skipped_paths.has(path):
		_skipped_paths.append(path)


static func get_skipped_paths() -> Array[String]:
	return _skipped_paths


# --- Instrumented-source bookkeeping ----------------------------------------
# Which script objects in this process currently hold instrumented source,
# with the script id and probe count their probes were compiled with. This is
# process state, not one run's data, so it survives clear(): a later run uses
# it to protect itself from probes compiled by an earlier one.

## path -> {"script_id": int, "probe_count": int}
static var _instrumented_sources: Dictionary = {}

## The lowest id never handed to register_script() in this process.
static var _next_script_id: int = 0


## A new run seeds its registry here so its ids can't collide with probes
## an earlier run compiled into scripts that are still loaded.
static func peek_next_script_id() -> int:
	return _next_script_id


## Record that the script at `path` now holds instrumented source compiled
## with these ids.
static func mark_instrumented_source(path: String, script_id: int, probe_count: int) -> void:
	_instrumented_sources[path] = {"script_id": script_id, "probe_count": probe_count}


## The script at `path` holds its original source again.
static func unmark_instrumented_source(path: String) -> void:
	_instrumented_sources.erase(path)


static func get_instrumented_source_paths() -> Array:
	return _instrumented_sources.keys()


## Give the probes an earlier run compiled into the script at `path` a hit
## array to land in, without making the script part of this run's report.
## A reused facade can drop a still-instrumented script from its selection;
## that script's instances keep executing probes aimed at a script id the
## new run's clear() discarded, and without a backing array those probes
## would index a missing id or, worse, another script's counters. No path
## or script map is registered, so reports and exports never see the shadow.
static func register_shadow_for(path: String) -> void:
	var info: Dictionary = _instrumented_sources.get(path, {})
	if info.is_empty():
		return
	var sid: int = info["script_id"]
	if _hits.has(sid):
		return  # a real registration owns this id
	var hits := PackedInt32Array()
	hits.resize(info["probe_count"])
	_hits[sid] = hits


## Record a hit on an executable line. Called by instrumented code via:
##   GUTCheckCollector.hit(sid, pid);original_statement
static func hit(script_id: int, probe_id: int) -> void:
	if _enabled:
		_hits[script_id][probe_id] += 1


## Record a hit and return the value unchanged. Used to wrap a match subject, or
## a condition when only one side of the branch is tracked:
##   match GUTCheckCollector.br(sid, pid, state):
static func br(script_id: int, probe_id: int, value: Variant) -> Variant:
	if _enabled:
		_hits[script_id][probe_id] += 1
	return value


## Record a branch hit into one of two probes depending on truthiness.
## Used for if/elif/while to track both true and false branches:
##   if GUTCheckCollector.br2(sid, true_pid, false_pid, condition):
static func br2(script_id: int, true_pid: int, false_pid: int, value: Variant) -> Variant:
	if _enabled:
		if value:
			_hits[script_id][true_pid] += 1
		else:
			_hits[script_id][false_pid] += 1
	return value


## Record a line hit AND a branch hit. Fires the line probe (pid) plus
## the appropriate branch probe (true_pid or false_pid) in one call.
##   if GUTCheckCollector.hit_br2(sid, pid, true_pid, false_pid, condition):
static func hit_br2(script_id: int, line_pid: int, true_pid: int, false_pid: int, value: Variant) -> Variant:
	if _enabled:
		_hits[script_id][line_pid] += 1
		if value:
			_hits[script_id][true_pid] += 1
		else:
			_hits[script_id][false_pid] += 1
	return value


## Record a hit and return the value unchanged. Used to wrap iterables:
##   for i in GUTCheckCollector.rng(sid, pid, range(10)):
static func rng(script_id: int, probe_id: int, value: Variant) -> Variant:
	if _enabled:
		_hits[script_id][probe_id] += 1
	return value


## Record a line hit AND a branch hit for a for-loop iterable.
## Fires line probe plus true_pid (non-empty) or false_pid (empty). When the
## iterable's emptiness cannot be classified, neither branch probe fires —
## see _iterable_emptiness.
##   for i in GUTCheckCollector.hit_br2rng(sid, pid, true_pid, false_pid, range(10)):
static func hit_br2rng(script_id: int, line_pid: int, true_pid: int, false_pid: int, value: Variant) -> Variant:
	if _enabled:
		_hits[script_id][line_pid] += 1
		match _iterable_emptiness(value):
			EMPTINESS_NON_EMPTY:
				_hits[script_id][true_pid] += 1
			EMPTINESS_EMPTY:
				_hits[script_id][false_pid] += 1
	return value


## Record a branch hit for a for-loop iterable. If the iterable has elements,
## records a hit on true_pid; if empty, records on false_pid; if its emptiness
## cannot be classified, records neither. Returns the value.
##   for i in GUTCheckCollector.br2rng(sid, true_pid, false_pid, range(10)):
static func br2rng(script_id: int, true_pid: int, false_pid: int, value: Variant) -> Variant:
	if _enabled:
		match _iterable_emptiness(value):
			EMPTINESS_NON_EMPTY:
				_hits[script_id][true_pid] += 1
			EMPTINESS_EMPTY:
				_hits[script_id][false_pid] += 1
	return value


const EMPTINESS_EMPTY := 0
const EMPTINESS_NON_EMPTY := 1
const EMPTINESS_UNKNOWN := -1


## Classify whether a for-loop iterable has elements. Returns
## EMPTINESS_UNKNOWN for iterables whose emptiness can't be checked without
## consuming them (custom _iter_init objects, generators): guessing recorded
## code that never ran as covered, so unknown iterables record no branch and
## the reporters exclude branch pairs that only ever saw unknown iterables
## (GUTCheckCoverageComputer.measurable_branches).
static func _iterable_emptiness(value: Variant) -> int:
	# Integer/float counts: `for i in 5` iterates range(5); `for i in 0` or any
	# non-positive count iterates nothing. Empty unless the count is > 0.
	if value is int or value is float:
		return EMPTINESS_NON_EMPTY if value > 0 else EMPTINESS_EMPTY
	if value is Array or value is PackedByteArray or value is PackedInt32Array \
			or value is PackedInt64Array or value is PackedFloat32Array \
			or value is PackedFloat64Array or value is PackedStringArray \
			or value is PackedVector2Array or value is PackedVector3Array \
			or value is PackedColorArray or value is PackedVector4Array:
		return EMPTINESS_NON_EMPTY if value.size() > 0 else EMPTINESS_EMPTY
	if value is Dictionary:
		return EMPTINESS_NON_EMPTY if value.size() > 0 else EMPTINESS_EMPTY
	if value is String:
		return EMPTINESS_NON_EMPTY if value.length() > 0 else EMPTINESS_EMPTY
	return EMPTINESS_UNKNOWN


static func enable() -> void:
	_enabled = true


static func disable() -> void:
	_enabled = false


static func clear() -> void:
	if _locked:
		# When locked, clear() is a no-op. This preserves real
		# instrumentation data for self-coverage while tests run.
		return
	_hits.clear()
	_script_paths.clear()
	_script_maps.clear()
	_skipped_paths.clear()
	_enabled = false


## Lock the collector so clear() only resets hit counters instead of
## removing registrations. Used for self-coverage.
static func lock() -> void:
	_locked = true


static func unlock() -> void:
	_locked = false


## Snapshot the full collector state. Returns an opaque dictionary that
## can be passed to restore_snapshot() to bring everything back.
static func snapshot() -> Dictionary:
	return {
		"hits": _hits.duplicate(true),
		"paths": _script_paths.duplicate(true),
		"maps": _script_maps.duplicate(true),
		"skipped": _skipped_paths.duplicate(),
		"enabled": _enabled,
		"locked": _locked,
	}


## Restore a previously taken snapshot.
static func restore_snapshot(snap: Dictionary) -> void:
	_hits = snap.hits.duplicate(true)
	_script_paths = snap.paths.duplicate(true)
	_script_maps = snap.maps.duplicate(true)
	_skipped_paths.assign(snap.get("skipped", []))
	_enabled = snap.enabled
	_locked = snap.locked


static func get_hits() -> Dictionary:
	return _hits


static func get_script_paths() -> Dictionary:
	return _script_paths


static func get_script_maps() -> Dictionary:
	return _script_maps
