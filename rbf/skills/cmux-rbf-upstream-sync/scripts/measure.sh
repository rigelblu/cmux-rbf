#!/usr/bin/env bash
# measure.sh — measure an upstream sync for one pair of revisions, before any merge exists.
# usage: measure.sh <pre> <up> [--jj] [--out <dir>]
#   pre   the fork's main before the sync        up   the upstream revision to merge
#   --jj  also counts jj's conflicted paths: one trial merge commit, made from the sync's workspace $SYNC_W
#         and abandoned right after; both operations are appended to $T/ops.txt
# Otherwise read-only on the repo: `git merge-tree --write-tree` writes objects only, and the
# rest reads. Every output lands in <dir> (default $T/measure/<pre12>-<up12>-<time>), and
# summary.txt holds one line per measure, each with what it counted over.
# Written 2026-11-22 for cm-142 so a re-pin of either side costs one run. Validated by a control
# run on the 2026-11-16 pair (259ae65b07fe, v0.65.2.2) against that day's recorded numbers.
set -uo pipefail
T="${SYNC_T:?set SYNC_T, see the skill Set up}"
G="${SYNC_GIT_DIR:?set SYNC_GIT_DIR, see the skill Set up}"
GG=$G/modules/ghostty
W="${SYNC_W:-}"                                  # needed by --jj only
WSN="${SYNC_WS_NAME:-${W##*/}}"                   # its jj workspace name
TOOLS="$(cd "$(dirname "$0")" && pwd)"
die() { echo "measure.sh: $*" >&2; exit 2; }
g() { git --git-dir="$G" "$@"; }
gg() { git --git-dir="$GG" "$@"; }
[ $# -ge 2 ] || die "usage: measure.sh <pre> <up> [--jj] [--out <dir>]"
PRE=$(g rev-parse --verify -q "${1}^{commit}") || die "no commit: $1"
UP=$(g rev-parse --verify -q "${2}^{commit}") || die "no commit: $2"
shift 2
JJ=0; OUT=""
while [ $# -gt 0 ]; do
  case "$1" in
    --jj) JJ=1 ;;
    --out) OUT="$2"; shift ;;
    *) die "unknown argument: $1" ;;
  esac
  shift
done
[ -n "$OUT" ] || OUT="$T/measure/${PRE:0:12}-${UP:0:12}-$(date +%Y%m%d-%H%M)"
mkdir -p "$OUT" || die "cannot make $OUT"
S="$OUT/summary.txt"; : > "$S"
say() { printf '%s\n' "$*" | tee -a "$S"; }
count() { grep -c . "$1" 2>/dev/null || true; }
# The skill's Set up exports BASE, the second parent of the newest `sync |` merge on main. Without it, the merge base:
# the same commit when the last sync took upstream main, but not when it took a release cut off upstream's main,
# whose own commits merge-base would count as the fork's (the cold review, 2026-11-29)
BASE="${BASE:-$(g merge-base "$PRE" "$UP")}" || die "no merge base"
BASE="$(g rev-parse -q --verify "${BASE}^{commit}")" || die "BASE is not a commit"

say "pre ${PRE:0:12}  up ${UP:0:12}  base ${BASE:0:12}  measured $(date '+%Y-%m-%d %H:%M %Z')  out $OUT"
say "commits: pre..up $(g rev-list --count "$PRE..$UP") (merges $(g rev-list --merges --count "$PRE..$UP")); up..pre $(g rev-list --count "$UP..$PRE")"

# 1. git's trial merge: conflicted paths, conflict types, the merged tree with markers
g merge-tree --write-tree --name-only "$PRE" "$UP" > "$OUT/merge-tree.out" 2> "$OUT/merge-tree.err"
mt=$?
[ "$mt" -le 1 ] || die "git merge-tree exit $mt (see merge-tree.err)"
TREE=$(head -1 "$OUT/merge-tree.out")
awk 'NR==1 {next} /^$/ {exit} {print}' "$OUT/merge-tree.out" > "$OUT/conflicts-git.txt"
awk 'f {print} NR>1 && /^$/ {f=1}' "$OUT/merge-tree.out" > "$OUT/merge-messages.txt"
types=$(grep -o '^CONFLICT ([^)]*)' "$OUT/merge-messages.txt" | sed 's/^CONFLICT (//; s/)$//' | sort | uniq -c | awk '{printf "%s %s, ", $2, $1}' | sed 's/, $//')
say "git trial merge: exit $mt, conflicted paths $(count "$OUT/conflicts-git.txt"), merged tree ${TREE:0:12}; CONFLICT messages by type: $types"

