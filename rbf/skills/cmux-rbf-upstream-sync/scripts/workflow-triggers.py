#!/usr/bin/env python3
"""Count GitHub workflow files that can start by themselves.
usage: workflow-triggers.py <git-rev>   (reads .github/workflows at that rev from the shared git dir)
An automatic trigger is any event under `on:` other than workflow_dispatch and workflow_call."""
import os, subprocess, sys, re
G = os.environ.get("SYNC_GIT_DIR") or sys.exit('set SYNC_GIT_DIR: export SYNC_GIT_DIR="$(jj --ignore-working-copy git root)"')
rev = sys.argv[1]
# -z: names arrive as they are (no quoting of non-ASCII or '"'); only files directly in .github/workflows/
raw = subprocess.run(["git", "--git-dir", G, "ls-tree", "-r", "-z", "--name-only", rev, ".github/workflows/"], capture_output=True).stdout
names = [n.decode("utf-8", "surrogateescape") for n in raw.split(b"\0")]
names = [n for n in names if n.endswith((".yml", ".yaml")) and n.count("/") == 2]
MANUAL = {"workflow_dispatch", "workflow_call"}
auto, sched = [], []
for n in names:
    txt = subprocess.run(["git", "--git-dir", G, "show", f"{rev}:{n}"], capture_output=True, text=True).stdout
    lines = txt.split("\n")
    events = set()
    for i, l in enumerate(lines):
        m = re.match(r'^("on"|on|\'on\')\s*:\s*(.*)$', l)
        if not m: continue
        rest = m.group(2).strip()
        if rest.startswith("["):
            events |= {e.strip().strip("'\"") for e in rest.strip("[]").split(",") if e.strip()}
        elif rest and not rest.startswith("#"):
            events.add(rest.split("#")[0].strip().strip("'\""))
        else:
            for l2 in lines[i + 1:]:
                if l2.strip() == "" or l2.lstrip().startswith("#"): continue
                if not l2.startswith((" ", "\t")): break
                m2 = re.match(r'^(  |\t)([A-Za-z_]+)\s*:', l2)
                if m2: events.add(m2.group(2))
        break
    a = sorted(e for e in events if e not in MANUAL)
    if a: auto.append((n, a))
    if "schedule" in events: sched.append(n)
print(f"rev {rev}: workflow files: {len(names)}  with an automatic trigger: {len(auto)}  with a schedule: {len(sched)}")
if "-v" in sys.argv:
    for n, a in auto: print("  ", n, a)
