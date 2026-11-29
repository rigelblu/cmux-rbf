#!/usr/bin/env python3
"""compare-tests.py <control-dir> <upstream-dir> <merge-dir> [--classes-control F] [--classes-upstream F]
   [--classes-merge F] [--moved TSV] [--ledger TSV] [--package-results DIR] [--package-results-upstream DIR]
   [--accepted TSV]

Scenario 5 of cm-142's brief: read each test as pass, fail, absent or not run in each tree, matched by class and
method (never by target, so a class upstream moved from cmuxTests to cmuxCLITests matches itself), and give one
reading from the table. Each <dir> holds <batch>.json files, `xcrun xcresulttool get test-results tests --format
json` output. --package-results DIR reads DIR/<Suite>.log as that suite's merge results (`Test <name>() passed|
failed` lines); a log with no `Test run with` line puts the suite under `not run:`.

A test is named by its identifier (`Type/function`), never by a Swift Testing display name: one test whose display
name differed between trees read as two (cm-97.2, 2026-11-29), and a display name matches no `-only-testing` filter.

absent vs not run: a class not in a tree's class list (--classes-*) is absent there. A class in the list with no
result is not run. A method with no result in a class that has other results in that tree is absent there.
The last two lines: `new failures: N  accepted by Tom: A  lost unexplained: L`, then `not run: …`.
It stops with exit 1 when a results folder does not exist, or the control's or the merge's holds no result: with
no results every count reads 0. An empty upstream folder is fine, since upstream runs only the classes that
failed on the merge (cm-97.2 review, 2026-11-29).
"""
import argparse, glob, json, os, re, sys
from collections import defaultdict


def ident_tail(n, field):
    """A results node's type or function name: the last part of its identifier, else its `name`. A Swift Testing
    `@Suite("…")` or `@Test("…")` puts its display name in `name`, which matches no class list and no
    `-only-testing` filter (roster-check.py has the same rule; cm-97.2, 2026-11-29)."""
    v = (n.get(field) or "").rstrip("/")
    if not v:
        return n.get("name", "?")
    # split on the `/`s outside backticks: a Swift 6.2 raw identifier, `` `GET /v1/users`() ``, holds its own
    parts = re.findall(r"(?:`[^`]*`|[^/`])+", v)
    return parts[-1] if parts else v


def load_tree(d):
    res, msgs = {}, {}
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
                cls = suites[0]
                meth = "/".join(suites[1:] + [re.sub(r"\(\)$", "", ident_tail(n, "nodeIdentifier"))])
                r = n.get("result", "?")
                v = {"Passed": "pass", "Failed": "fail", "Expected Failure": "pass", "Skipped": "skip"}.get(r, r)
                key = (cls, meth)
                if res.get(key) != "fail":  # a failure in any run of the key wins
                    res[key] = v
                fm = [c.get("name", "") for c in n.get("children", []) if c.get("nodeType") == "Failure Message"]
                if fm:
                    msgs[key] = fm[0][:300]
            for c in n.get("children", []):
                walk(c, suites)

        for n in data.get("testNodes", []):
            walk(n, [])
    return res, msgs


def load_logs(d):
    res, not_run = {}, []
    if not d or not os.path.isdir(d):
        return res, not_run
    for f in sorted(glob.glob(os.path.join(d, "*.log"))):
        suite = os.path.splitext(os.path.basename(f))[0]
        text = open(f, errors="replace").read()
        if "Test run with" not in text:
            not_run.append(suite)
            continue
        for m in re.finditer(r"Test (\S+?)\(\) (passed|failed)", text):
            res[(suite, m.group(1))] = "pass" if m.group(2) == "passed" else "fail"
    return res, not_run