# 2. regions inside the markers, kinds, and the fork features that touched each conflicted path
python3 -I "$TOOLS/measure-conflicts.py" "$G" "$BASE" "$PRE" "$TREE" "$OUT/conflicts-git.txt" \
  "$OUT/conflict-regions.tsv" "$OUT/conflict-feature-map.json" | tee -a "$S"
say "by kind (files/regions): $(tail -n +2 "$OUT/conflict-regions.tsv" | awk -F'\t' '{f[$1]++; r[$1]+=$2} END {for (k in f) printf "%s %d/%d; ", k, f[k], r[k]}' | sed 's/; $//')"

# 3. files each side changed since the merge base, and the overlap
g diff --name-status --no-renames "$BASE" "$PRE" > "$OUT/fork-name-status.txt"
g diff --name-status --no-renames "$BASE" "$UP" > "$OUT/upstream-name-status.txt"
cut -f2 "$OUT/fork-name-status.txt" | sort > "$OUT/fork-changed.txt"
awk -F'\t' '$1=="A" {print $2}' "$OUT/fork-name-status.txt" | sort > "$OUT/fork-added.txt"
awk -F'\t' '$1=="M" {print $2}' "$OUT/fork-name-status.txt" | sort > "$OUT/fork-modified.txt"
awk -F'\t' '$1=="D" {print $2}' "$OUT/fork-name-status.txt" | sort > "$OUT/fork-deleted.txt"
cut -f2 "$OUT/upstream-name-status.txt" | sort > "$OUT/upstream-changed.txt"
comm -12 "$OUT/fork-changed.txt" "$OUT/upstream-changed.txt" > "$OUT/both-changed.txt"
sort "$OUT/conflicts-git.txt" > "$OUT/conflicts-git-sorted.txt"

# 4. fork-edited files upstream moved (jj doesn't follow a move; git does). The limit is raised
#    because git's default skips exhaustive rename detection on a diff this size
g -c diff.renameLimit=50000 diff -M --name-status --diff-filter=R "$BASE" "$UP" | awk -F'\t' '{print $2 "\t" $3}' | sort -t$'\t' -k1,1 > "$OUT/upstream-renames.txt"
join -t$'\t' "$OUT/fork-modified.txt" "$OUT/upstream-renames.txt" > "$OUT/moved-fork-edited.txt"
cut -f1 "$OUT/upstream-renames.txt" | sort > "$OUT/upstream-renamed-from.txt"
comm -23 "$OUT/both-changed.txt" "$OUT/conflicts-git-sorted.txt" | comm -23 - "$OUT/upstream-renamed-from.txt" > "$OUT/clean-merges.txt"
say "files changed since base, by path (--no-renames): fork $(count "$OUT/fork-changed.txt") ($(count "$OUT/fork-added.txt") added, $(count "$OUT/fork-modified.txt") modified, $(count "$OUT/fork-deleted.txt") deleted); upstream $(count "$OUT/upstream-changed.txt") ($(g diff --name-only "$BASE" "$UP" 2>/dev/null | grep -c .) with git's default rename limit, the 2026-11-16 method); both $(count "$OUT/both-changed.txt"); both, not conflicted and not moved by upstream $(count "$OUT/clean-merges.txt")"
say "fork-edited files upstream moved: $(count "$OUT/moved-fork-edited.txt") (of $(count "$OUT/upstream-renames.txt") upstream renames); into cmuxCLITests: $(awk -F'\t' '$1 ~ /^cmuxTests\// && $2 ~ /^cmuxCLITests\//' "$OUT/moved-fork-edited.txt" | grep -c . || true)"

# 5. workflows that can start by themselves
for r in "$PRE" "$UP"; do python3 -I "$TOOLS/workflow-triggers.py" "$r" 2>&1 | tail -1 | tee -a "$S"; done

# 6. lines one side removed that the other adds again (all files both changed)
python3 -I "$TOOLS/readded-lines.py" "$BASE" "$PRE" "$UP" "$OUT/both-changed.txt" > "$OUT/readded.txt" 2>&1
say "$(tail -1 "$OUT/readded.txt")"

