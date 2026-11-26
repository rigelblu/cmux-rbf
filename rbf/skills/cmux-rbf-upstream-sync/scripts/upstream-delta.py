#!/usr/bin/env python3
"""upstream-delta.py --base B --tag T --pre P --merged M [--moved TSV] [--ledger TSV] [--conflicts F]

Scenario 14 of cm-142's brief: did upstream's change arrive? Run as
  (a) python3 $SYNC_TOOLS/upstream-delta.py --base b685a275c2e4 --tag b685a275c2e4 --pre $PRE --merged $PRE | tail -1
  real python3 $SYNC_TOOLS/upstream-delta.py --base b685a275c2e4 --tag $UP --pre $PRE --merged ${MERGED:?} \
         --moved $T/moved-map.tsv --ledger $T/resolution-ledger.tsv > $T/s14-upstream-delta.txt

The rule it implements, 13_design-technical-system.md:79-81:
  "Upstream-delta comparison — does upstream's change arrive? Per file both sides changed (`comm -12` of
  `git --git-dir=$G diff --name-only --no-renames b685a275c2e4 $PRE` and `git --git-dir=$G diff --name-only
  --no-renames b685a275c2e4 $UP`, both sorted: 484 paths on 2026-11-22), it compares upstream's change,
  `diff(b685a275c2e4 → $UP)`, with what the merge took, `diff($PRE → $MERGED)`. It prints two lists: upstream
  additions not taken and upstream removals not taken. For each named fix it prints `taken` or `not taken`, per file
  the fix changed" ... "every entry of "upstream additions not taken" in a conflicted file has a ledger row naming
  the fork Decision that won."
And 16_verification.md:236-242 (Scenario 14): control (a) prints `upstream additions not taken: 0  upstream removals
not taken: 0`; on the merge each named fix prints `taken` for every file it changed, or `not taken` with a ledger
row; "The last line reads `unexplained: 0`".

What it prints:
  one line per listed line, `<list><TAB><path><TAB><conflicted|clean><TAB><count><TAB><text>`, list being
    upstream additions not taken   a line upstream added, added fewer times by the merge (count = copies short)
    upstream removals not taken    a line upstream removed, removed fewer times by the merge
  then one line per (named fix, file): `fix <pr> <sha> <path> taken|not taken|gone at the pin`
  then `upstream additions not taken: a  upstream removals not taken: b`
  then, only with --ledger, `unexplained: n`. So control (a)'s `tail -1` reads the counts and the real run's
  `tail -1` reads `unexplained:` (the two tail -1 expectations in Scenario 14).

Lines are whitespace-normalized and blank lines dropped, as fork-delta.py does. Each side is two counted multisets:
added and removed. A path in --moved (old<TAB>new, fork-modified files upstream moved) is compared as
diff(B:old -> T:new) against diff(P:old -> M:new).

A named fix's file is `taken` when every line the fix added is held in the merged file at least
min(copies the fix added, copies the pin holds) times, and every line the fix removed is held in the merged file no
more than (copies the pin holds + copies the fork added since the fork point) times. A file the pin no longer has
(at its path or its moved path) prints `gone at the pin` and is not counted.

Fail-closed choices where the brief is silent (CONTROLS.md lists them):
  - `unexplained` counts entries of BOTH lists, in any file, that have no ledger `line` row with the same path (or
    moved path) whose `line or hunk` column, whitespace-normalized, equals the listed text and whose
    `where its intent now lives, or why it went` column is not empty; a `rule` row whose path is a prefix of the
    listed path also settles it. A `not taken` named-fix file needs a `line` row with that path whose `line or hunk`
    column is `fix <sha>` (the short sha printed), else it is unexplained too.
  - `conflicted` is read from --conflicts (default $T/conflicts-real.txt, jj's `resolve --list` lines); with no
    such file every path reads `conflicted`, so no entry is let off as clean.
"""
import argparse, os, re, subprocess, sys
from collections import Counter, defaultdict

G = os.environ.get("SYNC_GIT_DIR") or sys.exit('set SYNC_GIT_DIR: export SYNC_GIT_DIR="$(jj --ignore-working-copy git root)"')
T = os.environ.get("SYNC_T") or sys.exit("set SYNC_T to this sync's work folder")
FIXES = [("#14784", "ea5a166672"), ("#17454", "17c8d80ce8"), ("#17456", "9ec42ce0ef"), ("#17475", "6e53566f17"),
         ("#17521", "7c0d874394"), ("#17216", "1943a526e2"), ("#17258", "c2715faa02"), ("#17308", "086893aa15")]


