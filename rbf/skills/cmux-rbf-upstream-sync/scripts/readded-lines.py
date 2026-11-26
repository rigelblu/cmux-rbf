#!/usr/bin/env python3
"""List lines one side removed from a file that the other side adds to the same file.

Why: a line the fork took out is a statement that the pattern is wrong there. When upstream's
new code in the same file uses that pattern again, a three-way merge keeps both changes with no
conflict, and the fork's rule silently doesn't hold on the new path. Found 2026-11-16 in
Sources/Feed/FeedWaiterRegistry.swift: cm-128.2 removed three `group.target = nil` lines, and
upstream's new `supersede(by:)` adds one.

usage: readded-lines.py <base> <pre> <tag> <paths-file> [--git-dir <dir>] [--min N]
  base  the fork point     pre  the fork before the sync     tag  upstream's release
  paths-file: one path per line (the paths both sides changed)
Compares lines with leading and trailing spaces removed. A line counts when it has at least
--min characters that are not spaces (default 12) and at least one letter.
Prints, per file and direction, each such line with how many times each side removed or added
it, then a summary line that always says how many files it looked at.
"""
import collections, difflib, os, subprocess, sys

G = os.environ.get("SYNC_GIT_DIR") or sys.exit('set SYNC_GIT_DIR: export SYNC_GIT_DIR="$(jj --ignore-working-copy git root)"')
SKIP_SUFFIX = (".xcstrings", ".pbxproj", "Package.resolved", ".json", ".lock", ".png", ".icns", ".snap", ".md")


def show(rev, path):
    r = subprocess.run(["git", "--git-dir", G, "show", f"{rev}:{path}"], capture_output=True)
    if r.returncode != 0:
        return None
    try:
        return [l.strip() for l in r.stdout.decode("utf-8").split("\n")]
    except UnicodeDecodeError:
        return None


def delta(old, new):
    """(Counter of lines removed, Counter of lines added) going from old to new."""
    removed, added = collections.Counter(), collections.Counter()
    sm = difflib.SequenceMatcher(None, old, new, autojunk=False)
    for tag, i1, i2, j1, j2 in sm.get_opcodes():
        if tag in ("delete", "replace"):
            removed.update(old[i1:i2])
        if tag in ("insert", "replace"):
            added.update(new[j1:j2])
    # a line moved inside the file is both removed and added: not a removal
    for l in list(removed):
        m = min(removed[l], added[l])
        if m:
            removed[l] -= m
            added[l] -= m
    return +removed, +added


def main():
    global G
    a = sys.argv[1:]
    minlen = 12
    if "--git-dir" in a:
        i = a.index("--git-dir"); G = a[i + 1]; del a[i:i + 2]
    if "--min" in a:
        i = a.index("--min"); minlen = int(a[i + 1]); del a[i:i + 2]
    base, pre, tag, paths_file = a[:4]
    paths = [l.strip() for l in open(paths_file) if l.strip()]

    def counts(l):
        return len(l.replace(" ", "")) >= minlen and any(c.isalpha() for c in l)

    looked = missing = skipped = 0
    rows = []
    for p in paths:
        if p.endswith(SKIP_SUFFIX):
            skipped += 1
            continue
        b, f, u = show(base, p), show(pre, p), show(tag, p)
        if b is None or f is None or u is None:
            missing += 1
            continue
        looked += 1
        f_removed, f_added = delta(b, f)
        u_removed, u_added = delta(b, u)
        for l in f_removed:
            if counts(l) and u_added[l]:
                rows.append((p, "fork removed, upstream adds", f_removed[l], u_added[l], l))
        for l in u_removed:
            if counts(l) and f_added[l]:
                rows.append((p, "upstream removed, fork adds", u_removed[l], f_added[l], l))
    for p, kind, n_removed, n_added, l in sorted(rows):
        print(f"{p}\t{kind}\tremoved {n_removed}, added {n_added}\t{l[:110]}")
    files = len({r[0] for r in rows})
    print(f"re-added lines: {len(rows)} in {files} files  files looked at: {looked}  skipped by kind: {skipped}  missing on a side: {missing}  min={minlen}")


if __name__ == "__main__":
    main()
