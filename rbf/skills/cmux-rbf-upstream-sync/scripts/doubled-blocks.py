#!/usr/bin/env python3
"""List blocks of text that appear more often after the merge than on the side that added them.

Why: when the fork and upstream both add the same lines at different places, a three-way
merge keeps both copies and reports no conflict (cm-120.2, ghostty, 2026-11-09).

usage: doubled-blocks.py <base> <pre> <tag> <merged> <paths-file> [--skip <paths-file>] [-k N] [--git-dir <dir>]
  base    the fork point (a commit)
  pre     the fork before the sync (a commit)
  tag     upstream's release (a commit)
  merged  the merged tree (a commit or a tree)
  paths-file   one path per line; a path missing on a side is skipped and counted
A window is k consecutive lines one side added (k=4 by default), compared with leading and
trailing spaces removed. A window is reported when it occurs more often in `merged` than in
the side that added it. Low-information windows (short lines, braces only) are not counted.
Prints one line per run of overlapping windows, with the run's length in lines, then a summary
line that always includes how many files and windows were looked at.

The count can't tell a real double from two different additions that share a call shape: a
clean three-way merge holds base + fork's copies + upstream's copies either way. So the output
is a list to read, longest run first, not a pass or a fail. A real double is a long run (a
whole function or fix); two functions that share an argument list are a short one.

A run shorter than k lines forms no window. For those the tool also lists single lines: a line
of at least 20 characters that the fork added exactly once and upstream added exactly once
(the base has none of it), which the merged file holds twice or more. That is the "same call
added at two places" case. Each prints as a `1 line` row with `single` in the side column.
"""
import collections, difflib, os, subprocess, sys

G = os.environ.get("SYNC_GIT_DIR") or sys.exit('set SYNC_GIT_DIR: export SYNC_GIT_DIR="$(jj --ignore-working-copy git root)"')
SKIP_SUFFIX = (".xcstrings", ".pbxproj", "Package.resolved", ".json", ".lock", ".png", ".icns", ".snap")


def show(rev, path):
    r = subprocess.run(["git", "--git-dir", G, "show", f"{rev}:{path}"], capture_output=True)
    if r.returncode != 0:
        return None
    try:
        return [l.strip() for l in r.stdout.decode("utf-8").split("\n")]
    except UnicodeDecodeError:
        return None


def added_runs(old, new):
    """Runs of lines `new` has and `old` lacks, as (start index in new, lines)."""
    sm = difflib.SequenceMatcher(None, old, new, autojunk=False)
    for tag, _i1, _i2, j1, j2 in sm.get_opcodes():
        if tag in ("insert", "replace"):
            yield j1, new[j1:j2]


def informative(win):
    body = [l for l in win if l and l not in ("{", "}", "})", "]", ")", "},", "],", "*/", "/*", "//", "else {", "} else {", "#endif", "#else")]
    return len(body) >= 3 and sum(len(l) for l in body) >= 70


def count(hay_joined, win):
    needle = "\n" + "\n".join(win) + "\n"
    n, i = 0, hay_joined.find(needle)
    while i != -1:
        n += 1
        i = hay_joined.find(needle, i + 1)
    return n


def first_line(hay, win):
    k = len(win)
    for i in range(len(hay) - k + 1):
        if hay[i:i + k] == win:
            return i + 1
    return 0


def main():
    a = sys.argv[1:]
    k = 4
    skip = set()
    if "-k" in a:
        i = a.index("-k"); k = int(a[i + 1]); del a[i:i + 2]
    global G
    if "--git-dir" in a:
        i = a.index("--git-dir"); G = a[i + 1]; del a[i:i + 2]
    if "--skip" in a:
        i = a.index("--skip"); skip = {l.strip() for l in open(a[i + 1]) if l.strip()}; del a[i:i + 2]
    base, pre, tag, merged, paths_file = a[:5]
    paths = [l.strip() for l in open(paths_file) if l.strip()]
    looked = windows = hits = missing = skipped = singles = 0
    rows = []
    for p in paths:
        if p in skip or p.endswith(SKIP_SUFFIX):
            skipped += 1
            continue
        b, f, u, m = show(base, p), show(pre, p), show(tag, p), show(merged, p)
        if b is None or f is None or u is None or m is None:
            missing += 1
            continue
        looked += 1
        mj = "\n" + "\n".join(m) + "\n"
        # single lines: added once by each side, absent from the base, twice or more in the merge
        cb, cf, cu, cmm = (collections.Counter(x) for x in (b, f, u, m))
        for l in cf:
            if len(l) >= 20 and cb[l] == 0 and cf[l] == 1 and cu[l] == 1 and cmm[l] >= 2:
                singles += 1
                rows.append((1, p, "single", f"1+1->{cmm[l]}", m.index(l) + 1, l[:90]))
        for side, new in (("fork", f), ("upstream", u)):
            nj = "\n" + "\n".join(new) + "\n"
            for start, run in added_runs(b, new):
                cur = None   # [first offset, last offset, first window, counts]
                for off in range(0, max(0, len(run) - k + 1)):
                    win = run[off:off + k]
                    hit = False
                    if informative(win):
                        windows += 1
                        cm, cn = count(mj, win), count(nj, win)
                        hit = cm > cn
                    if hit and cur is not None and off <= cur[1] + 1:
                        cur[1] = off
                    elif hit:
                        if cur is not None:
                            rows.append((cur[1] - cur[0] + k, p, side, cur[3], first_line(m, cur[2]), cur[2][0][:90]))
                        cur = [off, off, win, f"{cn}->{cm}"]
                if cur is not None:
                    rows.append((cur[1] - cur[0] + k, p, side, cur[3], first_line(m, cur[2]), cur[2][0][:90]))
    hits = len(rows)
    for n, p, side, counts, line, text in sorted(rows, key=lambda r: (-r[0], r[1])):
        unit = "line" if n == 1 else "lines"
        label = side if side == "single" else side + "-added"
        print(f"{n} {unit}\t{p}\t{label}\t{counts} copies\tmerged line {line}\t{text}")
    print(f"doubled blocks: {hits - singles}  single lines: {singles}  files looked at: {looked}  windows: {windows}  skipped by kind or list: {skipped}  missing on a side: {missing}  k={k}")


if __name__ == "__main__":
    main()
