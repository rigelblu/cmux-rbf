#!/bin/bash
# run-tests.sh <command …> — cm-142's one test wrapper (brief 16_verification, "Every test command runs
# through one wrapper"; 13_design-technical-system, "Test host protocol").
#
# Runs <command …> in the cmux tab "cm-142 tests" (surface in the workspace "cm-142 | sync with upstream",
# an Aqua session: Xcode's test launcher fails from a Background shell like this agent's), and waits:
#   1. for a command with a `test` word: the host check must print 0, else wait and check again; a dev app
#      counts, tagged or not. A command whose first word is make stops unless make would run in $SYNC_W or
#      $SYNC_T/control-ws, and on any make option but -C <dir>, -C<dir> and --directory[=]<dir>. Not read: make
#      under another name (gnumake), a make variable (DEV=) or a make inside a shell string
#   2. the command runs from the caller's cwd, with PATH and the three kept CMUX_* passed through, after
#      unsetting every other CMUX_*, cmux_*, HERDR_*, CLAUDE_* and CLAUDECODE (tools/scrub-env.zsh)
#   3. bounded: RUN_TIMEOUT_MIN minutes (default 20), then the process group is stopped, exit 124
#   4. if the log names a result bundle (dev.sh prints `dev.sh: result bundle -> <path>` and deletes it on its
#      next run) and RUN_RESULTS_JSON is set, the bundle's test results are saved there at once
# Env: RUN_NAME (log name), RUN_TIMEOUT_MIN, RUN_RESULTS_JSON, RUN_PASS_ENV (extra var names to pass through).
# Prints `run-tests: <name> exit=<code> log=<path>` and exits with the command's code.
set -u
T="${SYNC_T:?set SYNC_T, see the skill Set up}"
HERE="$(cd "$(dirname "$0")" && pwd)"
C="${SYNC_CMUX_CLI:-/Applications/cmux RBF (dogfood).app/Contents/Resources/bin/cmux}"   # the app the tab lives in
SOCK="${SYNC_CMUX_SOCK:-/tmp/cmux-debug-rbf-dogfood.sock}"
WS_TITLE="${SYNC_TEST_WS_TITLE:-${SYNC_ID:?set SYNC_ID} |}"   # the sync workspace title, or its start
# Workspace refs renumber across an app restart (2026-11-23: workspace:6 became workspace:4), so resolve by title.
WS=${RUN_WS:-$(CMUX_QUIET=1 CMUX_SOCKET_PATH=$SOCK "$C" workspace list 2>/dev/null | grep -F "$WS_TITLE" | grep -oE 'workspace:[0-9]+' | head -1)}
[ -n "$WS" ] || { echo "run-tests: no workspace titled \"$WS_TITLE\"" >&2; exit 2; }
TAB_TITLE="${SYNC_TEST_TAB:-${SYNC_ID:?set SYNC_ID} tests}"
[ $# -gt 0 ] || { echo "usage: run-tests.sh <command …>" >&2; exit 2; }

name=${RUN_NAME:-run-$(date +%Y%m%d-%H%M%S)-$$}
timeout_min=${RUN_TIMEOUT_MIN:-20}
dir=$T/runs; mkdir -p "$dir"
log=$dir/$name.log; ex=$dir/$name.exit; script=$dir/$name.zsh
command rm -f "$log" "$ex"

# Busy: a live `xcodebuild … test`, or any running dev app, the unit-test host `cmux DEV.app` or a tagged
# `cmux DEV <id>.app` (rbf/AGENTS.md: a running tagged app makes `make test` die with "Test runner never began
# executing tests", exit 65). Counting tagged apps means a batch waits on one Tom keeps open, up to the 2 h bound
# below; the wait message names each app, so the runner can ask him to quit it (cm-148, skill fix 13).
dev_apps() { ps -axo comm= | grep -E 'cmux DEV[^/]*\.app/Contents/MacOS/' | sed -E 's#.*/(cmux DEV[^/]*\.app)/.*#\1#' | sort -u; }
host_busy() {
  { for p in $(pgrep -x xcodebuild); do ps -o args= -p "$p"; done | grep -cE '(^| )test( |$)'
    dev_apps | grep -c .; } | awk '{s+=$1} END{print s+0}'
}
needs_host=0
for a in "$@"; do [ "$a" = test ] && needs_host=1; done

# make tests the tree in the folder it runs in: the caller's, moved by each -C in turn. BUILD_ID= names only the
# build slot. On 2026-12-01 a mutation run from Tom's default checkout tested his tree and passed under the
# mutation (cm-148, skill fix 12), so a command whose first word is make must run in one of the sync's two trees:
# $SYNC_W, or the pre-sync control at $SYNC_T/control-ws (references/setup.md). Of make's options this reads only
# -C <dir>, -C<dir>, --directory <dir> and --directory=<dir>, and refuses the rest: make also moves on -sC <dir> or
# --dir=<dir>, and `make test -- -C <dir>` runs test where it stands. A make word after the first (env X=y make
# test) is refused, so put make first; a make inside one shell word (zsh -fc 'make …') isn't read. Nor is make
# under another name (gnumake, gmake), or a make variable: `make test DEV=<another checkout>/rbf/scripts/dev.sh`
# runs here but tests that tree, since dev.sh changes to its own root. So this check stops a run started in the
# wrong folder, not a command typed to get past it.
# cd -P throughout: make's chdir resolves .. on the real path, not on the symlink the caller came through.
unset CDPATH   # so cd neither searches nor prints
make_dir() {   # sets here= the folder `make "$@"` would run in ('' if one is missing), or bad= an option it can't read
  local d next=0 a='' sub=''
  here=''; bad=''; d=$(pwd -P)
  for a in "$@"; do
    if [ $next = 1 ]; then sub=$a; next=0
    else
      case $a in
        -C|--directory) next=1; continue ;;
        -C?*) sub=${a#-C} ;;
        --directory=*) sub=${a#--directory=} ;;
        -*) bad=$a; return ;;
        *) continue ;;
      esac
    fi
    d=$(cd -P -- "$d" 2>/dev/null && cd -P -- "$sub" 2>/dev/null && pwd -P) || return
  done
  [ $next = 0 ] && here=$d
}
if [ "${1##*/}" = make ]; then
  make_dir "$@"
  ours=0
  for tree in "${SYNC_W:-}" "$T/control-ws"; do
    [ -n "$tree" ] && [ -n "$here" ] && [ "$here" = "$(cd -P -- "$tree" 2>/dev/null && pwd -P)" ] && ours=1
  done
  if [ -n "$bad" ]; then
    echo "run-tests: refusing make's '$bad': this check follows only -C <dir>, -C<dir> and --directory[=]<dir>, and make's other options can move it (-sC <dir>) or end its options (--)" >&2
    exit 2
  elif [ $ours = 0 ]; then
    echo "run-tests: make would run in ${here:-a missing folder}, which is neither \$SYNC_W (${SYNC_W:-unset}) nor the control ($T/control-ws); pass -C <one of them>" >&2
    exit 2
  fi
