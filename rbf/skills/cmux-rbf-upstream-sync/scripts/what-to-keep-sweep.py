#!/usr/bin/env python3
"""Step 12's what-to-keep sweep: every `rg ...` command references/what-to-keep.md gives, run in the control tree and
in the merge tree, compared by output-line count (#cm-148.1). A count that drops names a place the merge lost; read it.
cm-148's first run (2026-11-30) left only its log, not its script, so the re-proof had to rebuild it.

Usage: python3 -I what-to-keep-sweep.py <what-to-keep.md> <control tree> <merge tree>
Prints one line per command, `<control> -> <merge>  <cmd>`, a `DIFF` mark where they differ, then a summary.
A command that errors (rg exit 2) prints ERROR and counts as a difference, so a broken command can't read as a match.
"""
import re, subprocess, sys

def count(cmd, cwd):
    r = subprocess.run(["bash", "-c", cmd], cwd=cwd, capture_output=True, text=True)
    if r.returncode not in (0, 1):  # rg: 0 found, 1 none, 2 error
        return "ERROR"
    return len([l for l in r.stdout.splitlines() if l.strip()])

def main():
    doc, control, merge = sys.argv[1:4]
    cmds = []
    for m in re.finditer(r"`(rg [^`]+)`", open(doc).read()):
        c = m.group(1).strip()
        if c not in cmds:
            cmds.append(c)
    print(f"rg commands found: {len(cmds)}")
    diffs = 0
    for c in cmds:
        a, b = count(c, control), count(c, merge)
        mark = "" if (a == b and a != "ERROR") else "  DIFF"
        diffs += bool(mark)
        print(f"{a!s:>5} -> {b!s:>5}  {c}{mark}")
    print(f"commands: {len(cmds)}  same count: {len(cmds) - diffs}  different or error: {diffs}")
    sys.exit(1 if diffs else 0)

main()
