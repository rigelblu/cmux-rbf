#!/usr/bin/env python3
"""Split cm-142's resolver paths into disjoint sets, one resolver each.

Reads $T/classify-detail.tsv (main scope) and $T/bonsplit/conflicts.txt.
Writes $T/sets/<name>.tsv (path, strategy, moved-to, features, trial lines)
and prints each set's size. Every path lands in exactly one set.
"""
import os, re, sys
from collections import OrderedDict

T = os.environ.get("SYNC_T") or sys.exit("set SYNC_T to this sync's work folder")
SETS = OrderedDict([
    ("cli", []), ("app-shell", []), ("terminal-panels", []), ("sidebar-workspace", []),
    ("packages", []), ("tests", []), ("docs-web-scripts", []), ("tools", []),
])


def pick(path):
    top = path.split("/")[0]
    name = os.path.basename(path)
    if top == "CLI":
        return "cli"
    if top == "Packages":
        return "packages"
    if top in ("cmuxTests", "tests", "cmuxCLITests"):
        return "tests"
    if top in ("docs", "skills", "web", "scripts", "Resources") or path in ("CLAUDE.md", ".gitignore") \
            or path.startswith("cmux.xcworkspace"):
        return "docs-web-scripts"
    if top == "Sources":
        sub = path.split("/")[1] if path.count("/") > 1 else ""
        if sub in ("Panels", "Mobile"):
            return "terminal-panels"
        if sub == "Sidebar":
            return "sidebar-workspace"
        if sub in ("Update", "Feed"):
            return "app-shell"
        if re.match(r"(Terminal|Ghostty|Process|AgentJournal|AgentChat|Agent|Notification|Browser|Surface)", name):
            return "terminal-panels"
        if re.match(r"(Sidebar|VerticalTabs|Workspace|TabManager|TabItemView|Session|DockSplit|WorkspaceGroup)", name):
            return "sidebar-workspace"
        return "app-shell"
    return "docs-web-scripts"


def main():
    os.makedirs(f"{T}/sets", exist_ok=True)
    rows = [l.rstrip("\n").split("\t") for l in open(f"{T}/classify-detail.tsv")][1:]
    for r in rows:
        path, lines, feats, moved, strategy = r[0], r[4], r[5], r[6], r[12]
        if strategy == "upstream" or path == ".gitignore":
            continue
        if strategy == "tool" or path.startswith("cmux.xcworkspace/"):
            SETS["tools"].append(("main", path, "tool", moved, feats, lines))
            continue
        SETS[pick(path)].append(("main", path, strategy, moved, feats, lines))
    for p in open(f"{T}/bonsplit/conflicts.txt"):
        p = p.strip()
        if p:
            SETS["packages"].append(("bonsplit", f"Packages/macOS/Bonsplit/{p}", "both", "", "bonsplit", "?"))
    seen = set()
    for name, items in SETS.items():
        with open(f"{T}/sets/{name}.tsv", "w") as f:
            for it in items:
                assert it[1] not in seen, it[1]
                seen.add(it[1])
                f.write("\t".join(it) + "\n")
        total = sum(int(i[5]) for i in items if i[5].isdigit())
        print(f"{name:20s} {len(items):3d} files {total:6d} trial lines")
    print(f"{'total':20s} {len(seen):3d}")


if __name__ == "__main__":
    main()