else
  for a in "${@:2}"; do
    if [ "${a##*/}" = make ]; then
      echo "run-tests: put make first, so this check can read where it runs; give it a variable as make … NAME=value, or through RUN_PASS_ENV" >&2
      exit 2
    fi
  done
fi

if [ $needs_host = 1 ]; then
  waited=0
  while [ "$(host_busy)" != 0 ]; do
    if [ $waited = 0 ]; then
      echo "run-tests: a test run or a dev app is live; waiting for the host" >&2
      dev_apps | sed 's/^/run-tests:   running: /' >&2
    fi
    waited=$((waited + 1)); sleep 30
    [ $waited -gt 240 ] && { echo "run-tests: host still busy after 2 h" >&2; exit 3; }
  done
fi

{
  echo '#!/bin/zsh'
  echo "source $HERE/scrub-env.zsh"
  printf 'export PATH=%q\n' "$PATH"
  for v in CMUX_ZIG CMUX_DEV_CODESIGN_IDENTITY CMUX_TUI_CLIENT_LOCAL ${RUN_PASS_ENV:-}; do
    [ -n "${!v+x}" ] && printf 'export %s=%q\n' "$v" "${!v}"
  done
  # 2026-11-23: after an account switch the tab's login shell had GOPATH=/go (~/.zprofile builds it from LOCAL_PATH,
  # which only ~/.zshrc sets, later), so wireguard-go's build failed on a read-only /go. Use the value .zprofile means.
  printf 'case "${GOPATH:-}" in ""|/go) export GOPATH="$HOME/local/go" ;; esac\n'
  printf 'cd %q || exit 97\n' "$PWD"
  printf 'echo "run-tests: start $(date +%%H:%%M:%%S) in $(launchctl managername) cwd=$PWD"\n'
  printf 'exec perl %q %d' "$HERE/bounded.pl" $((timeout_min * 60))
  for a in "$@"; do printf ' %q' "$a"; done
  echo
} > "$script"

S=$(CMUX_SOCKET_PATH=$SOCK "$C" --json --id-format both tree --workspace "$WS" 2>/dev/null \
  | jq -r --arg t "$TAB_TITLE" '.windows[].workspaces[].panes[].surfaces[] | select(.title == $t) | .ref' | head -1)
[ -n "$S" ] || { echo "run-tests: tab \"$TAB_TITLE\" not found in $WS" >&2; exit 2; }
CMUX_SOCKET_PATH=$SOCK "$C" send --workspace "$WS" --surface "$S" "zsh $script > $log 2>&1; echo \$? > $ex"$'\n' >/dev/null \
  || { echo "run-tests: send failed" >&2; exit 2; }

limit=$(( (timeout_min + 10) * 12 ))
for i in $(seq 1 $limit); do [ -s "$ex" ] && break; sleep 5; done
[ -s "$ex" ] || { echo "run-tests: no exit after $((timeout_min + 10)) min; log $log" >&2; exit 4; }
code=$(cat "$ex")

if [ -n "${RUN_RESULTS_JSON:-}" ]; then
  # Every bundle the run names (dev.sh names one per scheme since #cm-142.1): the first to RUN_RESULTS_JSON,
  # the next ones beside it as <name>-2.json, <name>-3.json.
  n=0
  grep -o 'result bundle -> .*' "$log" | sed 's/^result bundle -> //' | while IFS= read -r bundle; do
    n=$((n + 1))
    out=$RUN_RESULTS_JSON
    [ $n -eq 1 ] || out="${RUN_RESULTS_JSON%.json}-$n.json"
    if [ -d "$bundle" ]; then
      mkdir -p "$(dirname "$out")"
      xcrun xcresulttool get test-results tests --path "$bundle" --format json > "$out" 2>>"$log" \
        && echo "run-tests: results -> $out"
    else
      echo "run-tests: bundle $bundle named in the log but missing" >&2
    fi
  done
  grep -q 'result bundle -> ' "$log" || echo "run-tests: no result bundle named in the log" >&2
fi
echo "run-tests: $name exit=$code log=$log"
exit "$code"
