#!/usr/bin/env python3
"""roster-check.py <roster.tsv> --merged M [--moved TSV] --results <dir> [<dir> …] --control <dir> [<dir> …]
                  [--ledger TSV]

Scenario 24 of cm-142's brief: every fork feature's tests still exist and still run. Run as (16_verification.md:520)
  python3 $SYNC_TOOLS/roster-check.py $T/feature-test-roster.tsv --merged ${MERGED:?} --moved $T/moved-map.tsv \
      --results $T/tests/merge $T/packages/merge/suites $T/packages/merge/moved \
      --control $T/tests/control $T/packages/control/suites | tail -2
Expected (16_verification.md:501): "the last line reads `missing files: 0  missing classes: 0  shrunk classes: 0`, or
each one named has a ledger row. A class is shrunk when the merge's results hold fewer passed tests for it than the
pre-sync results." And: "roster-check counts a package suite's passed tests only from its own `suites/<Suite>.log`
(one `Test <name>() passed` line per test), never from a whole-package log".

Reads the roster feature-test-roster.py writes (`<tag> <file> <class or -> <present|gone-on-fork>`). For each present
row:
  missing file    the file is not on M at its path, or at its --moved path
  missing class   the class is not declared in the merged file (same test-class rule as feature-test-roster.py)
  shrunk class    the merge's results hold fewer passed tests for the class than the control's
Results: a `*.json` in a dir is `xcrun xcresulttool get test-results tests --format json` output; a test case counts
for every suite on its path (so a nested `@Suite` counts under its own name too), and a test that failed in any run
of it is not passed. A `<Suite>.log` counts only for the class named `<Suite>`: each distinct
`Test <name>(…) passed` (Swift Testing) or `Test Case '-[<module>.<Suite> <name>]' passed` (XCTest) line is one passed
test.

Prints one line per finding, `<kind><TAB><tags><TAB><file><TAB><class><TAB><detail>`, then
`checked: <f> files  <c> classes  not run: <classes with results in neither tree, or (none)>`, then the last line
`missing files: a  missing classes: b  shrunk classes: c`, and with --ledger `  unexplained: n` on it.

Choices where the brief is silent (CONTROLS.md lists them):
  - a class with no results in either tree is listed under `not run:`, never counted as passing; a class with
    results in the control and none on the merge is shrunk (control n, merge 0)
  - a ledger `line` row settles a finding when its path is the file and its `line or hunk` column is the class name
    (or `missing file` for a missing file); a `rule` row whose path prefixes the file settles it too
  - a results dir that does not exist is named on stderr and the last line ends `  dirs missing: k`
Exit 0 only when the three counts (and unexplained, with --ledger) are 0 and no dir is missing.
"""
import argparse, glob, importlib.util, json, os, re, subprocess, sys
from collections import defaultdict

G = os.environ.get("SYNC_GIT_DIR") or sys.exit('set SYNC_GIT_DIR: export SYNC_GIT_DIR="$(jj --ignore-working-copy git root)"')
HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("roster", os.path.join(HERE, "feature-test-roster.py"))
roster_mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(roster_mod)
classes_in = roster_mod.classes_in


def rule_applies(col4, check):
    """A `rule` row whose `line or hunk` starts `checks: S3 S14 …` covers only those checks; one without it covers
    every check. So the Bonsplit rule (checks: S3 S14) leaves S18's own Bonsplit run alone (2026-11-23)."""
    m = re.match(r"\s*checks:\s*([S0-9 ,]+)", col4 or "")
    return True if not m else check in re.findall(r"S\d+", m.group(1))


def git(*a, ok_fail=False):
    r = subprocess.run(["git", f"--git-dir={G}", *a], capture_output=True)
    if r.returncode:
        if ok_fail:
            return None
        sys.exit(f"git {' '.join(a[:5])}: {r.stderr.decode(errors='replace')}")
    return r.stdout.decode("utf-8", "replace")


