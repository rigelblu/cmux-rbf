#!/usr/bin/env python3
"""Classify cm-142's real conflict list into resolution-ledger path rows.

Reads $T/conflicts-real.txt (jj resolve --list), the moved map, the trial
measure's conflict regions, and each path's three sides from git. Writes:
  $T/resolution-ledger.tsv   the ledger, path rows only (13_design's columns)
  $T/classify-detail.tsv     one row per path with the evidence for its strategy
Strategy is a proposal; the resolver reports the one it used.
"""
import json, os, re, subprocess, sys
from collections import defaultdict

T = os.environ.get("SYNC_T") or sys.exit("set SYNC_T to this sync's work folder")
G = os.environ.get("SYNC_GIT_DIR") or sys.exit('set SYNC_GIT_DIR: export SYNC_GIT_DIR="$(jj --ignore-working-copy git root)"')
BASE = os.environ.get("BASE") or sys.exit("set BASE: the last sync point, see the skill Set up")
PRE = os.environ.get("PRE") or sys.exit("set PRE: the fork main before the sync")
UP = os.environ.get("UP") or sys.exit("set UP: the upstream commit merged")
M = os.environ.get("SYNC_MEASURE") or sys.exit("set SYNC_MEASURE: the measure.sh --out folder for this PRE and UP")

# The same list run-instruments.sh's S8 checks, from references/fork-markers.txt: one ERE alternative per line, read
# here as the literal text it matches (its `\.` and `\(` unescaped); `# ` lines are comments (2026-11-29)
_MF = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "references", "fork-markers.txt")
MARKERS = [re.sub(r"\\(.)", r"\1", l.rstrip("\n")) for l in open(_MF)
           if l.strip() and not l.startswith("# ") and l.rstrip("\n") != "#"]


def git(*args, check=False):
    r = subprocess.run(["git", f"--git-dir={G}", *args], capture_output=True, text=True)
    if check and r.returncode:
        sys.exit(f"git {' '.join(args)}: {r.stderr}")
    return r


def show(rev, path):
    r = subprocess.run(["git", f"--git-dir={G}", "show", f"{rev}:{path}"], capture_output=True)
    return r.stdout.decode("utf-8", "replace") if r.returncode == 0 else None


def features(path):
    out = git("log", "--format=%s", f"{BASE}..{PRE}", "--", path).stdout
    tags = set()
    for line in out.splitlines():
        i = 0
        while True:
            i = line.find("#cm-", i)
            if i < 0:
                break
            j = i + 4
            while j < len(line) and (line[j].isdigit() or line[j] == "."):
                j += 1
            tag = line[i + 1:j].rstrip(".")
            if len(tag) > 3:
                tags.add(tag)
            i = j
    return sorted(tags, key=lambda t: [int(x) if x.isdigit() else x for x in t[3:].split(".")]) or ["untagged"]


def main():
    real = []
    for line in open(f"{T}/conflicts-real.txt"):
        parts = line.rstrip("\n").split(None, 1)
        if parts:
            real.append((parts[0], parts[1] if len(parts) > 1 else ""))
    moved = dict(l.rstrip("\n").split("\t") for l in open(f"{T}/moved-map.tsv") if l.strip())
    regions = {}
    for l in list(open(f"{M}/conflict-regions.tsv"))[1:]:
        k, r, n, p, f = l.rstrip("\n").split("\t")
        regions[p] = (k, int(r), int(n))
    detail_rows, ledger_rows = [], []
    counts = defaultdict(int)
    for path, jjkind in real:
        pre, up, base = show(PRE, path), show(UP, path), show(BASE, path)
        target = moved.get(path, "")
        trial = regions.get(target or path, ("", 0, 0))
        kind = trial[0]
        if not kind:
            kind = "tests" if path.startswith(("cmuxTests/", "tests/")) else "app source"
        pruned = pre is not None and "cmux-rbf: pruned upstream text" in pre
        marks = [m for m in MARKERS if pre is not None and m in pre]
        feats = features(path)
        if target:
            strategy, why = "moved", f"upstream moved it to {target}; carry the fork's hunks there, old path stays deleted"
        elif path.startswith(".github/workflows/"):
            if up is None:
                strategy, why = "upstream", "upstream deleted it; the deletion stands"
            elif pre is None:
                strategy, why = "fork", "the fork deleted it; stays deleted"
            else:
                strategy, why = "upstream", "upstream's file whole, then the disarm rule row"
        elif path.endswith("project.pbxproj"):
            strategy, why = "tool", "pbxproj rule: upstream's file + $PRE's fork references by path"
        elif path.endswith("Localizable.xcstrings"):
            strategy, why = "tool", "merged as text; the l10n key check decides"
        elif path.endswith("Package.resolved"):
            strategy, why = "tool", "take upstream's, then check-package-resolved-policy.py"
        elif pre is None:
            strategy, why = "fork", "the fork deleted it; upstream's changes to it need a home or a why"
        elif up is None:
            strategy, why = "judge", "upstream deleted it (not a rename it detects); fork edits need a home"
        elif pruned:
            strategy, why = "both", "carries pruned text: pruned text stays pruned, upstream's other additions kept"
        else:
            strategy, why = "both", "both intents kept; reapply if upstream restructured"
        counts[strategy] += 1
        detail_rows.append([path, jjkind, kind, str(trial[1]), str(trial[2]), ",".join(feats), target,
                            "y" if pruned else "", ";".join(marks),
                            "y" if base is not None else "", "y" if pre is not None else "",
                            "y" if up is not None else "", strategy, why])
        ledger_rows.append(["main", "path", path, "", ",".join(feats), strategy, "", "", why, "open"])
    with open(f"{T}/classify-detail.tsv", "w") as f:
        f.write("\t".join(["path", "jj kind", "kind", "trial regions", "trial lines", "features", "moved to",
                           "pruned", "markers", "in base", "in pre", "in up", "strategy", "why"]) + "\n")
        for r in detail_rows:
            f.write("\t".join(r) + "\n")
    with open(f"{T}/resolution-ledger.tsv", "w") as f:
        f.write("\t".join(["scope", "row", "path", "line or hunk", "owning features", "strategy", "resolver",
                           "checker", "where its intent now lives, or why it went", "state"]) + "\n")
        for r in ledger_rows:
            f.write("\t".join(r) + "\n")
    print(f"paths {len(real)}  " + "  ".join(f"{k} {v}" for k, v in sorted(counts.items())))


if __name__ == "__main__":
    main()
