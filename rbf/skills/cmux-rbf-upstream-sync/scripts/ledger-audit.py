#!/usr/bin/env python3
"""ledger-audit.py <ledger.tsv> --paths <conflicts-real.txt> --listed <list> [<list> …] [--moved TSV]
                   [--base B] [--pre P]

Scenario 19 of cm-142's brief: the ledger accounts for every conflicted path and every listed line. Run as
  python3 $SYNC_TOOLS/ledger-audit.py $T/resolution-ledger.tsv --paths $T/conflicts-real.txt --listed \
      $T/s3-fork-delta.txt $T/s14-upstream-delta.txt … $T/s52-lower.txt | tail -1

What it implements, 16_verification.md:384-391 (Scenario 19):
  "the last line reads `path rows: <n> of <n>  line rows: <m> of <m>  rule rows: <r>  open: 0  unchecked: 0
  self-checked: 0`
  - `<n>` is `wc -l < $T/conflicts-real.txt`
  - `<m>` is the count of lines the instruments listed, less those a `rule` row covers. It includes every "upstream
    additions not taken" entry outside a conflicted file, each a defect or a repair with its own `line` row, one row
    per fork hunk of each `reapply` path, every run and single line the doubled-block list names (Scenario 43), every
    file the re-added-line list names (Scenario 44), and every line of the lists Scenarios 33, 35, 36 and 46 to 52
    write to `$T`
  - `<r>` counts the `rule` rows, each naming a script and the audit that checks it
  - every row whose note says both sides changed one behaviour names the fork Decision that held, or the question
    put to Tom"
and the ledger's shape, 13_design-technical-system.md:46: columns `scope`, `row` (`path`, `line` or `rule`), `path`,
`line or hunk`, `owning features`, `strategy`, `resolver`, `checker`, `where its intent now lives, or why it went`,
`state` (`open`, `done`); "one `line` row per line or hunk an instrument lists ... Checked by someone other than its
resolver"; "for each `reapply` path, one `line` row per fork hunk (`git --git-dir=$G diff b685a275c2e4 $PRE --
<path>`), with the hunk's new `file:line`, written by the path's checker".

How a listed entry is read from each list (one entry per line; blank and summary lines skipped):
  fork-delta / upstream-delta  `<list>\t<path>\t…\t<text>`              path, text
  symcheck                      `LOWER\t<pre>\t<merged>\t<symbol>`       no path, symbol
  doubled-blocks                `<n> line(s)\t<path>\t…\tmerged line <k>\t<text>`   path, text (or `merged line <k>`)
  readded-lines                 `<path>\t<fork removed…|upstream removed…>\t…`      one entry per FILE
  git diff | awk                `b/<path>: +<text>`                      path, text
  git grep                      `[<rev>:]<path>[:<n>]:<text>`            path, text
  diff                          `> <text>`                               no path, text
  anything else                 the whole line                           no path, text
A `fix …` line of upstream-delta is an entry only when it reads `not taken` (key `fix <sha>`).

An entry is settled by a `line` row when the row's path is the entry's path (or its --moved path) and the row's
`line or hunk`, whitespace-normalized, equals the entry's text (or one of its other keys). An entry with no path is
settled by a `line` row with any path whose `line or hunk` equals its text. A per-file entry is settled by any `line`
row of that path. An entry whose path a `rule` row's path prefixes is covered, and leaves the denominator.
A reapply path's fork hunks (`git diff --no-renames -U0 <base> <pre> -- <path>`) each need a `line` row of that path
whose `line or hunk` is the hunk header `@@ -a,b +c,d @@` and whose note holds a `file:line`.

Fail-closed choices where the brief is silent (CONTROLS.md lists them):
  - `open` counts rows whose state is not `done`, plus rows whose note says both sides changed one behaviour
    (`both changed behaviour`) and names neither a Decision nor Tom
  - `unchecked` counts rows with an empty checker; `self-checked` rows whose checker is their resolver
  - a list named on the command line that does not exist, and a ledger row with fewer than 10 columns, are each
    named on a line of their own, and the last line then ends `  lists missing: k` / `  bad rows: k`, so it can't
    read as the PASS line
  - --pre defaults to the PRE recorded in $T/commits.env, --base to $BASE; with neither, a reapply path's
    hunks can't be counted and the last line ends `  reapply unread: k`
  - --moved defaults to $T/moved-map.tsv when it exists (2026-11-23): a list entry names its PRE path, and a fixer's
    row for a file upstream moved sits at the new path, so without the map those entries read unsettled. s35's two
    `<PRE sha>:cmuxTests/CLICodexResumeNotificationTests.swift:38/:75` entries were the case: the sha prefix was
    already stripped (the `git grep` form), the entries needed the move to `cmuxCLITests/`. `--moved /dev/null` turns
    the map off
Exit 0 only when every count is whole and open, unchecked and self-checked are 0.
"""
import argparse, os, re, subprocess, sys
from collections import defaultdict

