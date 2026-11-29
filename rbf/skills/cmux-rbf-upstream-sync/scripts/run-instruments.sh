#!/bin/bash
# run-instruments.sh <merged-rev | tree>
#
# cm-142.1: runs every read-only instrument 16_verification.md names, on one rev, each with the brief's own command
# line, and writes a summary that says PASS or FAIL against the line the brief expects. No test runs, no app, no jj,
# no network, no git writes but unreferenced objects (the S3 control trees, through plant.sh's temporary index).
#
# cm-97.2 (2026-11-29, Tom: "Tool, hand marker list (Recommended)"): a sync runs it unedited. What the commits give,
# it works out from them: the fork's pre-sync ghostty commit (S18), the catalog count (S7), PRE's pruned-text count
# (S8), the workflow files the merge should hold (S9). What a sync decides, it reads from files: the marker list S8
# checks, `references/fork-markers.txt`, which a sync extends with the features shipped since; and the lists its own
# scenarios wrote for S19 to audit, named one per line in $T/s19-lists.txt.
#
# Scenarios keep cm-142's numbers; the brief lines each step runs are in cm-142's 16_verification.md:
#   S3   :78-98    fork-delta real run, controls (a)-(e)
#   S4   :99-105   caller sweep, project.pbxproj duplicate ids (the lint and `xcodebuild -list` need $W: not run)
#   S7   :159-165  l10n-keys, and each catalog loading as JSON (read from the rev, not from $W)
#   S8   :166-178  pruned-text markers, fork removals undone under the pruned paths, the marker set
#   S9   :179-185  workflow-triggers.py and the repo's audit on the rev (the `gh api` reads need the network: not run)
#   S10  :186-192  relay allowlist on RemoteRelayRoutingSchema.swift (the conductor's G1 ruling), scoped key sets
#   S12  :200-208  default chords, flag fallbacks, settings defaults
#   S14  :236-242  upstream-delta, control (a) and the real run
#   S18  :373-383  ghostty ancestry in $GW, the pointer $MERGED records, Bonsplit fork-delta (`zig build test`: not run)
#   S19  :384-394  ledger audit over this script's own lists, step 10's four, and the ones $T/s19-lists.txt names
#   S24  :499-523  feature-test-roster and roster-check (its results dirs come from test runs; absent ones are named)
#
# Each output is $T/instruments/<rev12>/<scenario>[-<part>].txt; summary.txt holds one line per check:
#   <check> <TAB> PASS|FAIL|CHECK|NOT RUN <TAB> got: <line> <TAB> expected: <line>
# CHECK means the brief asks a person to read the output (a list with ledger rows), not a fixed line.
#
# Inputs from the setup block: PRE (env, else $T/commits.env, else main), UP, the ledger, the moved map, the
# conflict list. Lists the sync's own scenarios write (cm-142's were S33-S52) are read from $T as $T/s19-lists.txt
# names them; S19 names each missing one, and is NOT RUN without the file.
# RI_SKIP="S3 S14" skips the real runs of fork-delta and upstream-delta, and S3's planted controls (b)-(d), which are
# read against the real run; control (a), (e) and S14's control (a) still run. With PRE standing in
# for the merge, diff($UP -> $PRE) lists every line upstream changed: fork-delta ran over 10 minutes and wrote 278 MB
# before it was stopped. On a real merge both are short.
# RI_RESULTS (default $T/tests/merge, the frozen tip's first full run) and RI_PKG (default $T/packages/merge) name the
# test results S24 reads: a refreeze points them at the full rerun and the package run on its own tip (diag-a,
# 2026-11-23; control in CONTROLS.md; old copy run-instruments.before-results-env.sh).
# bash 3.2 (/bin/bash).
set -uo pipefail

G="${SYNC_GIT_DIR:?set SYNC_GIT_DIR, see the skill Set up}"
T="${SYNC_T:?set SYNC_T, see the skill Set up}"
TL="$(cd "$(dirname "$0")" && pwd)"
B="${BASE:?set BASE, the last sync point}"
UP="$(git --git-dir="$G" rev-parse "${UP:?set UP, the upstream commit merged}")"
K="$(cd "$(dirname "$0")/../../../.." && pwd)"   # the checkout holding rbf/scripts: this skill's own
GW="${SYNC_GHOSTTY_WT:-}"                          # the ghostty worktree; S18 is NOT RUN without it
GBR="${SYNC_GHOSTTY_BRANCH:-${SYNC_ID:-}-ghostty}"  # its branch holding the merged ghostty
S4T="${SYNC_S4_TRIAGE:-$T/triage/s4-triage.py}"   # this sync's triage of S4's lost callers; S4-explained is NOT RUN without it
GG=$G/modules/ghostty
LEDGER=$T/resolution-ledger.tsv
MOVED=$T/moved-map.tsv

