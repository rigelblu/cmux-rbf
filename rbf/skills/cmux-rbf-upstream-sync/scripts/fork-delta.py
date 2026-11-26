#!/usr/bin/env python3
"""fork-delta.py --base B --pre P --tag T (--merged M | --merged-dir DIR) [--moved TSV] [--ledger TSV]

Scenario 3 of cm-142's brief: does the fork's own change survive the sync? Per file it compares the fork's change
before the sync, diff(B -> P), with the fork's change after it, diff(T -> M). Each side is two counted multisets of
whitespace-normalized, non-blank lines: added and removed. A file is matched at the same path, or, for a path in
--moved (old<TAB>new), the before side at the old path against the after side at the new path.

Prints one line per listed line, `<list><TAB><path><TAB><features><TAB><count><TAB><text>`, list being one of
  fork additions lost      a line the fork added, with fewer copies after than before (count = copies lost)
  fork removals undone     a line the fork removed, removed fewer times after
  invented additions       a line added after beyond what the fork added before
  invented removals        a line removed after beyond what the fork removed before
then `fork additions lost: a  fork removals undone: b  invented additions: c  invented removals: d` and
`unexplained: n` — listed lines with no ledger `line` row of the same path and text, and no `rule` row whose path
is a prefix of the listed path. --merged-dir reads the merged tree from a folder (written as a git tree object
through a temporary index; the objects are unreferenced).
"""
import argparse, os, re, subprocess, sys, tempfile
from collections import Counter, defaultdict

G = os.environ.get("SYNC_GIT_DIR") or sys.exit('set SYNC_GIT_DIR: export SYNC_GIT_DIR="$(jj --ignore-working-copy git root)"')


def git(*a, env=None):
    r = subprocess.run(["git", f"--git-dir={G}", *a], capture_output=True, env=env)
    if r.returncode:
        sys.exit(f"git {' '.join(a)}: {r.stderr.decode(errors='replace')}")
    return r.stdout.decode("utf-8", "replace")


def norm(s):
    return " ".join(s.split())


def rule_applies(col4, check):
    """A `rule` row whose `line or hunk` starts `checks: S3 S14 …` covers only those checks; one without it covers
    every check. So the Bonsplit rule (checks: S3 S14) leaves S18's own Bonsplit run alone (2026-11-23)."""
    m = re.match(r"\s*checks:\s*([S0-9 ,]+)", col4 or "")
    return True if not m else check in re.findall(r"S\d+", m.group(1))


def diff_sets(a, b):
    """{path: (added Counter, removed Counter)} for git diff a..b, no renames, zero context."""
    out = git("-c", "core.quotePath=false", "diff", "--no-renames", "--no-ext-diff", "-U0", "--ignore-submodules=all", a, b)
    res = defaultdict(lambda: (Counter(), Counter()))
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


def tree_of_dir(d):
    with tempfile.TemporaryDirectory() as td:
        env = dict(os.environ, GIT_INDEX_FILE=os.path.join(td, "index"))
        subprocess.run(["git", f"--git-dir={G}", f"--work-tree={d}", "add", "-A", "--", "."], check=True, env=env,
                       capture_output=True)
        return subprocess.run(["git", f"--git-dir={G}", "write-tree"], check=True, env=env,
                              capture_output=True, text=True).stdout.strip()


def features(base, pre, path, cache={}):
    if path not in cache:
        if ":" in base or ":" in pre:  # tree-ish sides (--scope bonsplit): read the fork's history from its commits
            base, pre = os.environ.get("BASE") or sys.exit("set BASE: the last sync point"), pre.split(":")[0]
        out = git("log", "--format=%s", f"{base}..{pre}", "--", path)
        tags = sorted(set(re.findall(r"#(cm-\d+(?:\.\d+)*)", out)))
        cache[path] = ",".join(tags) or "untagged"
    return cache[path]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--base", required=True); ap.add_argument("--pre", required=True)
    ap.add_argument("--tag", required=True); ap.add_argument("--merged"); ap.add_argument("--merged-dir")
    ap.add_argument("--moved"); ap.add_argument("--ledger")
    ap.add_argument("--scope", help="bonsplit: the four sides are tree-ish Bonsplit roots; paths are shown and "
                    "matched against the ledger under Packages/macOS/Bonsplit/")
    a = ap.parse_args()
    prefix = "Packages/macOS/Bonsplit/" if a.scope == "bonsplit" else ""
    if a.scope not in (None, "bonsplit"):
        sys.exit(f"unknown --scope {a.scope}")
    merged = a.merged or tree_of_dir(a.merged_dir)
    moved = {}
    if a.moved:
        for l in open(a.moved):
            if "\t" in l:
                o, n = l.rstrip("\n").split("\t")[:2]
                moved[o] = n
    before = diff_sets(a.base, a.pre)
    after = diff_sets(a.tag, merged)
    line_rows, rule_prefixes = defaultdict(set), []
    if a.ledger and os.path.exists(a.ledger):
        for l in open(a.ledger):
            c = l.rstrip("\n").split("\t")
            if len(c) >= 4 and c[1] == "line":
                line_rows[c[2]].add(norm(c[3]))
            elif len(c) >= 3 and c[1] == "rule" and rule_applies(c[3] if len(c) > 3 else "", "S18" if a.scope == "bonsplit" else "S3"):
                rule_prefixes.append(c[2])
    listed = []
    paths = set(before) | set(after)
    done_after = set()
    for p in sorted(paths):
        if p in moved and p in before:
            q = moved[p]
            b_add, b_rem = before[p]
            a_add, a_rem = after.get(q, (Counter(), Counter()))
            done_after.add(q)
            shown = q
        elif p in done_after:
            continue
        else:
            b_add, b_rem = before.get(p, (Counter(), Counter()))
            a_add, a_rem = after.get(p, (Counter(), Counter()))
            shown = p
        for t, n in b_add.items():
            if a_add[t] < n:
                listed.append(("fork additions lost", shown, p, n - a_add[t], t))
        for t, n in b_rem.items():
            if a_rem[t] < n:
                listed.append(("fork removals undone", shown, p, n - a_rem[t], t))
        for t, n in a_add.items():
            if n > b_add[t]:
                listed.append(("invented additions", shown, p, n - b_add[t], t))
        for t, n in a_rem.items():
            if n > b_rem[t]:
                listed.append(("invented removals", shown, p, n - b_rem[t], t))
    counts = Counter()
    unexplained = 0
    listed = [(k, prefix + sh, prefix + o, n, t) for (k, sh, o, n, t) in listed]
    for kind, shown, orig, n, t in listed:
        counts[kind] += n
        ok = t in line_rows.get(shown, ()) or t in line_rows.get(orig, ()) or \
            any(shown.startswith(px) for px in rule_prefixes if px)
        if not ok:
            unexplained += 1
        print(f"{kind}\t{shown}\t{features(a.base, a.pre, orig)}\t{n}\t{t}")
    print(f"fork additions lost: {counts['fork additions lost']}  fork removals undone: {counts['fork removals undone']}"
          f"  invented additions: {counts['invented additions']}  invented removals: {counts['invented removals']}")
    print(f"unexplained: {unexplained}")


if __name__ == "__main__":
    main()
