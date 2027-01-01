# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- `@tool` scripts are detected from their leading annotations and left out of
  coverage by default, with one summary line saying how many. New config key
  `instrument_tool_scripts` (default `false`) includes them. Left-out tool
  scripts are not counted as skipped.
- `tools/benchmark.sh <project_dir> [runs]` measures GUTCheck's wall-time
  overhead on a project's GUT suite (with vs. without the hooks).
- Test suites that check correctness against independent ground truth rather
  than hand-written expected values: a differential fuzzer (random programs
  whose uninstrumented run measures true line counts), corpus invariants over
  every GUTCheck and GUT script (line count, probe-strip round trip, dense
  probe ids, compiles-if-original-compiles), and annotated oracle fixtures.
  A nightly workflow fuzzes 400 fresh random seeds.
- Regression tests pinning that `preload()` references resolved before
  instrumentation, and inner classes referenced by type from other scripts,
  keep working and are measured.
- Regression test pinning that a script's static variables keep their values
  through instrumentation.
- Scripts with live instances — autoload singletons, or anything instantiated
  before the pre-run hook — are now instrumented instead of being skipped at
  0% covered. The reload keeps instance state: members keep their values,
  `_ready()` does not re-run, signal connections survive, and calls on the
  pre-existing instances record coverage.

### Changed

- Godot 4.7 and GUT 9.7 are now the minimum supported versions; Godot 4.6 is
  no longer tested. CI runs Godot 4.7.2 with GUT 9.7.1.
- The default `exclude_patterns` no longer contain `**/autoload/**`. Autoload
  scripts are instrumented like any other script now, so excluding them by
  default only hid their coverage. Add the pattern to your `.gutcheck.json`
  to keep the old behavior.
- Typed `for` loops are handled per loop: a loop whose body contains a `:=`
  gets the front line probe on the first pass, with no compile failure, retry
  or warning, and only that loop loses its empty/non-empty branch pair. Other
  loops in the same file keep theirs. The file-wide retry remains as a
  fallback for files that still fail to compile.
- Typed `for` loops: when the conservative retry is needed, `for` headers now
  get a separate line probe in front (`hit(...);for x in typed:`) instead of
  being left unmeasured, so the header reports how often the loop was reached
  and the loop variable keeps its element type. Only the loop's
  empty/non-empty branch pair is left out.
- A script with a function on the call stack during instrumentation (in
  practice: a user-written hook script inside `source_dirs`) is skipped with
  a dedicated warning — hot-reloading it would corrupt the running VM. An
  instance suspended on `await` at hook time has that suspended call canceled
  by the engine during the reload (Godot warns "Canceling suspended
  execution").

### Fixed

- Lines GUTCheck could not instrument are now excluded from coverage instead
  of being reported as 0 hits. Under the conservative retry every `for` header
  in the file kept a `DA:<line>,0` record, so loops in files with typed loops
  showed as permanently uncovered. Found by the differential fuzzer.

## [0.1.0] - 2026-07-06

Initial release.

### Added

- Line, branch, and function coverage for GDScript, collected by instrumenting
  scripts in memory at test time. Source files on disk are never modified, and
  line numbers are preserved exactly.
- Pure-GDScript tokenizer and statement-level line classifier that handle
  strings (single, double, triple-quoted, raw, StringName, NodePath), comments,
  annotations, all number literal forms, line continuations, multiline
  expressions, match patterns, lambdas, and property accessors.
- LCOV tracefile export with line (`DA`), function (`FN`/`FNDA`), and branch
  (`BRDA`) records, compatible with Codecov, Coveralls, `genhtml`, and other
  standard tooling.
- Optional Cobertura XML export with line and branch coverage
  (`condition-coverage` attributes included).
- LCOV merging via `merge_inputs` for combining tracefiles from parallel or
  sharded test runs; hit counts are summed and summary records recomputed.
- GUT integration through pre-run and post-run hook scripts, also callable
  from existing custom hooks.
- Console coverage summary after each run with per-file line/branch/function
  percentages, uncovered line ranges, and deltas against the previous LCOV
  file.
- `coverage_target` threshold: the post-run hook sets exit code 1 when
  coverage falls below the configured percentage.
- Configuration via `.gutcheck.json`: source directories, exclude glob
  patterns, output paths, coverage target, and merge inputs.
- Automatic conservative retry (un-instrumented `for` headers) and full
  rollback with a warning when instrumentation produces source that does not
  compile.

[Unreleased]: https://github.com/andypoorman/GUTCheck/compare/v0.1.0...HEAD
[0.1.0]: https://github.com/andypoorman/GUTCheck/releases/tag/v0.1.0