[ $# -eq 1 ] || { echo "usage: run-instruments.sh <merged-rev>" >&2; exit 2; }
# A commit, or a tree (git's trial merge tree stands in for the merge before it exists). The S18 pointer check reads
# the gitlink from either.
M="$(git --git-dir=$G rev-parse -q --verify "$1^{commit}" 2>/dev/null || git --git-dir=$G rev-parse -q --verify "$1^{tree}")" \
  || { echo "not a commit or tree: $1" >&2; exit 2; }
if [ -z "${PRE:-}" ]; then
  if [ -s $T/commits.env ]; then PRE="$(sed -n 's/.*PRE=\([0-9a-f]\{40\}\).*/\1/p' $T/commits.env)"; fi
  [ -n "${PRE:-}" ] || PRE="$(git --git-dir=$G rev-parse main)"
fi
PRE="$(git --git-dir=$G rev-parse -q --verify "${PRE}^{commit}")" || { echo "bad PRE" >&2; exit 2; }
# Step 1 of the skill builds both; an empty map means no fork-edited file moved (cm-97.2 review, 2026-11-29)
[ -f $MOVED ] && [ -f $T/moved-map.sed ] || { echo 'moved map not built: see the skill, step 1'; exit 1; }
GUP="$(git --git-dir=$G ls-tree $UP ghostty | awk '{print $3}')"
GF="$(git --git-dir=$G ls-tree $PRE ghostty | awk '{print $3}')"   # the fork's ghostty before the sync (cm-142: 1cb1aaa67)
[ -n "$GF" ] || { echo "PRE records no ghostty commit" >&2; exit 2; }
# S7: the catalogs l10n-explained.py compares, PRE's (Localizable.xcstrings and web/messages/*.json; cm-142: 21)
NCAT=$(( $(git --git-dir=$G ls-tree --name-only $PRE web/messages/ | grep -c '\.json$') + 1 ))
# S9: the workflow files the merge should hold, upstream's minus the fork's deletions since BASE, plus its additions
wfl() { git --git-dir=$G ls-tree --name-only "$1" .github/workflows/ | grep -E '\.ya?ml$' | sort; }
NWF=$( { comm -23 <(wfl $UP) <(comm -23 <(wfl $B) <(wfl $PRE)); comm -13 <(wfl $B) <(wfl $PRE); } | sort -u | wc -l | tr -d ' ')
MARKERS="$TL/../references/fork-markers.txt"      # S8's marker list: one ERE alternative per line, `#` comments
[ -s "$MARKERS" ] || { echo "no marker list at $MARKERS" >&2; exit 2; }
BS0="$(git --git-dir=$G ls-tree $B vendor/bonsplit | awk '{print $3}')"
BSUP="$(git --git-dir=$G ls-tree $UP vendor/bonsplit | awk '{print $3}')"
X="$(git -C "${GW:-/nonexistent}" rev-parse -q --verify "refs/heads/$GBR" 2>/dev/null || true)"

O="${RI_OUT:-$T/instruments/${M:0:12}}"
mkdir -p "${O:?}"
S=$O/summary.txt
: > "$S"
{
  echo "# run-instruments.sh on $(date '+%Y-%m-%d %H:%M:%S %Z')"
  echo "# MERGED=$M"
  echo "# PRE=$PRE  UP=$UP  BASE=$B"
  echo "# GUP=$GUP  GF=$GF  X=${X:-<none>}  BS0=$BS0  BSUP=$BSUP"
  echo "# derived: catalogs $NCAT  workflow files $NWF  markers from $MARKERS"
  echo "# S24 results: ${RI_RESULTS:-$T/tests/merge}  packages: ${RI_PKG:-$T/packages/merge}"
} > "$S"
echo "instruments: MERGED=${M:0:12} PRE=${PRE:0:12} -> $O"

# verdict <check> <got> <expected> [CHECK|NOT RUN]: PASS when got equals expected
verdict() {
  local st
  if [ $# -ge 4 ]; then st="$4"; elif [ "$2" = "$3" ]; then st=PASS; else st=FAIL; fi
  printf '%s\t%s\tgot: %s\texpected: %s\n' "$1" "$st" "$2" "$3" >> "$S"
}
lastline() { tail -1 "$1" 2>/dev/null; }
skip() { case " ${RI_SKIP:-} " in *" $1 "*) return 0 ;; esac; return 1; }

# conflicted paths, jj's `resolve --list` annotation stripped
sed -E 's/[[:space:]]+[0-9]+-sided conflict.*$//; s/[[:space:]]+$//' $T/conflicts-real.txt | sort -u > $O/conflict-paths.txt

# ---------------------------------------------------------------- S3 fork-delta
python3 $TL/fork-delta.py --base $B --pre $PRE --tag $B --merged $PRE > $O/S3-a.txt 2>&1
verdict S3-a "$(tail -2 $O/S3-a.txt | head -1)" "fork additions lost: 0  fork removals undone: 0  invented additions: 0  invented removals: 0"
if skip S3; then : > $O/S3.txt; verdict S3 "skipped (RI_SKIP)" "unexplained: 0" "NOT RUN"; else
python3 $TL/fork-delta.py --base $B --pre $PRE --tag $UP --merged $M --moved $MOVED --ledger $LEDGER > $O/S3.txt 2>&1
verdict S3 "$(lastline $O/S3.txt)" "unexplained: 0"; fi

# controls (b) (c) (d): pick lines, plant them into a tree of $M, rerun, and compare with the real run
python3 - "$G" "$B" "$PRE" "$UP" "$M" "$MOVED" "$O/S3.txt" > $O/S3-picks.txt 2>$O/S3-picks.err <<'PY'
import subprocess, sys
from collections import Counter
G, B, PRE, UP, M, MOVED, REAL = sys.argv[1:8]
def git(*a):
    r = subprocess.run(["git", f"--git-dir={G}", *a], capture_output=True)
    return r.stdout.decode("utf-8", "replace") if r.returncode == 0 else None
def norm(s): return " ".join(s.split())
moved = dict(l.rstrip("\n").split("\t")[:2] for l in open(MOVED) if "\t" in l)
listed = set()
for l in open(REAL):
    f = l.rstrip("\n").split("\t")
    if len(f) >= 5: listed.add((f[1], f[-1]))
names = git("-c", "core.quotePath=false", "diff", "--name-only", "--no-renames", "--diff-filter=M", B, PRE).split("\n")
names = [n for n in names if n.endswith(".swift")]
cache = {}
def lines(rev, p):
    k = (rev, p)
    if k not in cache:
        t = git("show", f"{rev}:{p}")
        cache[k] = None if t is None else t.split("\n")
    return cache[k]
def count(rev, p, t):
    ls = lines(rev, p)
    return 0 if ls is None else sum(1 for x in ls if norm(x) == t)
picks = {}
for p in names:
    if len(picks) == 3: break
    q = moved.get(p, p)
    if lines(M, q) is None: continue
    d = git("diff", "--no-renames", "-U0", B, PRE, "--", p) or ""
    adds = Counter(norm(l[1:]) for l in d.split("\n") if l.startswith("+") and not l.startswith("+++"))
    rems = [(norm(l[1:])) for l in d.split("\n") if l.startswith("-") and not l.startswith("---")]
    for t, n in sorted(adds.items()):
        if len(t) < 20 or (q, t) in listed: continue
        cb, cp, cm, cu = count(B, p, t), count(PRE, p, t), count(M, q, t), count(UP, q, t)
        if "b" not in picks and n == 1 and cb == 0 and cp == 1 and cm == 1 and cu == 0:
            ln = next(i for i, x in enumerate(lines(M, q), 1) if norm(x) == t)
            picks["b"] = (q, ln, t)
        elif "c" not in picks and n == 2 and cb == 0 and cp == 2 and cm == 2 and cu == 0:
            ln = next(i for i, x in enumerate(lines(M, q), 1) if norm(x) == t)
            picks["c"] = (q, ln, t)
    if "d" not in picks:
        for t in sorted(set(rems)):
            if len(t) < 20 or "\t" in t: continue
            cb, cp, cm, cu = count(B, p, t), count(PRE, p, t), count(M, q, t), count(UP, q, t)
            if cb == 1 and cp == 0 and cm == 0 and cu == 1:
                # its old place: between its nearest neighbours in the pin's file, above and below, each held exactly
                # once by both files and adjacent in the merged file (blank lines aside), so the merged file lines
                # up with the pin's around it. A line without such a gap is skipped (the iteration is sorted, so the
                # pick is the same on every run: it once varied with Python's string hashing)
                tl, ml = lines(UP, q), lines(M, q)
                i = next(k for k, x in enumerate(tl) if norm(x) == t)
                def uniq(x): return x and sum(1 for y in ml if norm(y) == x) == 1 and sum(1 for y in tl if norm(y) == x) == 1
                prev = next((norm(tl[j]) for j in range(i - 1, -1, -1) if uniq(norm(tl[j]))), None)
                nxt = next((norm(tl[j]) for j in range(i + 1, len(tl)) if uniq(norm(tl[j]))), None)
                if not prev or not nxt: continue
                pm = next(k for k, x in enumerate(ml) if norm(x) == prev)
                pn = next(k for k, x in enumerate(ml) if norm(x) == nxt)
                if pn <= pm or any(norm(x) for x in ml[pm + 1:pn]): continue
                at = pm + 2
                picks["d"] = (q, at, tl[i])
                break
for k in "bcd":
    if k in picks:
        q, ln, t = picks[k]
        print(f"{k}\t{q}\t{ln}\t{t}")
PY
plant_run() { # <control> <plant op>
  local tree
  tree="$(bash $TL/plant.sh "$M" "$2")" || { verdict "S3-$1" "plant failed" "-" "NOT RUN"; return 1; }
  python3 $TL/fork-delta.py --base $B --pre $PRE --tag $UP --merged "$tree" --moved $MOVED --ledger $LEDGER > $O/S3-$1.txt 2>&1
  echo "# tree $tree" >> $O/S3-picks.txt
}
listed_diff() { # listed lines that differ between the real run and a control run, summary lines dropped
  diff $O/S3.txt "$1" | grep -E '^[<>] ' | grep -vE '^[<>] (fork additions lost: |unexplained: )'
}
pick() { awk -F'\t' -v k="$1" '$1==k' $O/S3-picks.txt; }
if skip S3; then
  for c in b c d; do verdict S3-$c "skipped with S3 (RI_SKIP): the controls are read against the real run" "-" "NOT RUN"; done
elif [ -n "$(pick b)" ]; then
  IFS="$(printf '\t')" read -r _ q ln t <<EOF
$(pick b)
EOF
  plant_run b "del-line:$q:$ln"
  got="$(listed_diff $O/S3-b.txt | awk -F'\t' '{print $1 "|" $2 "|" $4 "|" $5}' | tr '\n' ';')"
  verdict S3-b "$got" "> fork additions lost|$q|1|$t;"
else verdict S3-b "no line to pick" "-" "NOT RUN"; fi
if skip S3; then :
elif [ -n "$(pick c)" ]; then
  IFS="$(printf '\t')" read -r _ q ln t <<EOF
$(pick c)
EOF
  plant_run c "del-line:$q:$ln"
  got="$(awk -F'\t' -v q="$q" -v t="$t" '$1=="fork additions lost" && $2==q && $5==t {print $4}' $O/S3-c.txt)"
  verdict S3-c "copies lost: $got" "copies lost: 1"
else verdict S3-c "no line to pick" "-" "NOT RUN"; fi
if skip S3; then :
elif [ -n "$(pick d)" ]; then
  IFS="$(printf '\t')" read -r _ q ln t <<EOF
$(pick d)
EOF
  plant_run d "put-line:$q:$ln:$t"
  tn="$(echo "$t" | awk '{$1=$1; print}')"
  got="$(listed_diff $O/S3-d.txt | awk -F'\t' '{print $1 "|" $2 "|" $4 "|" $5}' | tr '\n' ';')"
  verdict S3-d "$got" "> fork removals undone|$q|1|$tn;"
else verdict S3-d "no line to pick" "-" "NOT RUN"; fi
# (e): the brief's `comm` reads conflicts-real.txt with jj's annotations; the stripped paths are used here
comm -23 <(git --git-dir=$G diff --name-only $B $PRE | sort) $O/conflict-paths.txt > $O/S3-e-clean-merged.txt
awk -F'\t' 'NR==FNR{p[$1]=1; next} ($2 in p)' $O/S3-e-clean-merged.txt $O/S3.txt > $O/S3-e.txt
# read the way fork-delta.py reads the ledger (2026-11-23): a `line` row at the path or its moved path, or a `rule`
# row covering S3 whose path prefixes it. Each explained line is counted by the kind of row that explains it
python3 - "$O/S3-e.txt" "$LEDGER" "$MOVED" > $O/S3-e-unsettled.txt 2> $O/S3-e-kinds.txt <<'PY'
import re, sys
from collections import Counter
def norm(s): return " ".join(s.split())
def applies(c4, check):
    m = re.match(r"\s*checks:\s*([S0-9 ,]+)", c4 or "")
    return True if not m else check in re.findall(r"S\d+", m.group(1))
rows, rules = {}, []
for l in open(sys.argv[2]):
    c = l.rstrip("\n").split("\t")
    if len(c) < 7: continue
    if c[1] == "line":
        r = c[6]
        kind = "triage rows" if r == "triage" else "reapply hunk rows" if c[3].startswith("@@") else \
               "conductor rows" if r == "conductor" else "fixer rows"
        rows.setdefault((c[2], norm(c[3])), kind)
    elif c[1] == "rule" and applies(c[3], "S3"):
        rules.append(c[2])
moved = {}
for l in open(sys.argv[3]):
    if "\t" in l:
        o, n = l.rstrip("\n").split("\t")[:2]; moved[o] = n; moved[n] = o
k = Counter()
for l in open(sys.argv[1]):
    f = l.rstrip("\n").split("\t")
    t = norm(f[-1])
    kind = rows.get((f[1], t)) or rows.get((moved.get(f[1], ""), t))
    if kind is None and any(f[1].startswith(r) for r in rules):
        kind = "rule rows"
    if kind: k[kind] += 1
    else: print(l.rstrip("\n"))
print("  ".join(f"{x}: {k[x]}" for x in ("fixer rows", "conductor rows", "triage rows", "reapply hunk rows", "rule rows")), file=sys.stderr)
PY
n_e=$(wc -l < $O/S3-e.txt | tr -d ' '); n_u=$(wc -l < $O/S3-e-unsettled.txt | tr -d ' ')
verdict S3-e "listed: $n_e  explained: $((n_e - n_u)) ($(cat $O/S3-e-kinds.txt))  unexplained: $n_u" \
  "listed: $n_e  unexplained: 0" "$([ "$n_u" = 0 ] && echo PASS || echo FAIL)"

# ---------------------------------------------------------------- S4 caller sweep
python3 $TL/fork-caller-sweep.py --base $B --pre $PRE --merged $M --moved $MOVED --ledger $LEDGER > $O/S4.txt 2>$O/S4.err
got="$(lastline $O/S4.txt)"; [ -n "$got" ] || got="$(lastline $O/S4.err)"; case "$got" in *"  unexplained: 0") st=PASS ;; *) st=FAIL ;; esac
verdict S4 "$got" "missing files: 0  built differently: 0  lost callers: 0  left behind: 0  unexplained: 0 (non-zero counts pass when unexplained is 0)" "$st"
git --git-dir=$G show "${M}:cmux.xcodeproj/project.pbxproj" | grep -oE '^[[:space:]]+[0-9A-F]{24} /\* .* \*/ = \{' | awk '{print $1}' | sort | uniq -d > $O/S4-pbx-dup-ids.txt
# read against the ledger and the triage (2026-11-23): a lost caller with a ledger row is explained; of the rest,
# s4-triage.py's `common word` and `upstream's own use` are explained by their named rule, and `really lost` is not.
# Each category's names are listed in S4-explained.txt so a reader can judge the rule
if [ -f "$S4T" ]; then
PRE=$PRE python3 "$S4T" $M > $O/S4-triage.txt 2>&1
python3 - "$O/S4.txt" "$T/triage/${M:0:12}/s4/verdicts.tsv" > $O/S4-explained.txt <<'PY'
import sys
from collections import defaultdict
listed = sum(1 for l in open(sys.argv[1]) if l.startswith("lost callers\t"))
cats = defaultdict(list)
for l in open(sys.argv[2]):
    f = l.rstrip("\n").split("\t")
    if f[0] == "path" or len(f) < 5: continue
    cats[f[3]].append(f"{f[1]} ({f[0].rsplit('/', 1)[-1]}): {f[4][:120]}")