def load_classes(path):
    if not path:
        return None
    return {l.split("\t")[1] for l in open(path) if "\t" in l}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("control"); ap.add_argument("upstream"); ap.add_argument("merge")
    for k in ("classes-control", "classes-upstream", "classes-merge", "moved", "ledger", "package-results",
              "package-results-upstream", "accepted"):
        ap.add_argument("--" + k)
    a = ap.parse_args()
    for name, d in (("control", a.control), ("upstream", a.upstream), ("merge", a.merge)):
        if not os.path.isdir(d):
            sys.exit(f"compare-tests: no {name} results folder at {d}")
    trees = {"pre": load_tree(a.control), "up": load_tree(a.upstream), "merge": load_tree(a.merge)}
    for name, key, d in (("control", "pre", a.control), ("merge", "merge", a.merge)):
        if not trees[key][0]:
            sys.exit(f"compare-tests: the {name} folder holds no test results: {d}")
    pk_m, pk_m_notrun = load_logs(a.package_results)
    pk_u, _ = load_logs(a.package_results_upstream)
    trees["merge"][0].update(pk_m)
    trees["up"][0].update(pk_u)
    classes = {"pre": load_classes(a.classes_control), "up": load_classes(a.classes_upstream),
               "merge": load_classes(a.classes_merge)}
    ledger = open(a.ledger).read() if a.ledger and os.path.exists(a.ledger) else ""
    accepted = set()
    if a.accepted and os.path.exists(a.accepted):
        accepted = {tuple(l.rstrip("\n").split("\t")[:2]) for l in open(a.accepted) if "\t" in l}
    has_cls = {t: defaultdict(bool) for t in trees}
    for t, (res, _) in trees.items():
        for (c, m) in res:
            has_cls[t][c] = True

    def state(t, key):
        res = trees[t][0]
        if key in res:
            v = res[key]
            return "not run" if v == "skip" else v
        c = key[0]
        cl = classes[t]
        if cl is not None and c not in cl and not has_cls[t][c]:
            return "absent"
        return "absent" if has_cls[t][c] else "not run"

    keys = set()
    for t in trees:
        keys |= set(trees[t][0])
    readings = defaultdict(list)
    for key in sorted(keys):
        p, u, m = state("pre", key), state("up", key), state("merge", key)
        if m == "fail":
            if p == "fail":
                r = "set aside: failing before the sync"
            elif p == "not run":
                r = "new failure until the pre-sync run has a result"
            elif u == "not run":
                r = "the merge's failure until upstream has a result"
            elif p == "pass" and u == "pass":
                r = "new failure, the merge's"
            elif p == "pass" and u == "fail":
                r = "new failure, upstream's regression"
            elif p == "pass" and u == "absent":
                r = "new failure, a fork test"
            elif p == "absent" and u == "pass":
                r = "new failure, the merge broke a new upstream test"
            elif p == "absent" and u == "fail":
                r = "new failure, a new upstream test that fails here too"
            else:
                r = "new failure, a test only the merge has"
        elif p == "pass" and m in ("not run", "absent"):
            c = key[0]
            r = "lost: explained by a ledger row" if c in ledger else "lost: unexplained"
        else:
            continue
        readings[r].append((key, p, u, m))
    new_fail = 0
    for r in sorted(readings):
        print(f"## {r} ({len(readings[r])})")
        for (c, meth), p, u, m in readings[r]:
            acc = " [accepted by Tom]" if (c, meth) in accepted else ""
            msg = trees["merge"][1].get((c, meth), "")
            print(f"  {c}/{meth}\tpre={p} up={u} merge={m}{acc}" + (f"\t{msg}" if msg else ""))
        if r.startswith("new failure") or r.startswith("the merge's failure"):
            new_fail += sum(1 for (k, *_rest) in readings[r] if k not in accepted)
    acc_n = sum(1 for r in readings for (k, *_x) in readings[r] if k in accepted)
    lost_un = len(readings.get("lost: unexplained", []))
    not_run = sorted({c for (c, _m) in keys if state("merge", (c, _m)) == "not run"} | set(pk_m_notrun))
    print(f"new failures: {new_fail}  accepted by Tom: {acc_n}  lost unexplained: {lost_un}")
    print("not run: " + (" ".join(not_run) if not_run else "(none)"))


if __name__ == "__main__":
    main()