# 7. blocks both sides added that merged into two copies (files both changed, conflicts skipped)
python3 -I "$TOOLS/doubled-blocks.py" "$BASE" "$PRE" "$UP" "$TREE" "$OUT/both-changed.txt" --skip "$OUT/conflicts-git-sorted.txt" > "$OUT/doubled.txt" 2>&1
say "$(tail -1 "$OUT/doubled.txt")"

# 8. localization keys and locales on pre that upstream's side lacks (pre against itself is the control)
python3 -I "$TOOLS/l10n-keys.py" "$G" "$PRE" "$PRE" > "$OUT/l10n-control.txt" 2>&1
python3 -I "$TOOLS/l10n-keys.py" "$G" "$PRE" "$UP" > "$OUT/l10n-pre-vs-up.txt" 2>&1
say "l10n keys lost, pre against itself: $(tail -1 "$OUT/l10n-control.txt"); pre against up: $(tail -1 "$OUT/l10n-pre-vs-up.txt")"

# 9. pins, versions, toolchain, schemes
for name in base pre up; do
  case $name in base) r=$BASE ;; pre) r=$PRE ;; up) r=$UP ;; esac
  pbx=$(g show "${r}:cmux.xcodeproj/project.pbxproj" 2>/dev/null)
  say "$name ${r:0:12}: ghostty $(g ls-tree "$r" ghostty | awk '{print substr($3,1,12)}'), vendor/bonsplit $(g ls-tree "$r" vendor/bonsplit | awk '{print substr($3,1,12)}'), $(printf '%s' "$pbx" | grep -m1 -o 'MARKETING_VERSION = [^;]*'), $(printf '%s' "$pbx" | grep -m1 -o 'CURRENT_PROJECT_VERSION = [^;]*'), .xcode-version $(g show "${r}:.xcode-version" 2>/dev/null | head -1), workflows $(g ls-tree --name-only "$r" .github/workflows/ | grep -c .), schemes: $(g ls-tree --name-only "$r" cmux.xcodeproj/xcshareddata/xcschemes/ | sed 's#.*/##; s#\.xcscheme$##' | tr '\n' ' ')"
done

# 10. upstream facts the fork's sync notes depend on
say "up: Packages/macOS/CMUXProjectModel $(g cat-file -e "${UP}:Packages/macOS/CMUXProjectModel/Package.swift" 2>/dev/null && echo present || echo gone); Package.swift files depending on tuist/XcodeProj: $(g grep -l 'tuist/XcodeProj' "$UP" -- '*Package.swift' 2>/dev/null | grep -c .); combinePrecedence occurrences: $(g grep -c combinePrecedence "$UP" -- Packages Sources CLI 2>/dev/null | awk -F: '{s+=$NF} END {print s+0}')"

# 11. fork facts on pre: pruned-text markers and the "what a sync must keep" sections. They live in
#     this skill's references/what-to-keep.md, briefly in rbf/SYNC-NOTES.md, and in rbf/AGENTS.md on older
#     revs: read the first that exists
say "pre: 'cmux-rbf: pruned upstream text' markers $(g grep -c 'cmux-rbf: pruned upstream text' "$PRE" -- CLAUDE.md skills docs .claude/commands 2>/dev/null | awk -F: '{s+=$NF; n++} END {print s+0 " in " n+0 " files"}')"
NOTES=rbf/AGENTS.md
for n in rbf/skills/cmux-rbf-upstream-sync/references/what-to-keep.md rbf/SYNC-NOTES.md; do
  g cat-file -e "${PRE}:$n" 2>/dev/null && { NOTES=$n; break; }
done
g show "${PRE}:$NOTES" | grep -E '^### .*#cm-[0-9]' > "$OUT/sync-keep-sections.txt"
say "pre: $NOTES sections naming a #cm id: $(count "$OUT/sync-keep-sections.txt")"