triaged = sum(len(v) for v in cats.values())
for c in ("really lost", "common word", "upstream's own use", "moved", "renamed"):
    print(f"## {c} ({len(cats.get(c, []))})")
    for x in sorted(cats.get(c, [])): print("  " + x)
print(f"lost callers: {listed}  ledger rows: {listed - triaged}  common word: {len(cats.get('common word', []))}"
      f"  upstream's own use: {len(cats.get('upstream' + chr(39) + 's own use', []))}"
      f"  moved: {len(cats.get('moved', []))}  renamed: {len(cats.get('renamed', []))}"
      f"  unexplained (really lost): {len(cats.get('really lost', []))}")
PY
got="$(lastline $O/S4-explained.txt)"; case "$got" in *"unexplained (really lost): 0") st=PASS ;; *) st=FAIL ;; esac
verdict S4-explained "$got" "unexplained (really lost): 0, each other name under a named rule (S4-explained.txt)" "$st"
else verdict S4-explained "no $S4T" "-" "NOT RUN"; fi
verdict S4-pbx-dup-ids "$(wc -l < $O/S4-pbx-dup-ids.txt | tr -d ' ')" "0"
verdict S4-lint-and-xcodebuild-list "needs \$W as a folder" "exit=0" "NOT RUN"

# ---------------------------------------------------------------- S7 localization keys, catalogs load
python3 $TL/l10n-keys.py $G $PRE $M > $O/S7-l10n.txt 2>&1
# read against the triage split (2026-11-23): a pair upstream deleted (key or locale gone at the pin) is explained
python3 $TL/l10n-explained.py $G $B $PRE $UP $M > $O/S7-l10n-explained.txt 2>&1
got="$(lastline $O/S7-l10n.txt) | $(lastline $O/S7-l10n-explained.txt)"
case "$(lastline $O/S7-l10n-explained.txt)" in "catalogs: $NCAT  lost: "*"  unexplained: 0") st=PASS ;; *) st=FAIL ;; esac
verdict S7-l10n "$got" "catalogs: $NCAT  lost: 0, or every lost pair upstream deleted (unexplained: 0)" "$st"
{ for f in Resources/Localizable.xcstrings $(git --git-dir=$G ls-tree --name-only $M web/messages/ | grep '\.json$'); do
    if git --git-dir=$G show "${M}:$f" | python3 -c 'import json,sys; json.load(sys.stdin)' 2>/dev/null; then echo "ok $f"; else echo "FAIL $f"; fi
  done; } > $O/S7-json-load.txt
