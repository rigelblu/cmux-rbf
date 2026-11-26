#!/usr/bin/env python3
"""s12-explained.py <ledger> <pre> <merged> <pin> [--keys]

Scenario 12's two default diffs read against the ledger (the conductor's ask, 2026-11-23). The brief,
16_verification.md:202: "Each line the two default diffs print has a ledger row: an upstream default taken, or a fork
Decision that overrode it." The two diffs are the brief's own `fl` (each `// FLAG(key: …)` comment's key and
`defaultWhenUnavailable`, in Sources and Packages) and `sd` (each settings `id:` with the `defaultValue:` on the next
line, in Packages/macOS/CmuxSettings/Sources), <pre> against <merged>.

A changed line (`<` or `>`, as `diff` prints it) is explained by one of:
  - the rule row `checks: S12 — … : key, key, …` lists its key, and the merged tree's lines for that key equal the
    pin's. The rule is checked on every run, never taken on trust: a listed key whose merged lines differ from the
    pin's is unexplained
  - a ledger `line` row whose `line or hunk`, whitespace-normalized, is the diff line's text (the fork's own default,
    with its why)
--keys prints the keys whose merged lines equal the pin's, one per line, for build-ledger.py to write into the rule
row, and nothing else.
Otherwise prints each unexplained line `<list><TAB><diff line>`, then
`flags: <n> changed  explained: <e>  unexplained: <u>` and the same for `settings:`. Exit 0 only when both are 0.
"""
import os, re, subprocess, sys
from collections import defaultdict

G = os.environ.get("SYNC_GIT_DIR") or sys.exit('set SYNC_GIT_DIR: export SYNC_GIT_DIR="$(jj --ignore-working-copy git root)"')


def norm(s):
    return " ".join(s.split())


def grep_after(rev, pattern, paths):
    out = subprocess.run(["git", f"--git-dir={G}", "grep", "-h", "-A1", pattern, rev, "--", *paths],
                         capture_output=True, text=True).stdout
    return out.split("\n")


def fl(rev):
    ls, res, i = grep_after(rev, "// FLAG(key:", ["Sources", "Packages"]), [], 0
    while i < len(ls):
        if "FLAG(key:" in ls[i]:
            k = re.sub(r",.*", "", re.sub(r".*key: ", "", ls[i]))
            d = ls[i + 1] if i + 1 < len(ls) else ""
            d = re.sub(r"\).*", "", re.sub(r".*defaultWhenUnavailable: ", "", d))
            res.append(f"{k} {d}"); i += 2
        else:
            i += 1
    return sorted(res)


def sd(rev):
    ls, res, i = grep_after(rev, 'id: "', ["Packages/macOS/CmuxSettings/Sources"]), [], 0
    while i < len(ls):
        if 'id: "' in ls[i]:
            k = re.sub(r'".*', "", re.sub(r'.*id: "', "", ls[i]))
            nxt = ls[i + 1] if i + 1 < len(ls) else ""
            if "defaultValue:" in nxt:
                res.append(f"{k} {re.sub(r'.*defaultValue: *', '', nxt)}")
            i += 2
        else:
            i += 1
    return sorted(res)


def changed(a, b):
    """The lines `diff a b` would print as removed (<) or added (>), as multisets."""
    from collections import Counter
    ca, cb = Counter(a), Counter(b)
    return [("<", x) for x in sorted((ca - cb).elements())] + [(">", x) for x in sorted((cb - ca).elements())]


def by_key(lines):
    d = defaultdict(list)
    for x in lines:
        d[x.split(" ", 1)[0]].append(norm(x))
    return {k: sorted(v) for k, v in d.items()}


def main():
    args = [x for x in sys.argv[1:] if not x.startswith("--")]
    ledger, pre, merged, pin = args[:4]
    keys_only = "--keys" in sys.argv
    lists = {"flags": (fl(pre), fl(merged), fl(pin)), "settings": (sd(pre), sd(merged), sd(pin))}
    if keys_only:
        for name, (p, m, u) in lists.items():
            mk, uk = by_key(m), by_key(u)
            for k in sorted({x.split(" ", 1)[0] for _, x in changed(p, m)}):
                if mk.get(k, []) == uk.get(k, []):
                    print(f"{name}\t{k}")
        return
    rule_keys, rows = set(), set()
    for l in open(ledger):
        c = l.rstrip("\n").split("\t")
        if len(c) < 4:
            continue
        if c[1] == "rule" and re.match(r"\s*checks:\s*S12\b", c[3]):
            rule_keys |= {k.strip() for k in c[3].split(":", 2)[-1].split(",") if k.strip()}
        elif c[1] == "line":
            rows.add(norm(c[3]))
    total_un = 0
    for name, (p, m, u) in lists.items():
        mk, uk = by_key(m), by_key(u)
        ch = changed(p, m)
        un = 0
        for sign, x in ch:
            k = x.split(" ", 1)[0]
            if (k in rule_keys and mk.get(k, []) == uk.get(k, [])) or norm(x) in rows:
                continue
            un += 1
            why = "listed in the rule, but merged ≠ pin" if k in rule_keys else "no rule entry and no line row"
            print(f"{name}\t{sign} {x}\t{why}")
        print(f"{name}: {len(ch)} changed  explained: {len(ch) - un}  unexplained: {un}")
        total_un += un
    sys.exit(0 if total_un == 0 else 1)


if __name__ == "__main__":
    main()