def git(*a, inp=None, ok_fail=False):
    r = subprocess.run(["git", f"--git-dir={G}", *a], capture_output=True, input=inp,
                       env=dict(os.environ, GIT_LITERAL_PATHSPECS="1"))
    if r.returncode and not ok_fail:
        sys.exit(f"git {' '.join(a[:6])}: {r.stderr.decode(errors='replace')}")
    return r.stdout.decode("utf-8", "replace") if not r.returncode else None


def norm(s):
    return " ".join(s.split())


def rule_applies(col4, check):
    """A `rule` row whose `line or hunk` starts `checks: S3 S14 …` covers only those checks; one without it covers
    every check. So the Bonsplit rule (checks: S3 S14) leaves S18's own Bonsplit run alone (2026-11-23)."""
    m = re.match(r"\s*checks:\s*([S0-9 ,]+)", col4 or "")
    return True if not m else check in re.findall(r"S\d+", m.group(1))


def parse_diff(out, res):
    path = None
    for line in out.split("\n"):
        if line.startswith("diff --git "):
            path = None
        elif line.startswith("+++ "):
            p = line[4:]
            if p != "/dev/null":
                path = p[2:] if p.startswith("b/") else p
        elif line.startswith("--- "):
            p = line[4:]
            if p != "/dev/null":
                path = p[2:] if p.startswith("a/") else p
        elif line.startswith("Binary files"):
            path = None
        elif path and line.startswith("+") and not line.startswith("+++"):
            t = norm(line[1:])
            if t:
                res[path][0][t] += 1
        elif path and line.startswith("-") and not line.startswith("---"):
            t = norm(line[1:])
            if t:
                res[path][1][t] += 1
    return res


DIFF = ["-c", "core.quotePath=false", "diff", "--no-renames", "--no-ext-diff", "-U0", "--ignore-submodules=all"]


def diff_sets(a, b, paths):
    res = defaultdict(lambda: (Counter(), Counter()))
    if not paths:
        return res
    out = git(*DIFF, a, b, "--", *paths)
    return parse_diff(out, res)


def blob_diff(a, pa, b, pb):
    """(added, removed) Counters for a:pa -> b:pb; a missing side reads as empty."""
    ea = git("cat-file", "-e", f"{a}:{pa}", ok_fail=True) is not None
    eb = git("cat-file", "-e", f"{b}:{pb}", ok_fail=True) is not None
    if not ea and not eb:
        return Counter(), Counter()
    if ea and eb:
        out = git(*DIFF, f"{a}:{pa}", f"{b}:{pb}")
    else:
        text = blob(b, pb) if eb else blob(a, pa)
        sign = "+" if eb else "-"
        out = "+++ b/x\n" + "\n".join(sign + l for l in (text or "").split("\n"))
    res = parse_diff(out, defaultdict(lambda: (Counter(), Counter())))
    add, rem = Counter(), Counter()
    for v in res.values():
        add.update(v[0]); rem.update(v[1])
    return add, rem


def blob(rev, path):
    return git("show", f"{rev}:{path}", ok_fail=True)


def lines_of(rev, path):
    t = blob(rev, path)
    c = Counter()
    if t is None:
        return None
    for l in t.split("\n"):
        n = norm(l)
        if n:
            c[n] += 1
    return c


def names(a, b):
    return set(git("-c", "core.quotePath=false", "diff", "--name-only", "--no-renames", "--ignore-submodules=all",
                   a, b).split("\n")) - {""}


def conflicted_paths(path):
    if not path or not os.path.exists(path):
        return None
    out = set()
    for l in open(path):
        l = l.rstrip("\n")
        m = re.match(r"^(.*?)\s+\d+-sided conflict", l)
        p = (m.group(1) if m else l).strip()
        if p:
            out.add(p)
    return out