def load_results(dirs, missing):
    """{class: set(passed test names)}, and the set of classes with any result."""
    status = defaultdict(dict)  # class -> name -> pass|fail
    for d in dirs:
        if not os.path.isdir(d):
            print(f"results dir missing: {d}", file=sys.stderr)
            missing.append(d)
            continue
        for f in sorted(glob.glob(os.path.join(d, "*.json"))):
            try:
                data = json.load(open(f))
            except Exception as e:
                print(f"warning: unreadable {f}: {e}", file=sys.stderr)
                continue

            def walk(n, suites):
                t = n.get("nodeType")
                if t == "Test Suite":
                    suites = suites + [n.get("name", "?")]
                if t == "Test Case" and suites:
                    meth = re.sub(r"\(\)$", "", n.get("name", "?"))
                    v = "pass" if n.get("result") in ("Passed", "Expected Failure") else (
                        "fail" if n.get("result") == "Failed" else "other")
                    for i, s in enumerate(suites):
                        key = "/".join(suites[i + 1:] + [meth])
                        if status[s].get(key) != "fail":
                            status[s][key] = v
                for c in n.get("children", []):
                    walk(c, suites)

            for n in data.get("testNodes", []):
                walk(n, [])
        for f in sorted(glob.glob(os.path.join(d, "*.log"))):
            suite = os.path.splitext(os.path.basename(f))[0]
            text = open(f, errors="replace").read()
            for m in re.finditer(r"Test ([A-Za-z_]\w*)\([^)\n]*\) (passed|failed)", text):
                k, v = m.group(1), "pass" if m.group(2) == "passed" else "fail"
                if status[suite].get(k) != "fail":
                    status[suite][k] = v
            for m in re.finditer(r"Test Case '-\[[\w.]*?\.?" + re.escape(suite) + r" (\w+)\]' (passed|failed)", text):
                k, v = m.group(1), "pass" if m.group(2) == "passed" else "fail"
                if status[suite].get(k) != "fail":
                    status[suite][k] = v
    passed = {c: {k for k, v in d.items() if v == "pass"} for c, d in status.items()}
    return passed, set(status)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("roster"); ap.add_argument("--merged", required=True); ap.add_argument("--moved")
    ap.add_argument("--results", nargs="+", default=[]); ap.add_argument("--control", nargs="+", default=[])
    ap.add_argument("--ledger")
    ap.add_argument("--pre", help="the fork's pre-merge rev: a class the roster found as an `extension` in a file is "
                                  "looked up where PRE declared it, for --path-rows")
    ap.add_argument("--path-rows", help="a ledger whose `path` rows explain a missing class (strategy moved, or a file "
                                        "deleted on purpose); unlike --ledger it adds nothing to the last line")
    a = ap.parse_args()
    path_rows = {}
    if a.path_rows and os.path.exists(a.path_rows):
        for l in open(a.path_rows):
            x = l.rstrip("\n").split("\t")
            if len(x) >= 10 and x[1] == "path":
                path_rows[x[2]] = x
    decl_cache = {}

    def declared_elsewhere(c, q):
        """Files on the merged tree, any target, that declare `c` (class, struct, enum or actor), other than q."""
        if c not in decl_cache:
            out = git("grep", "-lE", rf"(class|struct|enum|actor) {re.escape(c)}([^A-Za-z0-9_]|$)", a.merged, "--",
                      "*.swift", ok_fail=True) or ""
            decl_cache[c] = sorted({x.split(":", 1)[1] for x in out.split("\n") if ":" in x})
        return [x for x in decl_cache[c] if x != q]

    def retired_by_path_row(f, c):
        """A ledger path row for the class's old file: strategy `moved`, or a note that says the file was deleted. The
        old file is the roster's file, or, when that file only extends the class, the file PRE declared it in."""
        olds = [f]
        if a.pre:
            out = git("grep", "-lE", rf"(class|struct|enum|actor) {re.escape(c)}([^A-Za-z0-9_]|$)", a.pre, "--",
                      "*.swift", ok_fail=True) or ""
            olds += sorted({y.split(":", 1)[1] for y in out.split("\n") if ":" in y} - {f})
        for o in olds:
            x = path_rows.get(o)
            if x and (x[5].strip() == "moved" or re.search(r"\bdelet", x[8], re.I)):
                via = "" if o == f else f" (PRE declared {c} there; {f} only extended it)"
                return f"ledger path row for {o}{via}: strategy {x[5].strip() or '-'}: {' '.join(x[8].split())[:160]}"
        return None
    explained = []
    moved = {}
    if a.moved:
        for l in open(a.moved):
            if "\t" in l:
                o, n = l.rstrip("\n").split("\t")[:2]
                moved[o] = n
    rows = [l.rstrip("\n").split("\t") for l in open(a.roster) if l.count("\t") >= 3]
    tags = defaultdict(set)
    for tag, f, c, st in rows:
        if st == "present":
            tags[(f, c)].add(tag)
    tree = set(git("-c", "core.quotePath=false", "ls-tree", "-r", "--name-only", "-z", a.merged).split("\0"))
    missing_dirs = []
    m_pass, m_any = load_results(a.results, missing_dirs)
    c_pass, c_any = load_results(a.control, missing_dirs)
    findings, files, classes, not_run, cache = [], set(), set(), [], {}
    for (f, c) in sorted(tags):
        t = ",".join(sorted(tags[(f, c)]))
        q = moved.get(f, f)
        files.add(f)
        if q not in tree:
            if (f, "missing file") not in {(x[2], x[0]) for x in findings}:
                findings.append(("missing file", t, f, "-", f"not at {q}", "missing file"))
            continue
        if c == "-":
            continue
        classes.add(c)
        if q not in cache:
            cache[q] = set(classes_in(git("show", f"{a.merged}:{q}")))
        if c not in cache[q]:
            # explained when the class is declared elsewhere on the merged tree, or a ledger path row for its old file
            # moved or deleted it (the conductor, 2026-11-23)
            el = declared_elsewhere(c, q)
            why = (f"declared elsewhere on the merge: {', '.join(el[:4])}" if el else retired_by_path_row(f, c))
            if why:
                explained.append(("missing class, explained", t, f, c, f"not declared in {q}; {why}"))
            else:
                findings.append(("missing class", t, f, c, f"not declared in {q}", c))
            continue
        n_c, n_m = len(c_pass.get(c, ())), len(m_pass.get(c, ()))
        if c not in m_any and c not in c_any:
            not_run.append(c)
        elif n_m < n_c:
            findings.append(("shrunk class", t, f, c, f"control={n_c} merge={n_m}", c))
    rows_l, rules = defaultdict(set), []
    if a.ledger:
        if os.path.exists(a.ledger):
            for l in open(a.ledger):
                x = l.rstrip("\n").split("\t")
                if len(x) >= 4 and x[1] == "line":
                    rows_l[x[2]].add(" ".join(x[3].split()))
                elif len(x) >= 3 and x[1] == "rule" and x[2] and rule_applies(x[3] if len(x) > 3 else "", "S24"):
                    rules.append(x[2])
        else:
            print(f"warning: no ledger at {a.ledger}", file=sys.stderr)
    counts, unexplained = defaultdict(int), 0
    for kind, t, f, c, detail, key in findings:
        counts[kind] += 1
        if not (key in rows_l.get(f, ()) or key in rows_l.get(moved.get(f, f), ()) or
                any(f.startswith(r) for r in rules)):
            unexplained += 1
        print(f"{kind}\t{t}\t{f}\t{c}\t{detail}")
    for kind, t, f, c, detail in explained:
        print(f"{kind}\t{t}\t{f}\t{c}\t{detail}")
    print(f"missing classes explained: {len(explained)}  (declared elsewhere: "
          f"{sum(1 for e in explained if 'declared elsewhere' in e[4])}, by a ledger path row: "
          f"{sum(1 for e in explained if 'ledger path row' in e[4])})")
    print(f"checked: {len(files)} files  {len(classes)} classes  not run: "
          + (" ".join(sorted(set(not_run))) if not_run else "(none)"))
    last = (f"missing files: {counts['missing file']}  missing classes: {counts['missing class']}"
            f"  shrunk classes: {counts['shrunk class']}")
    if a.ledger:
        last += f"  unexplained: {unexplained}"
    if missing_dirs:
        last += f"  dirs missing: {len(missing_dirs)}"
    print(last)
    bad = sum(counts.values()) + (unexplained if a.ledger else 0) + len(missing_dirs)
    sys.exit(0 if not bad else 1)


if __name__ == "__main__":
    main()
