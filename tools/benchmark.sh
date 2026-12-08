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
  local start end out
  start=$(date +%s.%N)
  out=$("$godot" --headless --path "$project" -s addons/gut/gut_cmdln.gd "-gconfig=$1" 2>&1) || true
  end=$(date +%s.%N)
  local passing
  passing=$(printf '%s\n' "$out" | sed 's/\x1b\[[0-9;]*m//g' | grep -Eo 'Passing Tests[[:space:]]+[0-9]+' | grep -Eo '[0-9]+$' | tail -1 || true)
  echo "$(echo "$end - $start" | bc) ${passing:-0}"
}

median() { sort -n | awk '{a[NR]=$1} END {print a[int((NR+1)/2)]}'; }

declare -a with=() without=()
for ((i = 1; i <= runs; i++)); do
  read -r t p < <(time_run "$plain_cfg"); without+=("$t"); np=$p
  read -r t p < <(time_run "$cfg"); with+=("$t"); wp=$p
  echo "run $i: no coverage ${without[-1]}s ($np passing) | GUTCheck ${with[-1]}s ($wp passing)"
done
m0=$(printf '%s\n' "${without[@]}" | median)
m1=$(printf '%s\n' "${with[@]}" | median)
echo "median: no coverage ${m0}s, GUTCheck ${m1}s, overhead $(echo "scale=1; ($m1 - $m0) * 100 / $m0" | bc)%"
