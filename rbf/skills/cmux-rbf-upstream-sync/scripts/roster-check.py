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
  not run         the merge's results don't hold the class, and the control's hold no pass for it: no result there
                  either, or only failures and skips (Tom, 2026-11-29: "Fail, fix the five (Recommended)"), unless
                  a ledger `rule` row whose `line or hunk` names S24 (`checks: S24 …`) and whose path prefixes the file
                  says why; that one is listed as `not run, explained`. A rule row without `checks:` doesn't settle it
  merge only      the merge's results hold the class and the control's don't, so it can't be judged shrunk (Tom,
                  2026-11-29: "Fail on merge-only (Recommended)"; step 11 runs the same list on both). The same S24 rule
                  rows settle it, as `merge only, explained`
Results: a `*.json` in a dir is `xcrun xcresulttool get test-results tests --format json` output; a test case counts
for every suite on its path (so a nested `@Suite` counts under its own name too), each named by its identifier, never
by a display name, and a test that failed in any run
of it is not passed. A `<Suite>.log` counts only for the class named `<Suite>`: each distinct
`Test <name>(…) passed` (Swift Testing) or `Test Case '-[<module>.<Suite> <name>]' passed` (XCTest) line is one passed
test.

Prints one line per finding, `<kind><TAB><tags><TAB><file><TAB><class><TAB><detail>`, then
`checked: <f> files  <c> classes  not run: <the not-run classes no S24 rule row settles, or (none)>`, then the last
line `missing files: a  missing classes: b  shrunk classes: c  not run: d  merge only: e`, and with --ledger
`  unexplained: n` on it.
S24's rule rows are read from --path-rows and --ledger alike.

Choices where the brief is silent (CONTROLS.md lists them):
  - a class with results in the control and none on the merge is shrunk (control n, merge 0)
  - a ledger `line` row settles a finding when its path is the file and its `line or hunk` column is the class name
    (or `missing file` for a missing file); a `rule` row whose path prefixes the file settles it too
  - a results dir that does not exist is named on stderr and the last line ends `  dirs missing: k`
  - when --results or --control holds no result for any class, the last line ends `  no results: <flag>…`: every
    class would read not run (cm-97.2 review, 2026-11-29)
Exit 0 only when the five counts (and unexplained, with --ledger) are 0, no dir is missing and both sides hold
results.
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


def names_check(col4, check):
    """A `rule` row whose `line or hunk` lists `check` after `checks:`. Unlike rule_applies, a row without the list
    names nothing, so a broad rule row can't settle a test class that stopped running."""
    m = re.match(r"\s*checks:\s*([S0-9 ,]+)", col4 or "")
    return bool(m) and check in re.findall(r"S\d+", m.group(1))


def git(*a, ok_fail=False):
    r = subprocess.run(["git", f"--git-dir={G}", *a], capture_output=True)
    if r.returncode:
        if ok_fail:
            return None
        sys.exit(f"git {' '.join(a[:5])}: {r.stderr.decode(errors='replace')}")
    return r.stdout.decode("utf-8", "replace")


