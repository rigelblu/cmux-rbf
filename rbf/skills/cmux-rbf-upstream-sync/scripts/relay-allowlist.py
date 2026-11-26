#!/usr/bin/env python3
"""relay-allowlist.py <merged-file> <pin-file>

Scenario 10 of cm-142's brief: the remote relay lets no fork command through. The brief's command line
(16_verification.md:189):
  python3 $SYNC_TOOLS/relay-allowlist.py <(git --git-dir=$G show "${MERGED:?}:$P") <(git --git-dir=$G show "${UP}:$P")
with P=Packages/macOS/CmuxRemoteWorkspace/Sources/CmuxRemoteWorkspace/Relay/RemoteRelayCommandPolicy.swift, and
its expected result (16_verification.md:188): "The set of allowlisted method names on the merge equals the pin's
(`only in merged: 0`)". The rule behind it, 13_design-technical-system.md:315: "After the merge its allowlist differs
from the pre-sync one only by what upstream changed, and no fork-added method or ID param is on it or unscoped."

WHERE THE ALLOWLIST LIVES. On ee0dc596698f and at 3167a90f59ad the methods a relay forwards are the `case` labels of
`RemoteRelayRoutingSchema.parameters(for:)`, in RemoteRelayRoutingSchema.swift beside the policy file; the policy file
itself holds no method list (it calls `RemoteRelayRoutingSchema().parameters(for: method) != nil`). So the brief's
`$P` must name RemoteRelayRoutingSchema.swift. Given a file with no `parameters(for` switch, this tool prints why and
exits 2: two files with no list would otherwise compare equal and print `only in merged: 0`.

It reads every `case "<method>"[, "<method>" …]:` label inside `func parameters(for method: String)`, and the
parameter set each returns, evaluating the function's `let <name>: Set<String> = [...]` and
`let <name> = <name>.union([...])` bindings, `[...]` literals and `<name>.union([...])`. A return it can't evaluate
reads as the set `{?<expression>}`, so it differs from any real set and is listed.

Prints `only in merged: <method>` / `only in pin: <method>` and `param only in merged: <method> <param>` /
`param only in pin: <method> <param>` lines, then the last line
`only in merged: N  only in pin: M  params only in merged: K  params only in pin: L`.
Exit 0 when N and K are 0, else 1; 2 when a file holds no allowlist.
"""
import re, sys


def strip_comments(text):
    text = re.sub(r"/\*.*?\*/", "", text, flags=re.S)
    return re.sub(r"//[^\n]*", "", text)


def body_of(text, head):
    i = text.find(head)
    if i < 0:
        return None
    j = text.index("{", i)
    depth, k = 0, j
    while k < len(text):
        if text[k] == "{":
            depth += 1
        elif text[k] == "}":
            depth -= 1
            if depth == 0:
                return text[j + 1:k]
        k += 1
    return None


def strings(s):
    return set(re.findall(r'"([^"]*)"', s))


def evaluate(expr, env):
    expr = expr.strip().rstrip(";")
    m = re.fullmatch(r"\[(.*)\]", expr, re.S)
    if m:
        return strings(m.group(1))
    m = re.fullmatch(r"([A-Za-z_]\w*)", expr)
    if m and m.group(1) in env:
        return set(env[m.group(1)])
    m = re.fullmatch(r"([A-Za-z_]\w*)\.union\(\s*\[(.*)\]\s*\)", expr, re.S)
    if m and m.group(1) in env:
        return env[m.group(1)] | strings(m.group(2))
    return {"?" + " ".join(expr.split())}


def allowlist(path):
    text = strip_comments(open(path).read())
    body = body_of(text, "func parameters(for method: String)")
    if body is None:
        print(f"relay-allowlist: no `func parameters(for method: String)` in {path}: the relay's method list is "
              f"RemoteRelayRoutingSchema.parameters(for:), in RemoteRelayRoutingSchema.swift; pass that file",
              file=sys.stderr)
        sys.exit(2)
    env = {}
    for m in re.finditer(r"\blet\s+([A-Za-z_]\w*)\s*(?::\s*Set<String>)?\s*=\s*([^\n]+)", body):
        env[m.group(1)] = evaluate(m.group(2), env)
    sw = body[body.index("switch method"):] if "switch method" in body else body
    out = {}
    # split into case arms
    arms = re.split(r"\n\s*(?=case\s+\"|default\s*:)", sw)
    for arm in arms:
        m = re.match(r"\s*case\s+((?:\"[^\"]+\"\s*,\s*)*\"[^\"]+\")\s*:(.*)", arm, re.S)
        if not m:
            continue
        methods = re.findall(r'"([^"]+)"', m.group(1))
        rest = m.group(2)
        r = re.search(r"return\s+(.*)", rest, re.S)
        params = evaluate(r.group(1).split("\n        }")[0], env) if r else {"?no return"}
        for meth in methods:
            out[meth] = params
    if not out:
        print(f"relay-allowlist: no case labels read in {path}", file=sys.stderr)
        sys.exit(2)
    return out


def main():
    if len(sys.argv) != 3:
        sys.exit("usage: relay-allowlist.py <merged-file> <pin-file>")
    merged, pin = allowlist(sys.argv[1]), allowlist(sys.argv[2])
    only_m = sorted(set(merged) - set(pin))
    only_p = sorted(set(pin) - set(merged))
    for x in only_m:
        print(f"only in merged: {x}")
    for x in only_p:
        print(f"only in pin: {x}")
    pm = pp = 0
    for meth in sorted(set(merged) & set(pin)):
        for x in sorted(merged[meth] - pin[meth]):
            print(f"param only in merged: {meth} {x}"); pm += 1
        for x in sorted(pin[meth] - merged[meth]):
            print(f"param only in pin: {meth} {x}"); pp += 1
    print(f"methods: merged {len(merged)}  pin {len(pin)}", file=sys.stderr)
    print(f"only in merged: {len(only_m)}  only in pin: {len(only_p)}  params only in merged: {pm}"
          f"  params only in pin: {pp}")
    sys.exit(0 if not only_m and not pm else 1)


if __name__ == "__main__":
    main()
