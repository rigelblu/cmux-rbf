#!/usr/bin/env python3
"""Read-only: every (key, locale) on PRE must exist on MERGED.

usage: l10n-keys.py <git-dir> <pre-rev> <merged-rev>
Checks Resources/Localizable.xcstrings (key, and each locale under it) and
every web/messages/*.json on PRE (each leaf key path; the file name is the
locale). Reads blobs with `git show`; never writes a file.
"""
import json
import subprocess
import sys

G, PRE, MERGED = sys.argv[1:4]


def show(rev, path):
    out = subprocess.run(["git", f"--git-dir={G}", "show", f"{rev}:{path}"], capture_output=True)
    return json.loads(out.stdout) if out.returncode == 0 else None


def xc_pairs(doc):
    pairs = set()
    for key, entry in (doc or {}).get("strings", {}).items():
        pairs.add((key, ""))
        for locale in (entry or {}).get("localizations") or {}:
            pairs.add((key, locale))
    return pairs


def leaf_paths(node, prefix=()):
    if not isinstance(node, dict) or not node:
        return {prefix}
    out = set()
    for key, value in node.items():
        out |= leaf_paths(value, prefix + (key,))
    return out


total = 0
lost = xc_pairs(show(PRE, "Resources/Localizable.xcstrings")) - xc_pairs(show(MERGED, "Resources/Localizable.xcstrings"))
total += len(lost)
print(f"Resources/Localizable.xcstrings lost: {len(lost)}")
for key, locale in sorted(lost)[:50]:
    print(f"  {key!r} {locale or '(key)'}")

names = subprocess.run(["git", f"--git-dir={G}", "ls-tree", "--name-only", PRE, "web/messages/"],
                       capture_output=True, text=True, check=True).stdout.split()
for name in names:
    if not name.endswith(".json"):
        continue
    gone = leaf_paths(show(PRE, name)) - leaf_paths(show(MERGED, name) or {})
    total += len(gone)
    print(f"{name} lost: {len(gone)}")
    for path in sorted(gone)[:20]:
        print("  " + ".".join(path))
print(f"catalogs: {len(names) + 1}  lost: {total}")