nl="$(grep -c '^ok ' $O/S7-json-load.txt)"; nf="$(grep -c '^FAIL ' $O/S7-json-load.txt)"
if [ "$nl" -ge "$NCAT" ] && [ "$nf" = 0 ]; then st=PASS; else st=FAIL; fi
verdict S7-json-load "loaded: $nl  failed: $nf" "loaded: $NCAT or more  failed: 0" "$st"

# ---------------------------------------------------------------- S8 pruned text and marker set
pruned() { git --git-dir=$G grep -c "cmux-rbf: pruned upstream text" "$1" -- CLAUDE.md skills/ docs/ .claude/commands/ | awk -F: '{s+=$NF; n++} END{print s+0" markers in "n+0" files"}'; }
pruned $M > $O/S8-pruned.txt
PRUNED_PRE="$(pruned $PRE)"   # cm-142: 24 markers in 12 files
awk -F'\t' '$1 == "fork removals undone" && $2 ~ /^(CLAUDE\.md|skills\/|docs\/|\.claude\/commands\/)/' $O/S3.txt > $O/S8-removals-undone.txt
pat="$(grep -vE '^(# |#$|[[:space:]]*$)' "$MARKERS" | paste -sd'|' -)"
# an empty alternative (a blank-looking line) or an empty list would match every line of the tree
case "|$pat|" in *"||"*) echo "S8: an empty marker in $MARKERS" >&2; exit 2 ;; esac
git --git-dir=$G grep -E -e "$pat" $PRE -- . | cut -d: -f2- | sed -E 's/[[:space:]]+/ /g' | sed -f $T/moved-map.sed | sort -u > $O/S8-markers-pre.txt
git --git-dir=$G grep -E -e "$pat" $M -- . | cut -d: -f2- | sed -E 's/[[:space:]]+/ /g' | sort -u > $O/S8-markers-merged.txt
comm -23 $O/S8-markers-pre.txt $O/S8-markers-merged.txt > $O/S8-markers-lost.txt

