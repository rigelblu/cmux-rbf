#!/bin/bash
# copy-id-state.sh <from bundle id> <to bundle id>
#
# Scenario 13 of cm-142's brief, step 4 (16_verification.md:223-230), run as
#   bash $SYNC_TOOLS/copy-id-state.sh com.cmuxterm.app.debug.cm.142.control com.cmuxterm.app.debug.cm.142
#   bash $SYNC_TOOLS/copy-id-state.sh com.cmuxterm.app.debug.cm.142 com.cmuxterm.app.debug.cm.142.control   (step 6)
# The brief's rules, quoted:
#   - "it copies the defaults domain (`defaults export` of the first id, `defaults delete` of the second, `defaults
#     import` into it), every entry directly under `~/Library/Application Support/cmux/` whose name carries exactly
#     the first id, and `~/Library/Application Support/<id>`, `~/Library/WebKit/<id>`, `~/Library/HTTPStorages/<id>`,
#     `~/Library/HTTPStorages/<id>.binarycookies` and `~/Library/Saved Application State/<id>.savedState` when
#     present. Each copy takes the second id in the first id's place in its name"
#   - "before it copies, it removes every live entry the rule matches for the second id, so nothing of the target
#     app's own state is left beside the copy"
#   - "it sources `${K:?}/rbf/scripts/lib/rbf-id-match.sh` ... and decides each name with `rbf_id_entry_kind`; it
#     restates no part of the rule. A name the function calls `unknown-kind` is printed `logged, not copied: <name>`
#     and left alone"
#   - "it refuses and changes nothing while either app runs: `. ${K:?}/rbf/scripts/lib/rbf-procs.sh; rbf_app_running
#     'cmux DEV cm-142(-control)?\.app/Contents/MacOS/'`"
#   - "it refuses either id when it is `com.cmuxterm.app`, `com.cmuxterm.app.rbf` or
#     `com.cmuxterm.app.debug.rbf.dogfood`, and every path it deletes carries `${VAR:?}`"
#   - "it prints one `copied: <from> -> <to>` line per entry, and a last line `entries copied: <n>  logged: <m>`"
#
# The entry lists come from rbf-id-match.sh's `rbf_id_library_entries` (matching names under Application
# Support/cmux/, then the five fixed places) and `rbf_id_unknown_entries`; this script restates neither.
#
# Choices where the brief is silent (CONTROLS.md lists them):
#   - it also refuses an empty id, the same id twice, an id that holds `/` or a glob character, and a missing
#     rbf-id-match.sh or rbf-procs.sh
#   - unknown-kind names are logged for the first id. The second id's unknown-kind names are left alone and not
#     logged: for `…cm.142` they are the control app's `…cm.142.control` entries, which this step must not touch
#   - the defaults domain counts as one entry copied; `defaults delete` of an absent domain is not an error
#   - any copy that fails stops the script (set -e) with what is already copied printed
# Seams for the controls only: CIS_LIBRARY (default $HOME/Library) and CIS_DEFAULTS (default `defaults`).
# bash 3.2 (/bin/bash).
set -euo pipefail

K="${K:-"$(cd "$(dirname "$0")/../../../.." && pwd)"}"   # the checkout holding rbf/scripts: this skill's own
LIB="${CIS_LIBRARY:-$HOME/Library}"
DEFAULTS="${CIS_DEFAULTS:-defaults}"

die() { printf 'copy-id-state: %s\n' "$*" >&2; exit 1; }

[ $# -eq 2 ] || die "usage: copy-id-state.sh <from bundle id> <to bundle id>"
FROM="$1"; TO="$2"
for id in "$FROM" "$TO"; do
  [ -n "$id" ] || die "refused: an id is empty"
  case "$id" in
    com.cmuxterm.app|com.cmuxterm.app.rbf|com.cmuxterm.app.debug.rbf.dogfood) die "refused: $id is not a test id" ;;
    */*|*'*'*|*'?'*|*'['*) die "refused: $id holds a character a bundle id does not" ;;
  esac
done
[ "$FROM" != "$TO" ] || die "refused: both ids are $FROM"
[ -f "${K:?}/rbf/scripts/lib/rbf-id-match.sh" ] || die "no ${K}/rbf/scripts/lib/rbf-id-match.sh"
[ -f "${K:?}/rbf/scripts/lib/rbf-procs.sh" ] || die "no ${K}/rbf/scripts/lib/rbf-procs.sh"
# shellcheck source=/dev/null
. "${K:?}/rbf/scripts/lib/rbf-id-match.sh"
# shellcheck source=/dev/null
. "${K:?}/rbf/scripts/lib/rbf-procs.sh"
APP_RE="${SYNC_APP_RE:-cmux DEV ${SYNC_ID:?set SYNC_ID}(-control)?\.app/Contents/MacOS/}"
if rbf_app_running "$APP_RE"; then
  die "refused: an app runs, nothing changed: $(rbf_app_pids "$APP_RE" | tr '\n' ' ')"
fi
[ -d "$LIB" ] || die "no library at $LIB"

logged=0
while IFS= read -r name; do
  [ -n "$name" ] || continue
  printf 'logged, not copied: %s\n' "$name"
  logged=$((logged + 1))
done <<EOF
$(rbf_id_unknown_entries "$FROM" "$LIB")
EOF

# 1. remove the target's live entries, by the same rule
while IFS= read -r rel; do
  [ -n "$rel" ] || continue
  command rm -rf "${LIB:?}/${rel:?}"
  printf 'removed: %s\n' "$LIB/$rel"
done <<EOF
$(rbf_id_library_entries "$TO" "$LIB")
EOF

# 2. the defaults domain
copied=0
tmp="$(mktemp -d "${TMPDIR:-/tmp}/copy-id-state.XXXXXX")"
trap 'command rm -rf "${tmp:?}"' EXIT
"$DEFAULTS" export "$FROM" "$tmp/defaults.plist"
"$DEFAULTS" delete "$TO" >/dev/null 2>&1 || true
"$DEFAULTS" import "$TO" "$tmp/defaults.plist"
printf 'copied: defaults %s -> defaults %s\n' "$FROM" "$TO"
copied=$((copied + 1))

# 3. every entry of the first id, renamed for the second
while IFS= read -r rel; do
  [ -n "$rel" ] || continue
  dir="${rel%/*}"; name="${rel##*/}"
  case "$name" in
    *"$FROM"*) ;;
    *) die "entry $rel does not carry $FROM in its name" ;;
  esac
  newname="${name/"$FROM"/$TO}"
  src="$LIB/$rel"; dst="$LIB/$dir/$newname"
  [ ! -e "$dst" ] || die "refused: $dst exists after the removal step"
  mkdir -p "$LIB/$dir"
  ditto "$src" "${dst:?}"
  printf 'copied: %s -> %s\n' "$src" "$dst"
  copied=$((copied + 1))
done <<EOF
$(rbf_id_library_entries "$FROM" "$LIB")
EOF

printf 'entries copied: %d  logged: %d\n' "$copied" "$logged"
