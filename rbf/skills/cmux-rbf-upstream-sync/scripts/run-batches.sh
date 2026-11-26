#!/bin/bash
# run-batches.sh <tree> <checkout> [BUILD_ID] [batch-id …] — run $T/tests/batches.txt's batches on one tree, in
# order, each through run-tests.sh (Aqua tab, host check, scrubbed env, 20-minute bound), saving each batch's
# results at once to $T/tests/<tree>/<batch>.json. Prints one line per batch: id, exit code, tests passed/failed.
# With batch ids given, runs only those. A batch whose exit is 124 (timed out) or which saved no results is
# listed at the end as "split needed"; the split is made by hand in batches.txt, for every tree alike.
set -u
T="${SYNC_T:?set SYNC_T, see the skill Set up}"
HERE="$(cd "$(dirname "$0")" && pwd)"
tree=$1; checkout=$2; build_id=${3:-}; shift 3 2>/dev/null || shift $#
only=" $* "
: "${CMUX_ZIG:?set CMUX_ZIG to the pinned zig}"
mkdir -p "$T/tests/$tree"
split=()
while IFS=$'\t' read -r id target classes; do
  case "$id" in ''|'#'*) continue;; esac
  [ "$only" = "  " ] || [[ "$only" == *" $id "* ]] || continue
  args=""
  for c in $classes; do args="$args -only-testing:$target/$c"; done
  out=$T/tests/$tree/$id.json
  command rm -f "$out"
  ( cd "$checkout" && RUN_NAME="$tree-$id" RUN_RESULTS_JSON="$out" bash "$HERE/run-tests.sh" \
      make test ${build_id:+BUILD_ID=$build_id} "ARGS=${args# }" ) < /dev/null > "$T/tests/$tree/$id.wrapper.out" 2>&1
  code=$?
  counts="no results"
  [ -s "$out" ] && counts=$(python3 -I -c '
import json,sys
d=json.load(open(sys.argv[1])); c={"Passed":0,"Failed":0,"Skipped":0,"Expected Failure":0}
def walk(n):
    if n.get("nodeType")=="Test Case": c[n.get("result","?")]=c.get(n.get("result","?"),0)+1
    for k in n.get("children",[]): walk(k)
for n in d.get("testNodes",[]): walk(n)
print("passed %d failed %d skipped %d" % (c["Passed"],c["Failed"],c["Skipped"]))' "$out" 2>/dev/null || echo "unreadable results")
  echo "$tree $id exit=$code $counts"
  if [ "$code" = 124 ] || [ ! -s "$out" ]; then split+=("$id"); fi
done < "$T/tests/batches.txt"
[ ${#split[@]} -eq 0 ] || echo "split needed: ${split[*]}"
