#!/usr/bin/env python3
"""feature-test-roster.py --base B --fork P

Scenario 24 of cm-142's brief: every fork feature's tests still exist and still run. Run as (16_verification.md:520)
  python3 $SYNC_TOOLS/feature-test-roster.py --base $BASE --fork $PRE > $T/feature-test-roster.tsv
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
    `#cm-<n>[.<n>…]`; a commit that names several tags lists its files under each, except a commit whose subject
    starts `sync |`, which carries upstream's files and credits none (#cm-97.3). measure.sh reads subjects only for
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


_QUOTE = re.compile(r'(#*)("""|")')


def _skip_block_comment(text, i):
    """Index just past the `/* … */` starting at i, nested ones included."""
    depth, i, n = 1, i + 2, len(text)
    while i < n and depth:
        if text.startswith("/*", i):
            depth, i = depth + 1, i + 2
        elif text.startswith("*/", i):
            depth, i = depth - 1, i + 2
        else:
            i += 1
    return i


def _skip_string(text, i, hashes, quote):
    """Index just past a string literal whose body starts at i. `\\(…)` (or `\\#(…)` in a raw string) is code, read
    to its own `)`, so a quote or brace inside it neither ends the literal nor counts; `\\"` (or `\\#"`) is escaped."""
    close, esc, n = quote + hashes, "\\" + hashes, len(text)
    while i < n:
        if text.startswith(esc + "(", i):
            i = _skip_code(text, i + len(esc) + 1)
        elif text.startswith(esc, i):
            i += len(esc) + 1
        elif text.startswith(close, i):
            return i + len(close)
        elif quote == '"' and text[i] == "\n":
            return i
        else:
            i += 1
    return n


def _skip_code(text, i):
    """Index just past the `)` that closes the code starting at i, skipping its strings, comments and parens."""
    depth, n = 0, len(text)
    while i < n:
        if text.startswith("//", i):
            j = text.find("\n", i)
            i = n if j < 0 else j
            continue
        if text.startswith("/*", i):
            i = _skip_block_comment(text, i)
            continue
        m = _QUOTE.match(text, i) if text[i] in '#"' else None
        if m:
            i = _skip_string(text, m.end(), m.group(1), m.group(2))
            continue
        if text[i] == "(":
            depth += 1
        elif text[i] == ")":
            if depth == 0:
                return i + 1
            depth -= 1
        i += 1
    return n


def blank_comments_and_strings(text):
    """The Swift text with comments removed (nested `/* */` too) and each string literal emptied to `""`, so a brace
    inside either can't move the brace count: the literal `"{ /* never closed"` ran a helper type's body to the end
    of its file, over the file's `@Test`s (2026-11-29). Interpolation, raw strings (`#"…"#`) and `\"` are read as
    Swift reads them (the cold review, 2026-11-29)."""
    out, i, n = [], 0, len(text)
    while i < n:
        if text.startswith("//", i):
            j = text.find("\n", i)
            i = n if j < 0 else j
            continue
        if text.startswith("/*", i):
            i = _skip_block_comment(text, i)
            continue
        m = _QUOTE.match(text, i) if text[i] in '#"' else None
        if m:
            out.append('""')
            i = _skip_string(text, m.end(), m.group(1), m.group(2))
            continue
        out.append(text[i])
        i += 1
    return "".join(out)


_MODIFIERS = {"public", "internal", "private", "fileprivate", "package", "open", "final", "nonisolated", "indirect"}


def attributes_before(t, k):
    """The attribute names (`Suite`, `MainActor`) written right before index k, read backwards past modifiers and
    each attribute's arguments, however deeply they nest: `@Suite(.enabled(if: isReady())) @MainActor final`."""
    names = []
    while True:
        j = k
        while j > 0 and t[j - 1].isspace():
            j -= 1
        if j > 0 and t[j - 1] == ")":
            depth, j = 0, j - 1
            while j >= 0:
                if t[j] == ")":
                    depth += 1
                elif t[j] == "(":
                    depth -= 1
                    if depth == 0:
                        break
                j -= 1
            if j < 0:
                return names
            while j > 0 and t[j - 1].isspace():   # `@Suite ("Foo")`
                j -= 1
        # `@Suite` or module-qualified `@Testing.Suite`; a bare word must be a modifier
        m = re.search(r"(@(?:[A-Za-z_]\w*\.)*)?([A-Za-z_]\w*)$", t[:j])
        if not m or (not m.group(1) and m.group(2) not in _MODIFIERS):
            return names
        if m.group(1):
            names.append(m.group(2))
        k = m.start()


def classes_in(text):
    """Test classes a Swift file declares."""
    t = blank_comments_and_strings(text)
    # `import struct CmuxSettings.AppCatalogSection` reads as a declaration whose body is the next type's, with
    # attributes (`@_spi(X)`, `@testable`) and an access level in front too (2026-11-29)
    t = re.sub(r"(?m)^[ \t]*(?:@\w+(?:\([^)\n]*\))?[ \t]+)*(?:(?:public|internal|private|fileprivate|package)[ \t]+)?"
               r"import\b[^\n]*", "", t)
    out = []
    for m in re.finditer(r"\bclass\s+([A-Za-z_]\w*)[^{]*?:[^{]*\bXCTestCase\b", t):
        if m.group(1) not in ("func", "var", "let", "subscript", "init"):   # `class func f(x: XCTestCase)`
            out.append(m.group(1))
    # `@Suite` is read backwards from the declaration (attributes_before), never matched forwards: a forward regex
    # ate a one-line `@Suite(.serialized) struct X {` and gave the attribute to the next type inside X, and missed
    # `@Suite(.enabled(if: f()))`, `@Suite @available(…)` and `package`/`nonisolated` (2026-11-29)
    decl = re.compile(r"\b(struct|class|enum|actor|extension)\s+([A-Za-z_][\w.]*)[^{]*\{")
    for m in decl.finditer(t):
        if m.group(2) in ("func", "var", "let", "subscript", "init"):   # `class func`, `class var`
            continue
        name = m.group(2).split(".")[-1]
        start = m.end()
        depth, k = 1, start
        while k < len(t) and depth:
            if t[k] == "{":
                depth += 1
            elif t[k] == "}":
                depth -= 1
            k += 1
        body = t[start:k]
        if "Suite" in attributes_before(t, m.start()) or re.search(r"@Test\b", body):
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
        # A `sync |` commit carries upstream's files, and the ids in its message would credit every one of them to
        # the fork: the first sync, 78c47c346c, is one single-parent commit whose 4 ids credited 5 upstream test
        # files (#cm-97.3, 2026-11-29). A fork line a sync adds to such a file (#cm-22's field in
        # SidebarWorkspaceRowSuspensionTests) loses only its id here; S3 still checks it line by line, and the file
        # stays in the roster through its own features' commits. A real sync merge lists no files here anyway
        if msg.lstrip().startswith("sync |"):
            continue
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