# 12. ghostty: the fork's commit against upstream's pin
FG=$(g ls-tree "$PRE" ghostty | awk '{print $3}')
UG=$(g ls-tree "$UP" ghostty | awk '{print $3}')
if gg cat-file -e "${UG}^{commit}" 2>/dev/null && gg cat-file -e "${FG}^{commit}" 2>/dev/null; then
  MBG=$(gg merge-base "$FG" "$UG")
  gg merge-tree --write-tree --name-only "$FG" "$UG" > "$OUT/ghostty-merge-tree.out" 2>&1
  gmt=$?
  awk 'NR==1 {next} /^$/ {exit} {print}' "$OUT/ghostty-merge-tree.out" > "$OUT/ghostty-conflicts.txt"
  say "ghostty: fork ${FG:0:12}, upstream pin ${UG:0:12}, merge base ${MBG:0:12}; the pin has $(gg rev-list --count "$FG..$UG") commits the fork lacks, the fork $(gg rev-list --count "$UG..$FG") the pin lacks; $(gg show "${UG}:build.zig.zon" | grep -m1 -o 'minimum_zig_version = "[^"]*"'); trial merge exit $gmt, conflicted paths $(count "$OUT/ghostty-conflicts.txt")"
else
  say "ghostty: an object is missing (fork ${FG:0:12}, pin ${UG:0:12}); not measured"
fi

# 13. jj's trial merge (optional): jj doesn't follow moves, so its list differs from git's
if [ "$JJ" = 1 ]; then
  [ -n "$W" ] || die "--jj needs SYNC_W, the sync's jj workspace"
  B=$(jj --ignore-working-copy -R "$W" op log --no-graph -n 1 -T 'id.short(12)')
  msg="measure.sh trial merge ${PRE:0:12}+${UP:0:12}, abandon"
  jj -R "$W" new --no-edit -m "$msg" "$PRE" "$UP" > "$OUT/jj-new.out" 2>&1 || die "jj new failed (see jj-new.out)"
  ID=$(jj --ignore-working-copy -R "$W" log --no-graph -r "children($PRE) & children($UP) & description(substring:\"$msg\")" -T 'commit_id ++ "\n"' | head -1)
  [ -n "$ID" ] || die "trial merge commit not found (see jj-new.out)"
  # from inside the workspace: jj prints paths relative to the shell's folder
  (cd "$W" && jj --ignore-working-copy resolve --list -r "$ID") > "$OUT/conflicts-jj.txt" 2>&1
  jj -R "$W" abandon "$ID" > "$OUT/jj-abandon.out" 2>&1 || echo "measure.sh: abandon of $ID failed; abandon it by hand" >&2
  jj --ignore-working-copy -R "$W" op log --no-graph -T 'id.short(12) ++ " " ++ workspace_name ++ " " ++ description.first_line() ++ "\n"' \
    | awk -v b="$B" '$1==b {exit} {print}' > "$OUT/jj-ops.txt"
  { echo "# $(date '+%Y-%m-%d %H:%M') measure.sh trial merge ${PRE:0:12}+${UP:0:12} (commit ${ID:0:12}, made and abandoned)"; awk -v ws="$WSN@" '$2==ws {print $1}' "$OUT/jj-ops.txt"; } >> "$T/ops.txt"
  # the new and the abandon are two operations; fewer under $WSN@ means the name is wrong and ops.txt lacks them
  nops=$(awk -v ws="$WSN@" '$2==ws' "$OUT/jj-ops.txt" | grep -c .)
  [ "$nops" -ge 2 ] || say "warning: $nops of the trial merge's operations name workspace $WSN@ (jj-ops.txt), so ops.txt lacks them: set SYNC_WS_NAME to the workspace's jj name and log them by hand"
  awk '{print $1}' "$OUT/conflicts-jj.txt" | sort > "$OUT/conflicts-jj-paths.txt"
  kinds=$(sed -E 's/^[^ ]+ +//' "$OUT/conflicts-jj.txt" | sort | uniq -c | awk '{c=$1; $1=""; printf "%s:%s, ", substr($0,2), c}' | sed 's/, $//')
  say "jj trial merge: conflicted paths $(count "$OUT/conflicts-jj-paths.txt") (shared with git $(comm -12 "$OUT/conflicts-jj-paths.txt" "$OUT/conflicts-git-sorted.txt" | grep -c .), jj only $(comm -23 "$OUT/conflicts-jj-paths.txt" "$OUT/conflicts-git-sorted.txt" | grep -c .), git only $(comm -13 "$OUT/conflicts-jj-paths.txt" "$OUT/conflicts-git-sorted.txt" | grep -c .)); $kinds; ops logged: $(awk -v ws="$WSN@" '$2==ws' "$OUT/jj-ops.txt" | grep -c .); trial commits still visible: $(jj --ignore-working-copy -R "$W" log --no-graph -r "children($PRE) & children($UP) & description(substring:\"$msg\")" -T 'commit_id ++ "\n"' 2>/dev/null | grep -c .)"
fi

say "disk: $(df -g "$T" | awk 'NR==2 {print $4 " GiB free on " $NF}')"