# read against the ledger (2026-11-23): a lost marker or an undone line with a ledger row is explained, and a file's
# expected marker count is PRE's unless an S8 rule row writes its new count
python3 $TL/s8-explained.py $LEDGER $PRE $M $O/S8-markers-lost.txt $O/S8-removals-undone.txt --moved $MOVED > $O/S8-explained.txt 2>&1
pr="$(grep '^pruned: ' $O/S8-explained.txt)"; case "$pr" in *"  off: 0") st=PASS ;; *) st=FAIL ;; esac
verdict S8-pruned "$(lastline $O/S8-pruned.txt) | $pr" "PRE's $PRUNED_PRE, or each changed file's count written in an S8 rule row (off: 0)" "$st"
ul="$(grep '^lost: ' $O/S8-explained.txt)"; case "$ul" in *"  unexplained: 0") st=PASS ;; *) st=FAIL ;; esac
verdict S8-markers-lost "$(wc -l < $O/S8-markers-lost.txt | tr -d ' ') of $(wc -l < $O/S8-markers-pre.txt | tr -d ' ') pairs lost | $ul" "0 pairs lost, or a ledger row for each (unexplained: 0)" "$st"
uu="$(grep '^undone: ' $O/S8-explained.txt)"; case "$uu" in *"  unexplained: 0") st=PASS ;; *) st=FAIL ;; esac
verdict S8-removals-undone "$(wc -l < $O/S8-removals-undone.txt | tr -d ' ') lines | $uu" "0 lines, or a ledger row for each (unexplained: 0)" "$st"