G = os.environ.get("SYNC_GIT_DIR") or sys.exit('set SYNC_GIT_DIR: export SYNC_GIT_DIR="$(jj --ignore-working-copy git root)"')
T = os.environ.get("SYNC_T") or sys.exit("set SYNC_T to this sync's work folder")
LISTS = ("fork additions lost", "fork removals undone", "invented additions", "invented removals",
         "upstream additions not taken", "upstream removals not taken")
READDED = ("fork removed, upstream adds", "upstream removed, fork adds")
SUMMARY = re.compile(r"^[A-Za-z][A-Za-z ,()/-]*: -?\d+")


def rule_applies(col4, check):
    """A `rule` row whose `line or hunk` starts `checks: S3 S14 …` covers only those checks; one without it covers
    every check. So the Bonsplit rule (checks: S3 S14) leaves S18's own Bonsplit run alone (2026-11-23)."""
    m = re.match(r"\s*checks:\s*([S0-9 ,]+)", col4 or "")
    return True if not m else check in re.findall(r"S\d+", m.group(1))


def norm(s):
    return " ".join(s.split())


def entries_of(path):
    """[(path or None, keys tuple, per_file bool, raw line)]."""
    out = []
    for raw in open(path, errors="replace"):
        line = raw.rstrip("\n")
        if not line.strip():
            continue
        f = line.split("\t")
        if len(f) == 1 and (SUMMARY.match(line) or line.startswith(("not run:", "warning:", "error:"))):
            continue
        if line.startswith("fix "):
            m = re.match(r"^fix \S+ (\S+) (\S+) not taken", line)
            if m:
                out.append((m.group(2), (f"fix {m.group(1)}",), False, line))
            continue
        m_ab = re.match(r"^[ab]/(\S+): [+-]?(.*)$", line)
        # a path is path characters only (a Swift name like `Workspace.splitTabBar(_:…)` is not a path, 2026-11-23)
        m_grep = re.match(r"^(?:[0-9a-f]{7,40}:)?([\w+@\[\]()-]*?[\w+@-](?:/[\w+@.\[\]()-]+)*\.[A-Za-z0-9]+|[\w+@.\[\]()-]+/[\w+@./\[\]()-]+):(?:(\d+):)?(.*)$", line)
        if len(f) >= 5 and f[0] in LISTS:
            out.append((f[1], (norm(f[-1]),), False, line))
        elif len(f) >= 4 and f[0] == "LOWER":
            out.append((None, (norm(f[3]),), False, line))
        elif len(f) >= 6 and re.match(r"^\d+ lines?$", f[0]):
            out.append((f[1], (norm(f[-1]), norm(f[4])), False, line))
        elif len(f) >= 3 and f[1] in READDED:
            out.append((f[0], (), True, line))
        elif m_ab:
            out.append((m_ab.group(1), (norm(m_ab.group(2)),), False, line))
        elif m_grep:
            out.append((m_grep.group(1), (norm(m_grep.group(3)),), False, line))
        elif line.startswith(("> ", "< ")):
            out.append((None, (norm(line[2:]),), False, line))
        elif len(f) >= 2:
            out.append((f[0], (norm(f[-1]),), False, line))
        else:
            out.append((None, (norm(line),), False, line))
    # one entry per file for the re-added list
    seen, dedup = set(), []
    for e in out:
        if e[2]:
            if e[0] in seen:
                continue
            seen.add(e[0])
        dedup.append(e)
    return dedup


def git(*a):
    r = subprocess.run(["git", f"--git-dir={G}", *a], capture_output=True,
                       env=dict(os.environ, GIT_LITERAL_PATHSPECS="1"))
    return r.stdout.decode("utf-8", "replace") if r.returncode == 0 else None


def conflicted(path):
    out = []
    for l in open(path):
        l = l.rstrip("\n")
        if not l.strip():
            continue
        m = re.match(r"^(.*?)\s+\d+-sided conflict", l)
        out.append((m.group(1) if m else l).strip())
    return out


