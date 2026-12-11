#!/usr/bin/env bash
# Measure GUTCheck's overhead on a real project's GUT suite.
#
#   tools/benchmark.sh <project_dir> [runs]
#
# Runs the project's tests [runs] times (default 3) with its .gutconfig.json
# as-is (GUTCheck hooks on) and [runs] times with the pre/post-run hooks
# stripped (no instrumentation), and prints the median wall time of each.
# Needs `godot` on PATH (or GODOT=/path/to/godot) and python3. The project's
# .godot import cache must already exist (run `godot --headless --path <dir>
# --import` once). The project is not modified: the no-hooks config is
# written to a temp file and passed with -gconfig.
set -euo pipefail

project=$(cd "${1:?usage: tools/benchmark.sh <project_dir> [runs]}" && pwd)
runs=${2:-3}
godot=${GODOT:-godot}
cfg="$project/.gutconfig.json"
[ -f "$cfg" ] || { echo "no .gutconfig.json in $project" >&2; exit 2; }

plain_cfg=$(mktemp --suffix=.json)
trap 'rm -f "$plain_cfg"' EXIT
python3 -I - "$cfg" "$plain_cfg" <<'PY'
import json, sys
c = json.load(open(sys.argv[1]))
c.pop("pre_run_script", None)
c.pop("post_run_script", None)
json.dump(c, open(sys.argv[2], "w"))
PY

time_run() {  # $1 = -gconfig path; prints seconds and the passing count
  local start end out status=0
  start=$(date +%s.%N)
  out=$("$godot" --headless --path "$project" -s addons/gut/gut_cmdln.gd "-gconfig=$1" 2>&1) || status=$?
  end=$(date +%s.%N)
  local passing
  passing=$(printf '%s\n' "$out" | sed 's/\x1b\[[0-9;]*m//g' | grep -Eo 'Passing Tests[[:space:]]+[0-9]+' | grep -Eo '[0-9]+$' | tail -1 || true)
  # A failed or empty run is not a timing sample: stop and show why.
  if [ "$status" -ne 0 ] || [ -z "$passing" ] || [ "$passing" -eq 0 ]; then
    echo "benchmark: run with $1 failed (exit $status, ${passing:-0} passing); last output:" >&2
    printf '%s\n' "$out" | tail -40 >&2
    return 1
  fi
  echo "$(echo "$end - $start" | bc) $passing"
}

median() { sort -n | awk '{a[NR]=$1} END {print a[int((NR+1)/2)]}'; }

declare -a with=() without=()
for ((i = 1; i <= runs; i++)); do
  # Plain assignments so `set -e` aborts on a failed run (a process
  # substitution would swallow time_run's exit status).
  res=$(time_run "$plain_cfg"); read -r t np <<<"$res"; without+=("$t")
  res=$(time_run "$cfg"); read -r t wp <<<"$res"; with+=("$t")
  echo "run $i: no coverage ${without[-1]}s ($np passing) | GUTCheck ${with[-1]}s ($wp passing)"
done
m0=$(printf '%s\n' "${without[@]}" | median)
m1=$(printf '%s\n' "${with[@]}" | median)
echo "median: no coverage ${m0}s, GUTCheck ${m1}s, overhead $(echo "scale=1; ($m1 - $m0) * 100 / $m0" | bc)%"
