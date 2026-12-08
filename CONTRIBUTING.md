# Contributing to GUTCheck

Thanks for your interest in improving GUTCheck. The addon and its test suite
are pure GDScript, so the only tool you need is Godot itself.

## Prerequisites

- Godot 4.6+ (CI tests Godot 4.6.2 with GUT 9.6.1, and Godot 4.7.2 with GUT 9.7.1)

## Dev setup

GUT is a test dependency and is gitignored. Install it into your checkout:

```bash
# GUT 9.7.x needs Godot 4.7; on Godot 4.6 use 9.6.1 instead.
curl -sL https://github.com/bitwes/Gut/archive/refs/tags/v9.7.1.tar.gz | tar xz
cp -r Gut-9.7.1/addons/gut addons/gut
rm -rf Gut-9.7.1
```

Then import the project once so Godot registers the plugins and resources:

```bash
godot --headless --path . --editor --quit
```

If `godot` is not on your PATH, use the full path to your Godot binary in the
commands below.

## Running the tests

```bash
godot --headless --path . -s addons/gut/gut_cmdln.gd -gconfig=.gutconfig.ci.json
```

`.gutconfig.ci.json` enables GUTCheck's own pre-run/post-run hooks, so the
suite self-instruments and writes `coverage.lcov` for the addon itself (what
gets covered is configured in `.gutcheck.json`). This is exactly what CI runs.
To run the tests without coverage, use `-gconfig=.gutconfig.json` instead.
Run CI's other leg too when you can: Godot 4.6.2 with GUT 9.6.1.

### Ground-truth suites

Three suites check correctness without hand-written expected numbers; see
"How we know it's correct" in the README. Useful knobs:

```bash
# Hunt for new bugs with 500 random fuzz seeds (failures print the seed).
GUTCHECK_FUZZ_SEEDS=500 godot --headless --path . -s addons/gut/gut_cmdln.gd \
  -gconfig=.gutconfig.json -gselect=test_fuzz_differential
# Replay one seed.
GUTCHECK_FUZZ_SEED=1234 godot --headless --path . -s addons/gut/gut_cmdln.gd \
  -gconfig=.gutconfig.json -gselect=test_fuzz_differential
# Run the corpus invariants over another project's scripts too.
GUTCHECK_CORPUS_DIR=/abs/path/to/project/scripts godot --headless --path . \
  -s addons/gut/gut_cmdln.gd -gconfig=.gutconfig.json -gselect=test_corpus_invariants
```

When you fix a coverage bug, add an annotated line to a fixture under
`test/resources/oracle/` (`# cov:N`, `# cov:-`, `br:a/b`, `fn:N`) rather than
pasting GUTCheck's current output into an assertion.

Fixtures that a test instruments through the facade and must not be touched
by other tests go under `test/isolated/`: the facade tests instrument all of
`test/resources/` wholesale and leave it instrumented.

### Overhead

`tools/benchmark.sh <project_dir> [runs]` times a project's GUT suite with
and without GUTCheck's hooks and prints the median overhead.

## Gotchas for addon code

- **Self-instrumentation**: because the test suite instruments GUTCheck
  itself, addon code must survive its own source transformations. In
  particular, do not use `:=` inference from a `for` loop variable inside
  addon code — instrumenting a `for` header widens the loop variable to
  `Variant`, and an inferred declaration in the body then fails to compile.
  Declare explicit types in `for` bodies.
- **Snapshot/restore hides self-coverage**: suites that call
  `GUTCheckCollector.snapshot()`/`restore_snapshot()` around each test throw
  away the hits their tests generate on GUTCheck's own code. Give any new
  addon function at least one direct unit test in a suite that does not
  snapshot (e.g. `test_integration.gd`), or self-coverage will show it as
  uncalled.
- **Line numbers are an invariant**: instrumentation must never add or remove
  lines. Any new probe strategy has to keep the transformed source
  line-for-line identical in length to the original.

## Project layout

See the Architecture section of [README.md](README.md) for a directory-level
map of the tokenizer, parser, instrumenter, collector, and exporters.

## Pull requests

- Add or update tests under `test/` for any behavior change.
- Keep the README's configuration table and Known Limitations section in sync
  with the code.
- CI (`.github/workflows/ci.yml`) runs the suite on a Godot version matrix
  and uploads coverage to Codecov; both matrix legs must pass.