def main():
    ap = argparse.ArgumentParser()
    for k in ("base", "tag", "pre", "merged"):
        ap.add_argument("--" + k, required=True)
    ap.add_argument("--moved"); ap.add_argument("--ledger")
    ap.add_argument("--conflicts", default=os.path.join(T, "conflicts-real.txt"))
    a = ap.parse_args()
    moved = {}
    if a.moved:
        for l in open(a.moved):
            if "\t" in l:
                o, n = l.rstrip("\n").split("\t")[:2]
                moved[o] = n
    both = sorted(names(a.base, a.pre) & names(a.base, a.tag))
    plain = [p for p in both if p not in moved]
    up = diff_sets(a.base, a.tag, plain)
    took = diff_sets(a.pre, a.merged, plain)
    sides = {}
    for p in plain:
        sides[p] = (p, up[p], took[p])
    for p in both:
        if p in moved:
            q = moved[p]
            sides[p] = (q, blob_diff(a.base, p, a.tag, q), blob_diff(a.pre, p, a.merged, q))
    conf = conflicted_paths(a.conflicts)
    listed = []
    for p in both:
        shown, (u_add, u_rem), (m_add, m_rem) = sides[p]
        for t, n in u_add.items():
            if m_add[t] < n:
                listed.append(("upstream additions not taken", shown, p, n - m_add[t], t))
        for t, n in u_rem.items():
            if m_rem[t] < n:
                listed.append(("upstream removals not taken", shown, p, n - m_rem[t], t))
    line_rows, rule_prefixes = defaultdict(set), []
    if a.ledger and os.path.exists(a.ledger):
        for l in open(a.ledger):
            c = l.rstrip("\n").split("\t")
            if len(c) >= 4 and c[1] == "line" and len(c) >= 9 and c[8].strip():
                line_rows[c[2]].add(norm(c[3]))
            elif len(c) >= 3 and c[1] == "rule" and c[2] and rule_applies(c[3] if len(c) > 3 else "", "S14"):
                rule_prefixes.append(c[2])
    elif a.ledger:
        print(f"warning: no ledger at {a.ledger}; every entry is unexplained", file=sys.stderr)

    def settled(shown, orig, text):
        return text in line_rows.get(shown, ()) or text in line_rows.get(orig, ()) or \
            any(shown.startswith(px) for px in rule_prefixes)

    counts, unexplained = Counter(), 0
    for kind, shown, orig, n, t in listed:
        counts[kind] += n
        where = "conflicted" if conf is None or shown in conf or orig in conf else "clean"
        if not settled(shown, orig, t):
            unexplained += 1
        print(f"{kind}\t{shown}\t{where}\t{n}\t{t}")
    # named fixes
    fork_added = {}
    for pr, sha in FIXES:
        if git("cat-file", "-e", f"{sha}^{{commit}}", ok_fail=True) is None:
            print(f"fix {pr} {sha} (commit not found) not taken")
            unexplained += 1
            continue
        files = git("-c", "core.quotePath=false", "diff-tree", "--no-commit-id", "--name-only", "-r",
                    "--no-renames", f"{sha}^", sha).split("\n")
        for f in [x for x in files if x]:
            add, rem = blob_diff(f"{sha}^", f, sha, f)
            q = moved.get(f, f)
            t_lines = lines_of(a.tag, q)
            if t_lines is None:
                print(f"fix {pr} {sha} {q} gone at the pin")
                continue
            m_lines = lines_of(a.merged, q) or Counter()
            if q not in fork_added:
                b_lines = lines_of(a.base, f) or Counter()
                p_lines = lines_of(a.pre, f) or Counter()
                fork_added[q] = Counter({t: p_lines[t] - b_lines[t] for t in p_lines if p_lines[t] > b_lines[t]})
            short = 0
            for t, n in add.items():
                net = n - rem[t]
                if net > 0 and m_lines[t] < min(net, t_lines[t]):
                    short += 1
            for t, n in rem.items():
                net = n - add[t]
                if net > 0 and m_lines[t] > t_lines[t] + fork_added[q][t]:
                    short += 1
            if short:
                print(f"fix {pr} {sha} {q} not taken ({short} lines)")
                if not (f"fix {sha}" in line_rows.get(q, ()) or any(q.startswith(px) for px in rule_prefixes)):
                    unexplained += 1
            else:
                print(f"fix {pr} {sha} {q} taken")
    print(f"upstream additions not taken: {counts['upstream additions not taken']}"
          f"  upstream removals not taken: {counts['upstream removals not taken']}")
    if a.ledger:
        print(f"unexplained: {unexplained}")


if __name__ == "__main__":
    main()
