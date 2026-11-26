#!/usr/bin/env python3
"""default-chords.py <ShortcutAction+Defaults.swift>

Scenario 12 of cm-142's brief: no new default shortcut collides with a fork shortcut. Run as
(16_verification.md:203):
  S=Packages/macOS/CmuxSettings/Sources/CmuxSettings/Values/ShortcutAction+Defaults.swift
  git --git-dir=$G show "${PRE}:$S" > $T/s12-pre.swift; python3 $SYNC_TOOLS/default-chords.py $T/s12-pre.swift > $T/chords-control.txt
  the same for $MERGED into $T/chords-merge.txt; diff $T/chords-control.txt $T/chords-merge.txt
Expected (16_verification.md:202): "the list of chords bound to more than one action is the same on the merged tree
as on the pre-sync tree. A chord that is new on the list names the two actions."

It reads each action's factory default from the two switches that define it:
  - `var defaultShortcut: StoredShortcut?` — the explicit two-stroke chords (`StoredShortcut(first:, second:)`)
  - `var builtInDefaultStroke: ShortcutStroke?` — one stroke per action, or `nil`
An action with an explicit case in the first switch takes that chord; every other action takes its built-in stroke.
`return nil` is unbound. A stroke is written with its modifiers in macOS order, ⌃⌥⇧⌘, then the key, and a two-stroke
chord as `<first> <second>`.

Stdout holds only the collisions, one line per chord bound to more than one action, sorted:
`<chord><TAB><action>, <action>[, …]`, so the diff of two runs shows only collisions that changed. The count of
actions read goes to stderr. A file in which either switch is missing, or no action is read, exits 2 with a reason,
because an empty list would read as "no collisions".
"""
import re, sys

MOD_ORDER = [("control", "⌃"), ("option", "⌥"), ("shift", "⇧"), ("command", "⌘")]


def strip_comments(text):
    text = re.sub(r"/\*.*?\*/", "", text, flags=re.S)
    return re.sub(r"//[^\n]*", "", text)


def body_of(text, head):
    i = text.find(head)
    if i < 0:
        return None
    j = text.index("{", i)
    depth = 0
    for k in range(j, len(text)):
        if text[k] == "{":
            depth += 1
        elif text[k] == "}":
            depth -= 1
            if depth == 0:
                return text[j + 1:k]
    return None


def stroke(args):
    m = re.search(r'key:\s*"((?:\\.|[^"\\])*)"', args)
    if not m:
        return "?" + " ".join(args.split())
    key = m.group(1)
    mods = "".join(sym for name, sym in MOD_ORDER if re.search(rf"\b{name}:\s*true\b", args))
    return mods + key


def arms(body):
    """[(actions, arm text)] for each `case .a, .b:` arm of the first `switch self`."""
    if "switch self" not in body:
        return None
    sw = body[body.index("switch self"):]
    out = []
    parts = re.split(r"(?m)^\s*(?=case\s+\.|default\s*:)", sw)
    for part in parts:
        m = re.match(r"case\s+((?:\.[A-Za-z_]\w*\s*,\s*)*\.[A-Za-z_]\w*)\s*:(.*)", part, re.S)
        if m:
            out.append((re.findall(r"\.([A-Za-z_]\w*)", m.group(1)), m.group(2)))
    return out


def chords(path):
    text = strip_comments(open(path).read())
    explicit = body_of(text, "var defaultShortcut: StoredShortcut?")
    builtin = body_of(text, "var builtInDefaultStroke: ShortcutStroke?")
    if explicit is None or builtin is None:
        print(f"default-chords: {path} lacks `var defaultShortcut: StoredShortcut?` or "
              f"`var builtInDefaultStroke: ShortcutStroke?`", file=sys.stderr)
        sys.exit(2)
    bound = {}
    for actions, arm in arms(builtin) or []:
        strokes = re.findall(r"ShortcutStroke\(([^)]*)\)", arm)
        for a in actions:
            bound[a] = stroke(strokes[0]) if strokes else None
    for actions, arm in arms(explicit) or []:
        strokes = re.findall(r"ShortcutStroke\(([^)]*)\)", arm)
        if "StoredShortcut(" in arm and strokes:
            for a in actions:
                bound[a] = " ".join(stroke(s) for s in strokes)
    if not bound:
        print(f"default-chords: no action read in {path}", file=sys.stderr)
        sys.exit(2)
    return bound


def main():
    if len(sys.argv) != 2:
        sys.exit("usage: default-chords.py <ShortcutAction+Defaults.swift>")
    bound = chords(sys.argv[1])
    by_chord = {}
    for a, c in bound.items():
        if c:
            by_chord.setdefault(c, []).append(a)
    for c in sorted(by_chord):
        if len(by_chord[c]) > 1:
            print(f"{c}\t{', '.join(sorted(by_chord[c]))}")
    n_bound = sum(1 for c in bound.values() if c)
    print(f"actions read: {len(bound)}  bound: {n_bound}  chords: {len(by_chord)}", file=sys.stderr)


if __name__ == "__main__":
    main()
