# GUTCheck: Code coverage for Godot Unit Test

[![CI](https://github.com/andypoorman/GUTCheck/actions/workflows/ci.yml/badge.svg)](https://github.com/andypoorman/GUTCheck/actions/workflows/ci.yml)
[![codecov](https://codecov.io/gh/andypoorman/GUTCheck/graph/badge.svg)](https://codecov.io/gh/andypoorman/GUTCheck)

Code coverage for [GUT](https://github.com/bitwes/Gut) (Godot Unit Test).

GUTCheck instruments your GDScript source files at runtime, tracks which lines and branches execute during your test run, and outputs LCOV or Cobertura XML coverage reports compatible with GitHub Actions, Codecov, Coveralls, and other standard CI tools.

## How It Works

GUTCheck includes a GDScript tokenizer and statement-level parser written entirely in GDScript. The pipeline:

1. **Tokenize** - Lexes GDScript source into tokens, handling strings (single, double, triple-quoted, raw, StringName, NodePath), comments, annotations, operators, keywords, number literals (hex, binary, octal, scientific, underscores), indentation tracking, line continuations, and multiline expressions.
2. **Classify** - Each source line is classified as executable, branch (`if`/`elif`/`else`), loop (`for`/`while`), match pattern, function def, class def, property accessor, or non-executable (comments, blanks, `class_name`, `extends`, `signal`, `enum`, `const` declarations, annotations).
3. **Instrument** - Source-to-source transformation injects coverage probes while preserving line numbers exactly. Simple statements get a semicolon-prepended `hit()` call. Compound statements (`if`, `while`, `for`, `match`) get their condition/iterable wrapped so the probe doesn't break syntax.
4. **Collect** - As tests run, probes call static methods on `GUTCheckCollector` which records hits in `PackedInt32Array` for fast indexed access.
5. **Export** - Generates standard LCOV tracefiles with function records (`FN`/`FNDA`), branch records (`BRDA`/`BRF`/`BRH`), and line records (`DA`). Optionally exports Cobertura XML.

All instrumentation happens in memory via Godot's dynamic `GDScript` API. Your source files are never modified on disk.

## Why a GDScript parser in GDScript?

Godot has a full GDScript parser internally (`GDScriptParser` in `modules/gdscript/`), but it's a plain C++ class that isn't registered with ClassDB. That means it's not accessible from GDExtension or from GDScript at runtime. There's an [open proposal](https://github.com/godotengine/godot-proposals/issues/4958) to expose AST access and an [unmerged PR](https://github.com/godotengine/godot/pull/104417) for a `--script-dump-ast` CLI flag, but neither provides a runtime API usable by addons. As of Godot 4.7.2 (and the 4.8 betas) both are still open, and no release exposes a parser API, a line-execution hook, or built-in coverage.

Building a custom engine module would give full parser access, but that requires every user to compile a custom Godot build, which isn't viable for a distributed addon.

So GUTCheck implements its own tokenizer and statement-level parser in pure GDScript. It doesn't need a full expression parser or type resolution. It just needs to know which lines are executable, where branches and loops are, and where it's safe to inject probes. The GDScript grammar is simple enough (Python-like, roughly LL(1)) that a hand-written tokenizer and line classifier can handle it reliably.

The tokenizer was cross-referenced against Godot's `gdscript_tokenizer.h` token enum and `gdscript_parser.h` node types to make sure we're not missing syntax that would cause misparsing.

## Requirements

- Godot 4.6+ (tested on 4.6.2 and 4.7.2)
- GUT 9.x+ (tested on 9.6.1 with Godot 4.6 and 9.7.1 with Godot 4.7; GUT 9.7 requires Godot 4.7)

## Installation

1. Copy the `addons/gut_check/` directory into your project's `addons/` folder
2. Enable the plugin in **Project > Project Settings > Plugins**

## Configuration

Create a `.gutcheck.json` file in your project root:

```json
{
  "source_dirs": ["res://src/", "res://scripts/"],
  "exclude_patterns": ["**/test_*.gd", "**/addons/**"],
  "lcov_output": "res://coverage.lcov",
  "coverage_target": 0
}
```

### Config Options

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| `source_dirs` | `Array[String]` | `["res://"]` | Directories to scan for source scripts to instrument |
| `exclude_patterns` | `Array[String]` | `["**/test_*.gd", "**/addons/**", "**/autoload/**"]` | Glob patterns for files to exclude from coverage |
| `lcov_output` | `String` | `"res://coverage.lcov"` | Path to write the LCOV tracefile |
| `coverage_target` | `float` | `0` | Minimum line-coverage percentage (0-100; out-of-range values are clamped). Post-run hook sets exit code 1 if not met. With `merge_inputs`, the gate evaluates the merged totals |
| `fail_on_skipped` | `bool` | `false` | Post-run hook sets exit code 1 if any script could not be instrumented (e.g. a script that fails to compile when instrumented, or a hook script that is executing during instrumentation) |
| `cobertura_output` | `String` | `""` | Path to write Cobertura XML. Empty string disables Cobertura export |
| `merge_inputs` | `Array[String]` | `[]` | Additional LCOV tracefiles to merge with this run's coverage into `lcov_output` (e.g. parallel/sharded test runs). Empty disables merging |
| `instrument_tool_scripts` | `bool` | `false` | Instrument `@tool` scripts too. By default they are left out of coverage (they also run in the editor); left-out tool scripts are not counted as skipped |

## GUT Integration

GUTCheck integrates with GUT through pre-run and post-run hook scripts. Add these to your `.gutconfig.json`:

```json
{
  "pre_run_script": "res://addons/gut_check/hooks/pre_run_hook.gd",
  "post_run_script": "res://addons/gut_check/hooks/post_run_hook.gd"
}
```

GUTCheck will instrument your source scripts before tests run and export coverage after they finish.

If you already have custom hook scripts, call GUTCheck from within them:

```gdscript
# your_pre_run_hook.gd
extends GutHookScript

func run():
    var gut_check = GUTCheck.new()
    gut_check.load_config()
    gut_check.instrument_scripts()
    # ... your other pre-run logic
```

```gdscript
# your_post_run_hook.gd
extends GutHookScript

func run():
    var gut_check = GUTCheck.new()
    gut_check.load_config()
    # Print before exporting: the summary's delta compares against the
    # previous run's file, which export_coverage() overwrites.
    gut_check.print_summary(gut.logger)
    gut_check.export_coverage()
    gut_check.export_cobertura()
    for reason in gut_check.gate_failures():
        gut.logger.warn("GUTCheck: " + reason)
    if not gut_check.is_coverage_passing():
        set_exit_code(1)
    # ... your other post-run logic
```

## Viewing Coverage

After running tests, you'll have a `coverage.lcov` file. Use `genhtml` (from the `lcov` package) to generate an HTML report:

```bash
genhtml coverage.lcov -o coverage_html --ignore-errors category
open coverage_html/index.html
```

Install `lcov` with `brew install lcov` (macOS) or `apt install lcov` (Linux).

## Instrumentation Details

GUTCheck preserves source line numbers exactly. No lines are added or removed. The instrumentation strategy varies by statement type:

**Simple executable lines** (assignments, calls, return, etc.) get a semicolon-prepended probe:
```gdscript
# Original                    # Instrumented
var x = 10                    GUTCheckCollector.hit(0,1);var x = 10
print("hello")                GUTCheckCollector.hit(0,2);print("hello")
```

**Compound statements** get their condition/iterable wrapped so the probe doesn't break GDScript's block syntax:
```gdscript
# Original                    # Instrumented
if x > 5:                     if GUTCheckCollector.hit_br2(0,3,4,5,x > 5):
for i in range(10):           for i in GUTCheckCollector.hit_br2rng(0,6,7,8,range(10)):
while running:                while GUTCheckCollector.hit_br2(0,9,10,11,running):
match state:                  match GUTCheckCollector.br(0,12,state):
```

`hit_br2()` records the line probe plus the true- or false-branch probe depending on the condition's truthiness; `hit_br2rng()` does the same keyed on whether the iterable is empty — for an iterable whose emptiness can't be checked without consuming it (a custom `_iter_init` object), it records the line and no branch, and a loop that only ever saw such iterables has its branch pair excluded from branch coverage rather than reported as permanently uncovered. `br()` records a single hit for a `match` subject. (When a branch pair can't be wrapped — no block colon, or only one side present — the simpler `br()` / `rng()` forms record just the line hit, and that branch pair is excluded from branch coverage.) All return the value unchanged, so there's no semantic change to your code.

**`else:` and match patterns** can't have their header wrapped (they're not expressions). When the body is a block, coverage is inferred from the block's first line; when the body is inline (`else: x()` or `"up": return v`), a probe is injected after the colon so the branch only counts when the body actually runs:
```gdscript
# Original                    # Instrumented
else: x()                     else: GUTCheckCollector.hit(0,7);x()
"up": return v                "up": GUTCheckCollector.hit(0,8);return v
```

**Multiline statements** (conditions split across lines with parentheses or `\`) are instrumented as a whole logical statement — the wrapped condition keeps its original line breaks, so line numbers still match your source.

**Property accessors** with block bodies (`get:` / `set(value):`) are tracked as functions and their bodies are instrumented. Inline accessors (`get: return _x`) are excluded from coverage.

**Member variable declarations** (`var health := 100` at class level) are declarations, not statements — a probe there would be a syntax error. They're excluded from line coverage entirely rather than reported as permanently uncovered.

**Semicolon-separated statements** (`var a = 1; var b = 2; var c = 3`) get one probe per statement. Trailing semicolons don't create phantom statements.

## CI Usage

### PR Coverage Comment (no external services)

Post a coverage summary as a PR comment using just `gh` and `GITHUB_TOKEN`:

```yaml
- name: Run tests
  run: godot --headless --path . -s addons/gut/gut_cmdln.gd -gexit

- name: Post coverage comment
  if: always() && github.event_name == 'pull_request'
  run: |
    lcov="coverage.lcov"
    if [ ! -f "$lcov" ]; then exit 0; fi
    total=$(grep -c '^DA:' "$lcov")
    hit=$(grep '^DA:' "$lcov" | grep -cv ',0$')
    scripts=$(grep -c '^SF:' "$lcov")
    pct=$((hit * 100 / total))
    gh pr comment ${{ github.event.pull_request.number }} \
      --body "**Coverage:** ${hit}/${total} lines (${pct}%) across ${scripts} scripts"
  env:
    GH_TOKEN: ${{ secrets.GITHUB_TOKEN }}
```

Requires `pull-requests: write` permission on the job.

### GitHub Actions with Codecov

```yaml
- name: Run tests with coverage
  run: godot --headless --path . -s addons/gut/gut_cmdln.gd -gexit

- name: Upload coverage
  uses: codecov/codecov-action@v5
  with:
    files: coverage.lcov
    disable_search: true
    token: ${{ secrets.CODECOV_TOKEN }}
```

### GitHub Actions with Coveralls

```yaml
- name: Upload coverage
  uses: coverallsapp/github-action@v2
  with:
    file: coverage.lcov
```

### Merging additional tracefiles

Set `merge_inputs` to a list of existing LCOV files to combine with the current run's coverage. Useful when coverage is collected across multiple runs (e.g. split test suites) and you want a single combined `lcov_output`:

```json
{
  "merge_inputs": ["res://coverage_unit.lcov", "res://coverage_integration.lcov"]
}
```

Hit counts for matching file/line/branch records are summed, and the `LF`/`LH`/`FNF`/`FNH`/`BRF`/`BRH` summary records are recomputed.

## Output Format

GUTCheck generates standard LCOV tracefiles with line, function, and branch coverage. Real output for a `player.gd` whose `move()` ran three times (twice with a positive delta, once with zero) while `take_damage()` never ran:

```gdscript
extends RefCounted            # 1

var health := 100             # 3

func move(delta: float) -> float:      # 5
	if delta > 0.0:           # 6
		health += 1           # 7
	return delta              # 8

func take_damage(amount: int) -> void: # 12
	health -= amount          # 13
	print(health)             # 14
```

```
TN:
SF:/absolute/path/to/player.gd
FN:5,move
FNDA:3,move
FN:12,take_damage
FNDA:0,take_damage
FNF:2
FNH:1
BRDA:6,0,0,2
BRDA:6,0,1,1
BRF:2
BRH:2
DA:6,3
DA:7,2
DA:8,3
DA:13,0
DA:14,0
LF:5
LH:3
end_of_record
```

### Cobertura XML

Set `cobertura_output` in `.gutcheck.json` to also generate Cobertura XML:

```json
{
  "cobertura_output": "res://coverage.xml"
}
```

The XML follows the [Cobertura DTD](http://cobertura.sourceforge.net/xml/coverage-04.dtd) and includes line and branch coverage with `condition-coverage` attributes.

### Console Summary

After each test run, GUTCheck prints an npm/jest-style coverage table:

```
GUTCheck: 1069/7562 lines covered (14.1%)
GUTCheck: 1077/2897 branches covered (37.2%)
GUTCheck: 239/700 functions covered (34.1%)

File                                     | % Lines | % Branch | % Funcs | Uncovered Lines
-----------------------------------------|---------|----------|---------|---------------------
scripts/ui/hud.gd                        |    0.0% |     0.0% |    0.0% | 17-22,65-70,75-80...
scripts/systems/npc_system.gd            |    7.9% |    50.8% |   29.0% | 84,87,96-98,103...
scripts/systems/game_manager.gd          |   26.1% |    51.0% |   52.3% | 20-34,40,43,48...
-----------------------------------------|---------|----------|---------|---------------------
All files                                |   14.1% |    37.2% |   34.1% |
```

If a previous LCOV file exists, the summary shows coverage delta (e.g., `+2.5%`).

## Architecture

```
addons/gut_check/
  tokenizer/
    token.gd            # Token class, TokenType enum, keyword/annotation tables
    tokenizer.gd        # Line-oriented GDScript lexer
  parser/
    line_classifier.gd  # Consumes token stream, classifies lines, tracks scopes
    script_map.gd       # ScriptMap container + branch-structure derivation
    line_info.gd        # Per-line classification record
    function_info.gd    # Function / lambda / accessor record
    class_info.gd       # Inner-class record
    branch_info.gd      # Branch (BRDA) record
  instrumenter/
    instrumenter.gd      # Source-to-source transformation orchestration
    probe_injector.gd    # Static string wrappers that inject collector calls
    probe_allocator.gd   # Single authority for probe-ID allocation (inject-time)
    instrument_result.gd # Result struct: source, probe_count, script_map
    script_registry.gd   # Maps script IDs to file paths
  collector/
    coverage_collector.gd  # Static hit counter (PackedInt32Array)
  report/
    coverage_computer.gd   # Coverage math, LCOV parsing, line-range formatting
  util/
    path_util.gd           # Path normalization and file-write helpers
  export/
    lcov_exporter.gd       # Generates LCOV tracefiles with FN/FNDA/BRDA/DA records
    lcov_merger.gd         # Merges multiple LCOV tracefiles (e.g., parallel test runs)
    cobertura_exporter.gd  # Generates Cobertura XML with line and branch coverage
  hooks/
    pre_run_hook.gd     # GUT pre-run hook (instruments scripts)
    post_run_hook.gd    # GUT post-run hook (exports + summary)
  gut_check.gd          # Facade: config, file discovery, orchestration
  gut_check_plugin.gd   # EditorPlugin registration
```

## How we know it's correct

The test suite doesn't just compare GUTCheck's output against values someone
wrote down. The main checks don't depend on hand-written expected numbers:

- **Differential fuzzing** (`test/test_fuzz_differential.gd`). A seeded
  generator writes random valid GDScript (nested if/elif/else, for, while,
  match, ternaries, multiline headers, semicolons, lambdas, typed loops) in
  which every statement appends its own line number to a trace. Running the
  *uninstrumented* program measures how many times each line really ran. The
  instrumented program must then compile, produce the identical trace, and
  report exactly those counts: per line, per `if`/`for`/`while`/`match`
  header, and per `if` branch. CI replays 60 fixed seeds (untyped and typed
  loops); a nightly job tries 400 fresh random seeds, and any failure prints
  the seed and the program (`GUTCHECK_FUZZ_SEED=<n>` replays it).
- **Corpus invariants** (`test/test_corpus_invariants.gd`). Every script in
  GUTCheck and GUT is instrumented and checked: line count unchanged;
  stripping the probes gives back the original code; probe ids exactly
  `0..n-1`, each emitted once; and if the original compiles, the instrumented
  version does too. Point `GUTCHECK_CORPUS_DIR` at your own project to run the
  text checks on your code.
- **Annotated oracle fixtures** (`test/test_oracle_fixtures.gd`). Fixture
  scripts where every code line states what coverage must report
  (`# cov:3 br:2/1`, `# cov:-` for non-executable, `# fn:1`). An unannotated
  code line is itself a failure, so each fixture is a complete specification.
- **Self-coverage**. CI runs the suite with GUTCheck instrumenting its own
  addon, so its own code has to survive its own transformations.

Planting a bug (swapping the true/false branch counters) is caught by the
fuzzer (280 mismatches) and the oracle; the fuzzer also found a real bug on its
first run (see the CHANGELOG).

## Status

Early release

### Known Limitations

- **Inner classes** - Scripts with inner classes (`class Foo` inside another script) are instrumented like any other. The reload keeps state, so the inner class keeps its type identity: instances created before instrumentation still pass `is` checks and run the instrumented code, and typed references in other scripts (`func f(x: Outer.Foo)`) keep working (verified on Godot 4.6.2 and 4.7.2, `test/test_inner_classes.gd`). If an instrumented script still fails to compile, it is rolled back and reported as skipped.
- **`@tool` scripts** - `@tool` scripts also run inside the editor, so they are left out of coverage by default (detected from their leading annotations; one summary line says how many). Set `instrument_tool_scripts` to `true` to include them, accepting that the instrumented code then also runs during editor operations while tests run.
- **Autoloads** - Autoload singletons are instantiated before the pre-run hook fires, so their scripts have live instances at hook time. GUTCheck instruments them anyway by reloading with `keep_state`: the singleton keeps its member values, `_ready()` does not re-run, signal connections survive, and from then on the live instance executes the instrumented code, so its coverage is recorded (verified on Godot 4.6.2 and 4.7). Note the default `exclude_patterns` still exclude `**/autoload/**` — remove that pattern to measure scripts living in an `autoload/` directory. Two caveats. Code that ran before the hook (an autoload's `_init()` and `_ready()` at startup) is not counted; those lines only show as covered if tests execute them again. And if an instance is suspended on an `await` when the hook runs, Godot cancels the suspended call during the reload (it warns "Canceling suspended execution") — an autoload sitting in an `await` loop will not resume it, so exclude such scripts if your tests depend on that loop running.
- **Currently executing scripts** - A script with a function on the call stack while instrumentation runs cannot be hot-reloaded safely, so it is skipped and counts as 0% covered. The guard sees only the main thread's call stack (Godot has no API to inspect other threads), so in a single-threaded GUT run the only script this can affect is a user-written hook script placed inside `source_dirs`; exclude your hook scripts from coverage or accept the skip. Set `fail_on_skipped` to make the coverage gate fail when anything is skipped.
- **Threads** - Two separate hazards. Collection: the collector's probes are not thread-safe — instrumented code running on a `Thread` or `WorkerThreadPool` during tests can lose or corrupt hit counts. Instrumentation: a script executing on a background thread when the pre-run hook fires is invisible to the executing-scripts guard above, and reloading it mid-call can corrupt the VM (wrong return values, bytecode errors, crashes). Don't start threads that run `source_dirs` scripts before the pre-run hook, or exclude those scripts via `exclude_patterns`.
- **Custom iterators** - A `for` loop over an object implementing `_iter_init`/`_iter_next` can't have its emptiness checked without consuming it, so no empty/non-empty branch is recorded for such an execution. A loop that only ever iterates custom objects has its branch pair excluded from branch coverage (not reported as permanently uncovered); its line and body coverage are unaffected.
- **`preload()` references** - `const B = preload("res://b.gd")` resolved before instrumentation still runs the instrumented code: the reload updates the cached script object in place, and the constant names that same object. Pinned by `test/test_preload_references.gd` (a script outside `source_dirs` resolves its preload and calls through it before the hook; its later calls are counted exactly).
- **Static variables** - GDScript static variables persist across test runs. GUTCheck's own collector uses static state and clears it between runs, but if your instrumented scripts have static variables, their state carries over as it normally would.
- **Typed `for` loops** - Instrumenting a `for` loop normally wraps its iterable in a collector call, and GDScript can't preserve the element type through that call, so the loop variable becomes `Variant`. A body that infers a type from it, like `for node in get_children(): var pos := node.position`, then fails to compile. GUTCheck retries such a file conservatively: each `for` header gets a separate line probe in front of it (`GUTCheckCollector.hit(...);for node in get_children():`), which keeps the type, evaluates the iterable once, and still counts how often the loop was reached. Only the loop's empty/non-empty branch pair can't be measured that way; it is left out of branch coverage (not reported as 0).
- **Compilation failures** - If instrumentation produces source that won't compile even after the conservative retry, the script is rolled back and skipped: the original source is restored and a warning is logged. Skipped scripts still appear in the summary and exports as 0% covered, so a skip lowers the total instead of silently inflating it.
- **Performance** - Each instrumented line adds one static function call; each branch point adds one call that checks truthiness. On a real game project (79 source scripts including 9 autoloads, 2,199 GUT tests) GUTCheck added 14% to the test run's wall time (55.3s to 63.1s, median of 3, Godot 4.7.2). Measure your own project with `tools/benchmark.sh <project_dir>`.

## License

MIT
