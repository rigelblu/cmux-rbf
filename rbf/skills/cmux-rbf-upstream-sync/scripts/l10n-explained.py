#!/usr/bin/env python3
"""l10n-explained.py <git-dir> <base> <pre> <pin> <merged>

Scenario 7's key check, read against the triage split (the conductor's ask, 2026-11-23): every (key, locale) pair on
<pre> that <merged> lacks is lost, as l10n-keys.py counts it (`Resources/Localizable.xcstrings`: the key, then each
locale under `localizations`; each `web/messages/*.json`: each leaf key path). A lost pair is explained when the
deletion is upstream's:
  - upstream deleted the key: the key is on <base> and not on <pin>
  - upstream deleted this locale of the key (xcstrings only): the key is on <pin>, the pair is on <base> and not on
    <pin>
Every other lost pair is unexplained: a fork-added key, or a key or locale the pin still has that the merge dropped.
It lists each unexplained pair, then the last line
`catalogs: <n>  lost: <l>  upstream deleted: <k>  unexplained: <u>`. Read-only; reads blobs with `git show`.
"""
import json, subprocess, sys

G, B, PRE, UP, M = sys.argv[1:6]


def show(rev, path):
    r = subprocess.run(["git", f"--git-dir={G}", "show", f"{rev}:{path}"], capture_output=True)
    return json.loads(r.stdout) if r.returncode == 0 else None


def xc_pairs(doc):
    s = set()
    for k, e in (doc or {}).get("strings", {}).items():
        s.add((k, ""))
        for loc in (e or {}).get("localizations") or {}:
            s.add((k, loc))
    return s


def leaves(node, pre=()):
    if not isinstance(node, dict) or not node:
        return {pre}
    out = set()
    for k, v in node.items():
        out |= leaves(v, pre + (k,))
    return out


lost = up_del = 0
X = "Resources/Localizable.xcstrings"
pp, pm, pu, pb = (xc_pairs(show(r, X)) for r in (PRE, M, UP, B))
ku, kb = {k for k, _ in pu}, {k for k, _ in pb}
for k, loc in sorted(pp - pm):
    lost += 1
    if (k not in ku and k in kb) or ((k, loc) not in pu and k in ku and (k, loc) in pb):
        up_del += 1
    else:
        print(f"{X}\t{k}\t{loc or '(key)'}")
names = subprocess.run(["git", f"--git-dir={G}", "ls-tree", "--name-only", PRE, "web/messages/"],
                       capture_output=True, text=True, check=True).stdout.split()
names = [n for n in names if n.endswith(".json")]
for name in names:
    lp, lm, lu, lb = (leaves(show(r, name) or {}) for r in (PRE, M, UP, B))
    for path_ in sorted(lp - lm):
        lost += 1
        if path_ not in lu and path_ in lb:
            up_del += 1
        else:
            print(f"{name}\t{'.'.join(path_)}\t")
print(f"catalogs: {len(names) + 1}  lost: {lost}  upstream deleted: {up_del}  unexplained: {lost - up_del}")