# ---------------------------------------------------------------- S9 workflows
python3 $TL/workflow-triggers.py $UP > $O/S9-control-up.txt 2>&1
# the control: the tool sees upstream's own triggers (cm-142: 226 files, 140 automatic, 60 scheduled)
a="$(head -1 $O/S9-control-up.txt | sed -n 's/.*automatic trigger: \([0-9]*\).*/\1/p')"
if [ -n "$a" ] && [ "$a" -gt 0 ]; then st=PASS; else st=FAIL; fi
verdict S9-control-up "$(head -1 $O/S9-control-up.txt)" "rev $UP: with an automatic trigger: more than 0" "$st"
python3 $TL/workflow-triggers.py $M > $O/S9-triggers.txt 2>&1
n="$(head -1 $O/S9-triggers.txt | sed -n 's/.*workflow files: \([0-9]*\).*/\1/p')"; a="$(head -1 $O/S9-triggers.txt | sed -n 's/.*automatic trigger: \([0-9]*\).*/\1/p')"
if [ "$n" = "$NWF" ] && [ "$a" = 0 ]; then st=PASS; else st=FAIL; fi
verdict S9-triggers "$(head -1 $O/S9-triggers.txt)" "workflow files: $NWF  with an automatic trigger: 0" "$st"
AUD=""
if git --git-dir=$G cat-file -e "${M}:rbf/scripts/audit-workflows.py" 2>/dev/null; then
  AD="$(mktemp -d "${TMPDIR:-/tmp}/run-instruments.XXXXXX")"
  git --git-dir=$G archive $M rbf/scripts/audit-workflows.py rbf/scripts/lib/rbf_workflows.py | tar -x -C "$AD" && AUD="$AD/rbf/scripts/audit-workflows.py"
  echo "# audit from the rev" > $O/S9-audit.txt
elif [ -f $K/rbf/scripts/audit-workflows.py ]; then
  AUD=$K/rbf/scripts/audit-workflows.py; echo "# audit from \$K: the rev does not carry rbf/scripts/audit-workflows.py" > $O/S9-audit.txt
fi
if [ -n "$AUD" ]; then
  RBF_GIT_DIR=$G python3 "$AUD" $M >> $O/S9-audit.txt 2>&1; echo "exit=$?" >> $O/S9-audit.txt
  line="$(sed -n 2p $O/S9-audit.txt)"
  n="$(echo "$line" | sed -n 's/.*workflow files: \([0-9]*\).*/\1/p')"; a="$(echo "$line" | sed -n 's/.*automatic trigger: \([0-9]*\).*/\1/p')"
  if [ "$n" = "$NWF" ] && [ "$a" = 0 ]; then st=PASS; else st=FAIL; fi
  verdict S9-audit "$line" "workflow files: $NWF  with an automatic trigger: 0" "$st"
  [ -n "${AD:-}" ] && command rm -rf "${AD:?}"
else verdict S9-audit "no audit-workflows.py on the rev or in \$K" "-" "NOT RUN"; fi
verdict S9-actions-off "needs gh api (network)" "false" "NOT RUN"