def recorded_pre():
    f = os.path.join(T, "commits.env")
    if os.path.exists(f):
        m = re.search(r"\bPRE=([0-9a-f]{40})\b", open(f).read())
        if m:
            return m.group(1)
    return None


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("ledger"); ap.add_argument("--paths", required=True)
    ap.add_argument("--listed", nargs="+", default=[]); ap.add_argument("--moved")
    ap.add_argument("--base", default=os.environ.get("BASE")); ap.add_argument("--pre")
    a = ap.parse_args()
    pre = a.pre or recorded_pre()
    moved = {}
    mpath = a.moved or (os.path.join(T, "moved-map.tsv") if os.path.exists(os.path.join(T, "moved-map.tsv")) else None)
    if mpath:
        for l in open(mpath):
            if "\t" in l:
                o, n = l.rstrip("\n").split("\t")[:2]
                moved[o] = n
    rows, bad = [], 0
    for i, l in enumerate(open(a.ledger)):
        c = l.rstrip("\n").split("\t")
        if i == 0 and c[:2] == ["scope", "row"]:
            continue
        if not l.strip():
            continue
        if len(c) < 10:
            print(f"bad row {i + 1}: {len(c)} columns: {l.rstrip()[:120]}")
            bad += 1
            c += [""] * (10 - len(c))
        rows.append(c)
    path_rows = {c[2] for c in rows if c[1] == "path"}
    line_by_path = defaultdict(set)
    line_any = set()
    line_paths = set()
    for c in rows:
        if c[1] == "line":
            k = norm(c[3])
            line_by_path[c[2]].add(k)
            line_any.add(k)
            line_paths.add(c[2])
    rules = [c[2] for c in rows if c[1] == "rule" and c[2]]
    rule_rows = [(c[2], c[3]) for c in rows if c[1] == "rule" and c[2]]

    def rules_for(check):
        return [p for p, c4 in rule_rows if rule_applies(c4, check)]
    paths = conflicted(a.paths)
    n_paths, n_covered = len(paths), sum(1 for p in paths if p in path_rows)
    for p in paths:
        if p not in path_rows:
            print(f"path without a row: {p}")
    m_total = m_settled = 0
    missing_lists = 0
    for lf in a.listed:
        mcheck = re.search(r"(?i)\bs(\d+)[-.]", os.path.basename(lf))
        check = f"S{mcheck.group(1)}" if mcheck else "S19"
        lrules = rules_for(check)
        if not os.path.exists(lf):
            print(f"list missing: {lf}")
            missing_lists += 1
            continue
        for p, keys, per_file, raw in entries_of(lf):
            if p and any(p.startswith(r) for r in lrules):
                continue
            m_total += 1
            ps = {p, moved.get(p, p)} if p else set()
            if per_file:
                ok = bool(ps & line_paths)
            elif p:
                ok = any(k in line_by_path.get(q, ()) for q in ps for k in keys)
            else:
                ok = any(k in line_any for k in keys)
            if ok:
                m_settled += 1
            else:
                print(f"unsettled\t{os.path.basename(lf)}\t{raw[:200]}")
    reapply_unread = 0
    for c in rows:
        if c[1] != "path" or c[5].strip() != "reapply":
            continue
        p = c[2]
        if any(p.startswith(r) for r in rules_for("S19")):
            continue
        out = git("diff", "--no-renames", "-U0", a.base, pre, "--", p) if pre else None
        if out is None:
            reapply_unread += 1
            print(f"reapply unread: {p}")
            continue
        notes = {norm(r[3]): r[8] for r in rows if r[1] == "line" and r[2] in (p, moved.get(p, p))}
        for h in re.findall(r"^(@@ -\d+(?:,\d+)? \+\d+(?:,\d+)? @@)", out, re.M):
            m_total += 1
            note = notes.get(norm(h))
            if note is not None and re.search(r"\S+:\d+", note):
                m_settled += 1
            else:
                print(f"reapply hunk without a row\t{p}\t{h}")
    r_rows = len(rules)
    open_n = unchecked = self_checked = 0
    for c in rows:
        state, resolver, checker, note = c[9].strip(), c[6].strip(), c[7].strip(), c[8]
        both = "both changed behaviour" in note
        if state != "done" or (both and not re.search(r"Decision|Tom", note)):
            open_n += 1
        if not checker:
            unchecked += 1
        elif resolver and checker == resolver:
            self_checked += 1
    both_rows = [c for c in rows if "both changed behaviour" in c[8]]
    print(f"both-changed-behaviour rows: {len(both_rows)}  naming no Decision or Tom: "
          f"{sum(1 for c in both_rows if not re.search(r'Decision|Tom', c[8]))}")
    last = (f"path rows: {n_covered} of {n_paths}  line rows: {m_settled} of {m_total}  rule rows: {r_rows}"
            f"  open: {open_n}  unchecked: {unchecked}  self-checked: {self_checked}")
    if missing_lists:
        last += f"  lists missing: {missing_lists}"
    if bad:
        last += f"  bad rows: {bad}"
    if reapply_unread:
        last += f"  reapply unread: {reapply_unread}"
    print(last)
    whole = (n_covered == n_paths and m_settled == m_total and not (open_n or unchecked or self_checked)
             and not (missing_lists or bad or reapply_unread))
    sys.exit(0 if whole else 1)


if __name__ == "__main__":
    main()
