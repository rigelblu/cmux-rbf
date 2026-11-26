#!/usr/bin/env python3
"""feature-test-roster.py --base B --fork P

Scenario 24 of cm-142's brief: every fork feature's tests still exist and still run. Run as (16_verification.md:520)
  python3 $SYNC_TOOLS/feature-test-roster.py --base b685a275c2e4 --fork $PRE > $T/feature-test-roster.tsv
"builds the roster: for each `#cm-N` tag, the test files its commits changed under `cmuxTests/` and
`Packages/*/*/Tests/` (`git log --format= --name-only --grep '(#cm-N' b685a275c2e4..$PRE`), with the test classes each
file declares." And 16_verification.md:503: "The roster takes the first two folders; the `tests/` files run in
Scenarios 32, 46 and 50". Scenario 7 (16_verification.md:162) reads its rows under `Packages/` for the package suites.

Output, one row per (tag, file, class), sorted, tab-separated:
  <tag>  <file>  <class or ->  <present|gone-on-fork>
  - a file the tag's commits changed that P no longer has reads `gone-on-fork`, class `-` (it is not required on the
    merge; a test a slice deleted on purpose is gone before the sync)
  - a present file that declares no test class (a fake, a fixture, a helper) has one row with class `-`, so
    roster-check still checks that the file exists
A test class is a type declared `class X …: … XCTestCase`, or a `struct|class|enum|actor|extension X` whose body holds
an `@Test` function or that carries `@Suite`. Swift Testing reports results under the type's name, as XCTest does.

Choices where the brief is silent (CONTROLS.md lists them):
  - tags come from each commit's whole message, matching the brief's `--grep` (which reads the body too), as
    `#cm-<n>[.<n>…]`; a commit that names several tags lists its files under each. measure.sh reads subjects only for
    the conflict-feature map; here the wider read only adds files to check
  - `--grep '(#cm-N'` read literally also matches longer tags (`(#cm-73.43` when N is `7`); this tool matches whole tags
  - test files are those under `cmuxTests/`, `cmuxCLITests/` and `Packages/*/*/Tests/` (`cmuxCLITests/` is where
    upstream moved some CLI tests; a fork commit landing there after the sync would otherwise be missed)
The last line (stderr) counts tags, files, classes and gone files. An empty roster exits 2.
"""
import argparse, os, re, subprocess, sys

G = os.environ.get("SYNC_GIT_DIR") or sys.exit('set SYNC_GIT_DIR: export SYNC_GIT_DIR="$(jj --ignore-working-copy git root)"')
TEST_FILE = re.compile(r"^(cmuxTests/|cmuxCLITests/|Packages/[^/]+/[^/]+/Tests/)")
TAG = re.compile(r"#(cm-\d+(?:\.\d+)*)(?![\d.]*\d)")


def git(*a, ok_fail=False):
    r = subprocess.run(["git", f"--git-dir={G}", *a], capture_output=True)
    if r.returncode:
        if ok_fail:
            return None
        sys.exit(f"git {' '.join(a[:5])}: {r.stderr.decode(errors='replace')}")
    return r.stdout.decode("utf-8", "replace")


def strip_comments(text):
    text = re.sub(r"/\*.*?\*/", "", text, flags=re.S)
    return re.sub(r"//[^\n]*", "", text)


def classes_in(text):
    """Test classes a Swift file declares."""
    t = strip_comments(text)
    out = []
    for m in re.finditer(r"\bclass\s+([A-Za-z_]\w*)[^{]*?:[^{]*\bXCTestCase\b", t):
        out.append(m.group(1))
    decl = re.compile(r"(@Suite[^\n]*\n\s*)?(?:(?:public|internal|private|fileprivate|final|@MainActor)\s+)*"
                      r"\b(struct|class|enum|actor|extension)\s+([A-Za-z_][\w.]*)[^{]*\{")
    for m in decl.finditer(t):
        name = m.group(3).split(".")[-1]
        start = m.end()
        depth, k = 1, start
        while k < len(t) and depth:
            if t[k] == "{":
                depth += 1
            elif t[k] == "}":
                depth -= 1
            k += 1
        body = t[start:k]
        if m.group(1) or re.search(r"@Test\b", body):
            out.append(name)
    return sorted(set(out))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--base", required=True); ap.add_argument("--fork", required=True)
    a = ap.parse_args()
    log = git("-c", "core.quotePath=false", "log", "--format=%x00%H%x01%B%x02", "--name-only", "--no-renames",
              f"{a.base}..{a.fork}")
    files_by_tag = {}
    for chunk in log.split("\0")[1:]:
        head, _, names = chunk.partition("\x02")
        sha, _, msg = head.partition("\x01")
        tags = set(TAG.findall(msg))
        files = [n for n in names.split("\n") if n and TEST_FILE.match(n)]
        for tag in tags:
            files_by_tag.setdefault(tag, set()).update(files)
    tree = set(git("-c", "core.quotePath=false", "ls-tree", "-r", "--name-only", "-z", a.fork).split("\0"))
    rows, n_files, n_gone, cache = [], set(), 0, {}
    for tag in files_by_tag:
        for f in files_by_tag[tag]:
            n_files.add(f)
            if f not in tree:
                rows.append((tag, f, "-", "gone-on-fork"))
                continue
            if f not in cache:
                cache[f] = classes_in(git("show", f"{a.fork}:{f}")) if f.endswith(".swift") else []
            for c in cache[f] or ["-"]:
                rows.append((tag, f, c, "present"))

    def tag_key(r):
        return (tuple(int(x) for x in r[0][3:].split(".")), r[1], r[2])

    rows.sort(key=tag_key)
    for r in rows:
        print("\t".join(r))
    n_classes = len({(r[1], r[2]) for r in rows if r[2] != "-"})
    print(f"tags: {len(files_by_tag)}  files: {len(n_files)}  classes: {n_classes}  "
          f"gone on fork: {len({r[1] for r in rows if r[3] == 'gone-on-fork'})}", file=sys.stderr)
    if not rows:
        print("feature-test-roster: empty roster; check --base and --fork", file=sys.stderr)
        sys.exit(2)


if __name__ == "__main__":
    main()