def ident_tail(n, field):
    """A results node's type or function name: the last part of its identifier, else its `name`. A Swift Testing
    `@Suite("…")` or `@Test("…")` puts its display name in `name`, so keying on `name` read 231 of cm-142's 538
    suites as classes with no results (cm-97.2, 2026-11-29)."""
    v = (n.get(field) or "").rstrip("/")
    if not v:
        return n.get("name", "?")
    # split on the `/`s outside backticks: a Swift 6.2 raw identifier, `` `GET /v1/users`() ``, holds its own
    parts = re.findall(r"(?:`[^`]*`|[^/`])+", v)
    return parts[-1] if parts else v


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
                    suites = suites + [ident_tail(n, "nodeIdentifierURL")]
                if t == "Test Case" and suites:
                    meth = re.sub(r"\(\)$", "", ident_tail(n, "nodeIdentifier"))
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
            # Swift Testing names a test by function, `Test foo(x:) with 6 test cases passed`, or by its display
            # name, `Test "a display name" passed`; matching only `Test foo() passed` missed both (2026-11-29)
            # a display name may hold `"` itself (`… one > "…" line`), so it runs to the `" passed after` that ends
            # the line; a function name may be a backticked raw identifier (the cold review, 2026-11-29)
            for m in re.finditer(r'Test (?:"(.+?)"|(`[^`\n]+`|[A-Za-z_]\w*)\([^\n]*?\))(?: with \d+ test cases?)? '
                                 r"(passed|failed) after", text):
                k, v = m.group(1) or m.group(2), "pass" if m.group(3) == "passed" else "fail"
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
    path_rows, s24_rules = {}, []
    if a.path_rows and os.path.exists(a.path_rows):
        for l in open(a.path_rows):
            x = l.rstrip("\n").split("\t")
            if len(x) >= 10 and x[1] == "path":
                path_rows[x[2]] = x
    for lp in sorted({p for p in (a.path_rows, a.ledger) if p and os.path.exists(p)}):
        for l in open(lp):
            x = l.rstrip("\n").split("\t")
            if len(x) >= 4 and x[1] == "rule" and x[2] and names_check(x[3], "S24"):
                s24_rules.append((x[2], " ".join((x[8] if len(x) > 8 else "").split())[:160]))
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
    no_results = [flag for flag, got in (("--results", m_any), ("--control", c_any)) if not got]
    findings, files, classes, not_run, merge_only, cache = [], set(), set(), [], [], {}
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
        # a rule row may name the file at its old path or the path it moved to
        rule = next((r for r in s24_rules if f.startswith(r[0]) or q.startswith(r[0])), None)
        if c not in m_any and n_c == 0:
            # no result on the merge, and no pass on the control to call it shrunk against: none there either, or
            # only failures and skips, which shrunk can't see (the cold review, 2026-11-29)
            if rule:
                explained.append(("not run, explained", t, f, c, f"S24 rule row for {rule[0]}: {rule[1]}"))
            elif c not in not_run:
                not_run.append(c)
                why = "no result in either tree" if c not in c_any else "no result on the merge; no pass on the control"
                findings.append(("not run", t, f, c, why, c))
        elif c not in c_any:
            if rule:
                explained.append(("merge only, explained", t, f, c, f"S24 rule row for {rule[0]}: {rule[1]}"))
            elif c not in merge_only:
                merge_only.append(c)
                findings.append(("merge only", t, f, c, f"merge passed {n_m}, the control holds no result", c))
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
    mc = [e for e in explained if e[0] == "missing class, explained"]
    print(f"missing classes explained: {len(mc)}  (declared elsewhere: "
          f"{sum(1 for e in mc if 'declared elsewhere' in e[4])}, by a ledger path row: "
          f"{sum(1 for e in mc if 'ledger path row' in e[4])})  not run explained: "
          f"{sum(1 for e in explained if e[0] == 'not run, explained')}  merge only explained: "
          f"{sum(1 for e in explained if e[0] == 'merge only, explained')}")
    print(f"checked: {len(files)} files  {len(classes)} classes  not run: "
          + (" ".join(sorted(set(not_run))) if not_run else "(none)"))
    last = (f"missing files: {counts['missing file']}  missing classes: {counts['missing class']}"
            f"  shrunk classes: {counts['shrunk class']}  not run: {counts['not run']}  merge only: {counts['merge only']}")
    if a.ledger:
        last += f"  unexplained: {unexplained}"
    if missing_dirs:
        last += f"  dirs missing: {len(missing_dirs)}"
    if no_results:
        last += f"  no results: {' '.join(no_results)}"
    print(last)
    bad = sum(counts.values()) + (unexplained if a.ledger else 0) + len(missing_dirs) + len(no_results)
    sys.exit(0 if not bad else 1)


if __name__ == "__main__":
    main()
