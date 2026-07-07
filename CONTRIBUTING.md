# Contributing to GUTCheck

Thanks for your interest in improving GUTCheck. The addon and its test suite
are pure GDScript, so the only tool you need is Godot itself.

## Prerequisites

- Godot 4.6+ (CI tests against 4.6.2 and 4.7.0)

## Dev setup

GUT is a test dependency and is gitignored. Install it into your checkout:

```bash
curl -sL https://github.com/bitwes/Gut/archive/refs/tags/v9.6.0.tar.gz | tar xz
cp -r Gut-9.6.0/addons/gut addons/gut
rm -rf Gut-9.6.0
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

## Gotchas for addon code

- **Self-instrumentation**: because the test suite instruments GUTCheck
  itself, addon code must survive its own source transformations. In
  particular, do not use `:=` inference from a `for` loop variable inside
  addon code — instrumenting a `for` header widens the loop variable to
  `Variant`, and an inferred declaration in the body then fails to compile.
  Declare explicit types in `for` bodies.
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
