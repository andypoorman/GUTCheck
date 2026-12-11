# GUTCheck

Code coverage for [GUT](https://github.com/bitwes/Gut) (Godot Unit Test).

GUTCheck instruments your GDScript source files in memory at test time, tracks
line, branch, and function coverage, and exports standard LCOV or Cobertura
XML reports compatible with Codecov, Coveralls, and other CI tools. After each
run it prints a per-file console summary with deltas against the previous run.
Source files on disk are never modified.

## Quick start

1. Enable **GUTCheck** in Project > Project Settings > Plugins.
2. Point your `.gutconfig.json` at the bundled hooks:

   ```json
   {
     "pre_run_script": "res://addons/gut_check/hooks/pre_run_hook.gd",
     "post_run_script": "res://addons/gut_check/hooks/post_run_hook.gd"
   }
   ```

3. Optionally create a `.gutcheck.json` in your project root to configure
   source directories, exclude patterns, output paths, and a coverage target.
4. Run your GUT tests as usual; coverage is written to `coverage.lcov`.

Full documentation, the configuration reference, CI recipes, and known
limitations: https://github.com/andypoorman/GUTCheck

## Requirements

- Godot 4.6+ (tested on 4.6.2 and 4.7.2)
- GUT 9.x+ (GUT 9.7 requires Godot 4.7)

## License

MIT — see [LICENSE](LICENSE).
