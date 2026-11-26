#!/usr/bin/env python3
"""s8-explained.py <ledger> <pre> <merged> <markers-lost.txt> <removals-undone.txt> [--moved TSV] [--git-dir G]

Scenario 8 read against the ledger (the conductor's ask, 2026-11-23), as S7 is read against the triage split.
Brief, 16_verification.md:166-178: "`24 markers in 12 files`. Scenario 3's "fork removals undone" list holds no line
in a file under `CLAUDE.md`, `skills/`, `docs/` or `.claude/commands/`. `$T/s8-markers-lost.txt` has 0 lines, or each
line in it has a ledger row."

Three parts, each with its own last-but-one line, then a last line that sums them:
  pruned    the `cmux-rbf: pruned upstream text` markers per file under CLAUDE.md, skills/, docs/, .claude/commands/
            on <merged>, against the expected count: <pre>'s count for each file, except where a ledger `rule` row for
            that path says `checks: S8 — pruned markers: <n> …`, which sets that file's expected count to n. A file
            whose count differs from its expected count is listed `off`. So a new prune is a written rule row, never a
            silent re-baseline
  lost      each line of <markers-lost.txt> (`path:marker line`) is explained by a ledger `line` row with that path
            (or its --moved old/new path) and that text, whitespace-normalized, or by a `rule` row covering S8 whose
            path prefixes it
  undone    each line of <removals-undone.txt> (fork-delta's rows under the pruned paths) is explained the same way,
            by a `line` row of its path and text
Prints each unexplained line as `<part><TAB><path><TAB><text>`, then
`pruned: <n> markers in <f> files  expected: <n'> in <f'>  off: <k>`,
`lost: <l>  explained: <e>  unexplained: <u>`, `undone: <l>  explained: <e>  unexplained: <u>`, and the last line
`S8 unexplained: <off + u + u>`. Exit 0 only when that is 0.
"""
import argparse, os, re, subprocess, sys
from collections import Counter, defaultdict

MARK = "cmux-rbf: pruned upstream text"
SCOPE = ["CLAUDE.md", "skills/", "docs/", ".claude/commands/"]


def norm(s):
    return " ".join(s.split())


def rule_applies(col4, check):
    m = re.match(r"\s*checks:\s*([S0-9 ,]+)", col4 or "")
    return True if not m else check in re.findall(r"S\d+", m.group(1))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("ledger"); ap.add_argument("pre"); ap.add_argument("merged")
    ap.add_argument("lost"); ap.add_argument("undone"); ap.add_argument("--moved")
    ap.add_argument("--git-dir", default=os.environ.get("SYNC_GIT_DIR"))
    a = ap.parse_args()
    G = a.git_dir

    def counts(rev):
        out = subprocess.run(["git", f"--git-dir={G}", "grep", "-c", MARK, rev, "--", *SCOPE],
                             capture_output=True, text=True).stdout
        c = Counter()
        for l in out.split("\n"):
            if l:
                _, p, n = l.rsplit(":", 2) if l.count(":") >= 2 else ("", *l.split(":"))
                c[p] += int(n)
        return c

    rows, rules, expect = defaultdict(set), [], {}
    for l in open(a.ledger):
        c = l.rstrip("\n").split("\t")
        if len(c) < 4:
            continue
        if c[1] == "line":
            rows[c[2]].add(norm(c[3]))
        elif c[1] == "rule":
            m = re.match(r"\s*checks:\s*S8\b.*?pruned markers:\s*(\d+)", c[3])
            if m:
                expect[c[2]] = int(m.group(1))
            elif rule_applies(c[3], "S8"):
                rules.append(c[2])
    moved = {}
    if a.moved:
        for l in open(a.moved):
            if "\t" in l:
                o, n = l.rstrip("\n").split("\t")[:2]
                moved[o] = n; moved[n] = o
    unexplained = 0
    pre_c, m_c = counts(a.pre), counts(a.merged)
    exp = dict(pre_c); exp.update(expect)
    off = 0
    for p in sorted(set(exp) | set(m_c)):
        if exp.get(p, 0) != m_c.get(p, 0):
            off += 1
            print(f"pruned\t{p}\texpected {exp.get(p, 0)}, merged {m_c.get(p, 0)}"
                  + ("" if p in expect else " (no S8 rule row for this file)"))
    ef = sum(1 for p, n in exp.items() if n > 0)
    print(f"pruned: {sum(m_c.values())} markers in {sum(1 for n in m_c.values() if n)} files  "
          f"expected: {sum(exp.values())} in {ef}  off: {off}")

    def explained(p, t):
        return t in rows.get(p, ()) or t in rows.get(moved.get(p, ""), ()) or any(p.startswith(r) for r in rules)

    n = e = 0
    for l in open(a.lost):
        l = l.rstrip("\n")
        m = re.match(r"^([^\s:]+[/.][^\s:]*):(.*)$", l)
        if not m:
            continue
        n += 1
        if explained(m.group(1), norm(m.group(2))):
            e += 1
        else:
            print(f"lost\t{m.group(1)}\t{norm(m.group(2))}")
    print(f"lost: {n}  explained: {e}  unexplained: {n - e}")
    un_lost = n - e
    n = e = 0
    for l in open(a.undone):
        f = l.rstrip("\n").split("\t")
        if len(f) < 5:
            continue
        n += 1
        if explained(f[1], norm(f[4])):
            e += 1
        else:
            print(f"undone\t{f[1]}\t{norm(f[4])}")
    print(f"undone: {n}  explained: {e}  unexplained: {n - e}")
    total = off + un_lost + (n - e)
    print(f"S8 unexplained: {total}")
    sys.exit(0 if total == 0 else 1)


if __name__ == "__main__":
    main()
