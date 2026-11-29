#!/bin/bash
# run-package-suites.sh <roster.tsv> <tree root> <out dir> [<moved-map.tsv>]
#
# cm-97.2 (2026-11-29): the per-suite package runs S24 reads. roster-check.py counts a package suite's tests only from
# its own `<out dir>/<Suite>.log`, never from a whole-package log, so each fork test suite under `Packages/` runs alone:
# `swift test --package-path <pkg> --filter '[./]<Suite>/'`: `Module.Suite/test()` for a top-level suite,
# `Module.Outer/Suite/test()` for a nested one, which `\.<Suite>/` missed (the cold review, 2026-11-29). The suites are the roster's (feature-test-roster.py): each
# present row whose file sits under `Packages/<group>/<package>/Tests/`. With the moved map (the merge's tree), a file
# runs at the path it moved to. Run it on the merge's tree into $SYNC_T/packages/merge/suites, and on the control's
# into $SYNC_T/packages/control/suites. cm-142 ran the same phase from its own script, with its own suite list.
#
# SYNC_PKG_SKIP (default `Packages/macOS/CmuxFoundation`, whose test target doesn't compile under Xcode 27) names the
# packages left out. Their suites read `not run` in S24, which fails unless a ledger rule row naming S24 says why.
# Each run gets run-tests.sh's environment scrub (scrub-env.zsh), default priority (utility QoS fails Swift's
# yield-based waits, rbf/AGENTS.md), a bound of RUN_TIMEOUT_MIN minutes (default 20), and SwiftPM's build in
# SYNC_SPM (default $SYNC_T/packages/spm), one folder per tree and package, so the tree gets no `.build`.
# Prints one line per suite: `<suite> exit=<n> <its Test run line>`, or why it was skipped. bash 3.2 (/bin/bash).
set -uo pipefail
[ $# -ge 3 ] || { echo "usage: run-package-suites.sh <roster.tsv> <tree root> <out dir> [<moved-map.tsv>]" >&2; exit 2; }
R=$1; W=$2; OUT=$3; MOVED=${4:-}
HERE="$(cd "$(dirname "$0")" && pwd)"
SKIP="${SYNC_PKG_SKIP-Packages/macOS/CmuxFoundation}"
SPM="${SYNC_SPM:-${SYNC_T:?set SYNC_T, see the skill Set up}/packages/spm}"
MIN="${RUN_TIMEOUT_MIN:-20}"
[ -f "$R" ] || { echo "no roster: $R" >&2; exit 2; }
[ -d "$W" ] || { echo "no tree: $W" >&2; exit 2; }
[ -z "$MOVED" ] || [ -f "$MOVED" ] || { echo "no moved map: $MOVED" >&2; exit 2; }
mkdir -p "$OUT"
awk -F'\t' -v moved="$MOVED" '
  BEGIN { if (moved != "") while ((getline l < moved) > 0) { split(l, a, "\t"); m[a[1]] = a[2] } }
  $4 == "present" && $3 != "-" {
    f = ($2 in m) ? m[$2] : $2
    if (match(f, /^Packages\/[^\/]+\/[^\/]+\/Tests\//)) print substr(f, 1, RLENGTH - 7) "\t" $3
  }' "$R" | sort -u |
while IFS=$'\t' read -r pkg s; do
  case " $SKIP " in *" $pkg "*) echo "$s skipped: $pkg is in SYNC_PKG_SKIP"; continue ;; esac
  [ -d "$W/$pkg" ] || { echo "$s skipped: no $W/$pkg"; continue; }
  log="$OUT/$s.log"
  /bin/zsh -fc 'source "$1"; shift; exec perl "$@"' pkgsuite "$HERE/scrub-env.zsh" "$HERE/bounded.pl" $((MIN * 60)) \
    swift test --package-path "$W/$pkg" --scratch-path "$SPM/$(basename "$W")-${pkg##*/}" --filter "[./]$s/" > "$log" 2>&1
  code=$?
  echo "$s exit=$code $(sed 's/\x1b\[[0-9;]*m//g' "$log" | grep -aoE 'Test run with [0-9]+ tests?.*|Executed [0-9]+ tests?, with [0-9]+ failures?.*' | tail -1 | cut -c1-100)"
done
