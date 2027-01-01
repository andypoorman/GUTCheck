# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.1.0] - 2026-12-31

Initial release. Requires Godot 4.7 or later and GUT 9.7 or later.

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
- Optional Cobertura XML export with line and branch coverage, including
  `condition-coverage` attributes and per-method rates.
- LCOV merging via `merge_inputs` for combining tracefiles from parallel or
  sharded test runs; hit counts are summed and summary records recomputed.
- GUT integration through pre-run and post-run hook scripts, also callable
  from existing custom hooks.
- Console coverage summary after each run with per-file line/branch/function
  percentages, uncovered line ranges, and deltas against the previous LCOV
  file.
- `coverage_target` threshold: the post-run hook sets exit code 1 when line
  coverage falls below the configured percentage. With `merge_inputs`, the
  gate evaluates the merged totals.
- Configuration via `.gutcheck.json`. Malformed or out-of-range values are
  reported with a warning naming the key instead of failing the run.
- Scripts with live instances, such as autoload singletons or anything
  instantiated before the pre-run hook, are instrumented in place. Members
  keep their values, `_ready()` does not re-run, signal connections survive,
  and calls on the existing instances record coverage.
- `@tool` scripts are detected from their leading annotations and left out of
  coverage by default, with one summary line saying how many. Set
  `instrument_tool_scripts` to include them.
- Scripts that cannot be instrumented are rolled back to their original source
  with a warning and counted as 0% covered, so they lower the total instead of
  vanishing from it. Set `fail_on_skipped` to fail the run when that happens.
- `for` loops whose body infers a type with `:=` are measured with a line probe
  in front of the header, which keeps the loop variable's type. Only that
  loop's empty/non-empty branch pair is left out.
- Lines and branches GUTCheck cannot measure are excluded from coverage rather
  than reported as 0 hits.
- `tools/benchmark.sh <project_dir> [runs]` (in the repository, not the addon
  zip) measures GUTCheck's wall-time overhead on a project's GUT suite.

See [Known Limitations](https://github.com/andypoorman/GUTCheck#known-limitations)
for what is not measured or needs care, including threads, custom iterators,
and instances suspended on `await`.

[Unreleased]: https://github.com/andypoorman/GUTCheck/compare/v0.1.0...HEAD
[0.1.0]: https://github.com/andypoorman/GUTCheck/releases/tag/v0.1.0