# ---------------------------------------------------------------- S10 relay
RS=Packages/macOS/CmuxRemoteWorkspace/Sources/CmuxRemoteWorkspace/Relay/RemoteRelayRoutingSchema.swift
RP=Packages/macOS/CmuxRemoteWorkspace/Sources/CmuxRemoteWorkspace/Relay/RemoteRelayCommandPolicy.swift
python3 $TL/relay-allowlist.py <(git --git-dir=$G show "${M}:$RS") <(git --git-dir=$G show "${UP}:$RS") > $O/S10-allowlist.txt 2>&1
got="$(lastline $O/S10-allowlist.txt)"; case "$got" in "only in merged: 0  only in pin: "*"  params only in merged: 0  "*) st=PASS ;; *) st=FAIL ;; esac
verdict S10-allowlist "$got" "only in merged: 0 (and params only in merged: 0)" "$st"
KEYAWK='/static let [A-Za-z]*ID(Array)?Keys/{name=$4; sub(/:$/,"",name); f=1} f{s=$0; while (match(s, /"[a-z_]+"/)) {print name, substr(s, RSTART+1, RLENGTH-2); s=substr(s, RSTART+RLENGTH)}} f && /\]/{f=0}'
git --git-dir=$G show "${PRE}:$RP" | awk "$KEYAWK" | sort > $O/S10-keys-pre.txt
git --git-dir=$G show "${M}:$RP" | awk "$KEYAWK" | sort > $O/S10-keys-merged.txt
comm -23 $O/S10-keys-pre.txt $O/S10-keys-merged.txt > $O/S10-keys-lost.txt
verdict S10-keys "keys on pre: $(wc -l < $O/S10-keys-pre.txt | tr -d ' ')  lost: $(wc -l < $O/S10-keys-lost.txt | tr -d ' ')" \
  "keys on pre: $(wc -l < $O/S10-keys-pre.txt | tr -d ' ')  lost: 0"

# ---------------------------------------------------------------- S12 chords and defaults
SC=Packages/macOS/CmuxSettings/Sources/CmuxSettings/Values/ShortcutAction+Defaults.swift
git --git-dir=$G show "${PRE}:$SC" > $O/S12-pre.swift; git --git-dir=$G show "${M}:$SC" > $O/S12-merged.swift
python3 $TL/default-chords.py $O/S12-pre.swift > $O/S12-chords-control.txt 2>$O/S12-chords-control.err
python3 $TL/default-chords.py $O/S12-merged.swift > $O/S12-chords-merge.txt 2>$O/S12-chords-merge.err
diff $O/S12-chords-control.txt $O/S12-chords-merge.txt > $O/S12-chords.diff
verdict S12-chords "diff lines: $(grep -c '^[<>]' $O/S12-chords.diff)" "diff lines: 0"
fl() { git --git-dir=$G grep -h -A1 '// FLAG(key:' "$1" -- Sources Packages | awk '/FLAG\(key:/{k=$0; sub(/.*key: /,"",k); sub(/,.*/,"",k); getline; d=$0; sub(/.*defaultWhenUnavailable: /,"",d); sub(/\).*/,"",d); print k, d}' | sort; }
sd() { git --git-dir=$G grep -h -A1 'id: "' "$1" -- Packages/macOS/CmuxSettings/Sources | awk '/id: "/{k=$0; sub(/.*id: "/,"",k); sub(/".*/,"",k); getline; if ($0 ~ /defaultValue:/) {v=$0; sub(/.*defaultValue: */,"",v); print k, v}}' | sort; }
diff <(fl $PRE) <(fl $M) > $O/S12-flags.diff; diff <(sd $PRE) <(sd $M) > $O/S12-settings.diff
# read against the ledger (2026-11-23): a changed default is explained by the S12 rule row when merged = pin for its
# key (rechecked here, every run), or by a ledger line row of its own
python3 $TL/s12-explained.py $LEDGER $PRE $M $UP > $O/S12-explained.txt 2>&1
for part in flags settings; do
  got="$(grep "^$part: " $O/S12-explained.txt)"; case "$got" in *"  unexplained: 0") st=PASS ;; *) st=FAIL ;; esac
  verdict S12-$part "$(grep -c '^[<>]' $O/S12-$part.diff) changed lines | $got" "unexplained: 0 (upstream's default taken, merged = pin, or a fork row)" "$st"
done

# ---------------------------------------------------------------- S14 upstream-delta
python3 $TL/upstream-delta.py --base $B --tag $B --pre $PRE --merged $PRE > $O/S14-a.txt 2>&1
verdict S14-a "$(lastline $O/S14-a.txt)" "upstream additions not taken: 0  upstream removals not taken: 0"
if skip S14; then : > $O/S14.txt; verdict S14 "skipped (RI_SKIP)" "unexplained: 0" "NOT RUN"; else
python3 $TL/upstream-delta.py --base $B --tag $UP --pre $PRE --merged $M --moved $MOVED --ledger $LEDGER > $O/S14.txt 2>&1
verdict S14 "$(lastline $O/S14.txt)" "unexplained: 0"; fi
if skip S14; then verdict S14-fixes "skipped with S14 (RI_SKIP)" "-" "NOT RUN"; else
verdict S14-fixes "$(grep -c '^fix .* taken$' $O/S14.txt) taken  $(grep -c '^fix .* not taken' $O/S14.txt) not taken" \
  "$(grep -c '^fix ' $O/S14.txt) taken  0 not taken" "$(grep -q '^fix .* not taken' $O/S14.txt && echo CHECK || echo PASS)"; fi

# ---------------------------------------------------------------- S18 ghostty and Bonsplit
if [ -n "$X" ]; then
  { for c in "$GUP" "$GF"; do git -C $GW merge-base --is-ancestor $c "$X"; echo "$c in X: $?"; done; } > $O/S18-ghostty.txt 2>&1
  verdict S18-ghostty "$(awk '{print $NF}' $O/S18-ghostty.txt | tr '\n' ' ')" "0 0 "
