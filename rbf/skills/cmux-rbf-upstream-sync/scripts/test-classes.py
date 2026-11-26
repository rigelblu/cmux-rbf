#!/usr/bin/env python3
"""test-classes.py <git-dir> <rev> <dir> — list the test classes and suites under <dir> at <rev>, one per line:
<dir-name><TAB><Type><TAB><file>. An XCTestCase subclass, or a struct/class/actor/enum that holds an @Test
function or carries @Suite. Nested types are listed by their own name, as -only-testing names them only at
the top level: a nested suite is listed under its outermost type. Read from git, never the working tree."""
import re, subprocess, sys
# 2026-11-23: the indent group in TYPE is [ \t]*, not \s* -- under re.M, \s* swallowed the blank line above a
# top-level type and made it read as nested, so 837 of 1,222 cmuxTests classes on PRE were never batched (verify-142).

git_dir, rev, root = sys.argv[1:4]
files = subprocess.run(["git", f"--git-dir={git_dir}", "ls-tree", "-r", "--name-only", rev, "--", root],
                       capture_output=True, text=True, check=True).stdout.split()
# 2026-11-23 (2nd fix): attributes may sit on lines of their own OR on the declaration's own line, in any order,
# with arguments one paren level deep; an attribute line holds attributes only, never a declaration; -- `@Suite struct X {`, `@Suite("...") struct`, `@MainActor @Suite final class`.
# The old pattern took @Suite only on a line of its own, so 200 one-line suites on 406c26de358a (175 on PRE) were
# never batched (verify-142, Scenario 24's roster).
ATTR = r"@[A-Za-z_][\w.]*(?:\((?:[^()\n]|\([^()\n]*\))*\))?"
TYPE = re.compile(r"^([ \t]*)(?:" + ATTR + r"(?:[ \t]+" + ATTR + r")*[ \t]*\n[ \t]*)*(?:" + ATTR + r"[ \t]+)*"
                  r"(?:(?:final|private|fileprivate|public|internal|nonisolated)\s+)*"
                  r"(class|struct|actor|enum)\s+([A-Za-z_][A-Za-z0-9_]*)\s*(?::\s*([^{\n]*))?\{", re.M)
seen = set()
declared = {}   # top-level type name -> file
ext_tests = set()  # types some extension of which holds @Test (2026-11-23: nested suites live in extensions
                   # of an empty outer type, e.g. `struct GlobalSearchShortcutBehaviorTests {}`)
EXT = re.compile(r"^[ \t]*extension\s+([A-Za-z_][A-Za-z0-9_]*)\b[^{\n]*\{", re.M)
for f in files:
    if not f.endswith(".swift"):
        continue
    src = subprocess.run(["git", f"--git-dir={git_dir}", "show", f"{rev}:{f}"], capture_output=True,
                         text=True, errors="replace").stdout
    for e in EXT.finditer(src):
        d, j = 1, e.end()
        while j < len(src) and d:
            d += (src[j] == "{") - (src[j] == "}"); j += 1
        if "@Test" in src[e.end():j]:
            ext_tests.add(e.group(1))
    for m in TYPE.finditer(src):
        indent, kind, name, bases = m.group(1), m.group(2), m.group(3), m.group(4) or ""
        if indent:
            continue  # only top-level types are -only-testing targets
        declared.setdefault(name, f)
        start = m.end()
        depth, i = 1, start
        while i < len(src) and depth:
            c = src[i]
            depth += (c == "{") - (c == "}")
            i += 1
        body = src[start:i]
        pre = src[max(0, m.start() - 200):m.start()]
        is_xct = re.search(r"\bXCTestCase\b", bases) is not None
        is_suite = "@Test" in body or "@Suite" in pre.splitlines()[-1:][0] if pre.splitlines() else "@Test" in body
        if is_xct or "@Test" in body:
            key = (root.split("/")[0], name)
            if key not in seen:
                seen.add(key)
                print(f"{root.rstrip('/')}\t{name}\t{f}")
for name in sorted(ext_tests):
    key = (root.split("/")[0], name)
    if name in declared and key not in seen:
        seen.add(key)
        print(f"{root.rstrip('/')}\t{name}\t{declared[name]}")