else verdict S18-ghostty "no refs/heads/$GBR in \$GW" "0 0" "NOT RUN"; fi
P="$(git --git-dir=$G ls-tree $M ghostty | awk '{print $3}')"
if [ -z "$GW" ]; then verdict S18-pointer "no SYNC_GHOSTTY_WT (pointer on MERGED: $P)" "0 0" "NOT RUN"; else
{ echo "pointer on MERGED: $P"; for c in "$GUP" "$GF"; do git -C $GW merge-base --is-ancestor $c "$P"; echo "$c in pointer: $?"; done; } > $O/S18-pointer.txt 2>&1
# Scenario 18 (cm-142's 16_verification.md:375-379): "Before the pointer moves, $MERGED records 1cb1aaa67 [here $GF,
# the fork's pre-sync ghostty] by design. The pointer check is a precondition of opening the PR to `main`: the PR is
# not opened until it prints `0` twice." So while the merge still records $GF the check is PENDING, not FAIL
gotp="$(grep 'in pointer' $O/S18-pointer.txt | awk '{print $NF}' | tr '\n' ' ')"
# PENDING only while the pointer still has to move: when $GF already holds upstream's ghostty (both checks 0), it is
# the right pointer, whether or not the fork added commits of its own (the cold review's re-check, 2026-11-29)
case "$P" in "$GF") if [ "$gotp" != "0 0 " ]; then verdict S18-pointer "$gotp(pointer $P: not moved yet)" "0 0 before the PR to main" "PENDING"
                    else verdict S18-pointer "$gotp" "0 0 "; fi ;;
  *) verdict S18-pointer "$gotp" "0 0 " ;; esac; fi
verdict S18-zig "zig build test runs in \$GW" "no failed test" "NOT RUN"
python3 $TL/fork-delta.py --base "${BS0}:" --pre "${PRE}:Packages/macOS/Bonsplit" --tag "${BSUP}:" --merged "${M}:Packages/macOS/Bonsplit" --scope bonsplit --ledger $LEDGER > $O/S18-bonsplit.txt 2>&1
verdict S18-bonsplit "$(lastline $O/S18-bonsplit.txt)" "unexplained: 0"

# ---------------------------------------------------------------- S19 ledger
# This script's own lists, the four step 10 writes, then the lists this sync's own scenarios wrote, one name per line
# in $T/s19-lists.txt (`<name>` reads $T/<name>.txt; cm-142's were s33-incoming … s52-lower)
if [ -f $T/s19-lists.txt ]; then
  L="$O/S3.txt $O/S14.txt $O/S18-bonsplit.txt $O/S8-markers-lost.txt"
  for f in s43-doubled s43-ghostty-doubled s44-readded s44-ghostty-readded $(grep -vE '^(#|[[:space:]]*$)' $T/s19-lists.txt); do
    f="${f##*/}"; L="$L $T/${f%.txt}.txt"   # a name, `s33-incoming`; a `.txt` or a folder in front is dropped
  done
  python3 $TL/ledger-audit.py $LEDGER --paths $T/conflicts-real.txt --listed $L --pre $PRE --moved $MOVED > $O/S19.txt 2>&1
  n="$(wc -l < $T/conflicts-real.txt | tr -d ' ')"
  got="$(lastline $O/S19.txt)"; m="$(echo "$got" | sed -n 's/.*line rows: [0-9]* of \([0-9]*\).*/\1/p')"; r="$(echo "$got" | sed -n 's/.*rule rows: \([0-9]*\).*/\1/p')"
  verdict S19 "$got" "path rows: $n of $n  line rows: $m of $m  rule rows: $r  open: 0  unchecked: 0  self-checked: 0"
  verdict S19-both-changed "$(grep '^both-changed-behaviour rows' $O/S19.txt)" "each row read by a person" CHECK
else
  verdict S19 "no \$T/s19-lists.txt: the sync's own lists are unnamed" "the file, one list name per line (empty if none)" "NOT RUN"
fi

# ---------------------------------------------------------------- S24 roster
python3 $TL/feature-test-roster.py --base $B --fork $PRE > $O/S24-roster.tsv 2>$O/S24-roster.err
RES="${RI_RESULTS:-$T/tests/merge}"; PKG="${RI_PKG:-$T/packages/merge}"
# $PKG/suites is run-package-suites.sh's; $PKG/moved held cm-142's runs of the suites upstream moved, read when it exists
PKGD="$PKG/suites"; [ -d "$PKG/moved" ] && PKGD="$PKGD $PKG/moved"
python3 $TL/roster-check.py $O/S24-roster.tsv --merged $M --moved $MOVED --path-rows $LEDGER --pre $PRE --results $RES $PKGD \
  --control $T/tests/control $T/packages/control/suites > $O/S24.txt 2>$O/S24.err
verdict S24 "$(lastline $O/S24.txt)" "missing files: 0  missing classes: 0  shrunk classes: 0  not run: 0  merge only: 0"

pass=$(grep -c "	PASS	" "$S"); fail=$(grep -c "	FAIL	" "$S"); chk=$(grep -c "	CHECK	" "$S"); nr=$(grep -c "	NOT RUN	" "$S"); pend=$(grep -c "	PENDING	" "$S")
echo "checks: $((pass + fail + chk + nr + pend))  PASS: $pass  FAIL: $fail  CHECK: $chk  PENDING: $pend  NOT RUN: $nr" >> "$S"
cat "$S"
[ "$fail" -eq 0 ]
