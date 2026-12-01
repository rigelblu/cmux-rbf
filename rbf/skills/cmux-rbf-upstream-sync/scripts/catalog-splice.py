#!/usr/bin/env python3
"""Merge Resources/Localizable.xcstrings three-way, as text, one entry at a time (#cm-148.1).

    python3 -I catalog-splice.py [--git-dir D] [--base REV] [--pre REV] [--up REV]
                                 [--path P] [--out FILE]
                                 [--on-both-changed {stop,keep-pre,take-up}] [--on-outside {stop,keep-pre,take-up}]

Reads the catalog at BASE, PRE (the fork) and UP (upstream) from git, and writes the merge to
--out (default $SYNC_W/<--path>, the same catalog it read, never a fixed one). Defaults come from the
sync's exports: SYNC_GIT_DIR, BASE, PRE, UP, SYNC_W.

Why not region by region: git fuses unrelated entries into shared skeletons when two sides add keys
in the same place, and a JSON serializer rewrites tens of thousands of lines (rbf/AGENTS.md). So:

  - start from PRE's file as text; every byte outside the entries it touches stays as it was
  - an entry is one key's text, from its opening quote through its closing brace, so both spellings
    (`"key": {` and `"key" : {`) and both layouts (multi-line, one line) are kept as written
  - each key under "strings" is compared by parsed JSON value, three-way, against BASE:
      upstream added it                          -> UP's entry text goes in beside the key that precedes it in UP's file
      upstream changed it, the fork didn't       -> UP's entry text replaces the fork's
      upstream deleted it, the fork didn't touch -> the entry is removed
      both changed it, differently               -> --on-both-changed decides (see below)
      the fork deleted it                        -> stays deleted

A key both sides touched in conflicting ways (changed differently, added differently, one deleted and the
other changed) and upstream text outside "strings" (`version`, …) each have a policy flag: `stop` (the
default) writes nothing and names the flag to re-run with; `keep-pre` keeps the fork's text; `take-up`
takes upstream's. keep-pre and take-up print every key or part they decided, so a resolver can hand-edit
the result afterwards where neither side is right.

It prints one counts line and checks its own output before writing it: the text parses, no key repeats at
any level, every expected key is present, every key holds the value the rules say. Only then does it write
(a temp file beside --out, renamed over it). Exit codes: 0 written; 1 the self-check failed, nothing written;
2 an input won't parse, or upstream changed the text outside "strings" and --on-outside is `stop`; 3 a key
changed on both sides and --on-both-changed is `stop`, the keys listed. The counts are findings, not targets: never adjust the
script to make a count match.
"""
import argparse
import difflib
import json
import os
import re
import subprocess
import sys

WS = re.compile(r"\s*")
POLICIES = ("stop", "keep-pre", "take-up")
STD_LEAD ="    "  # a key's usual indent; some entries in the file carry a different one, and keep theirs


def die(msg):
    print("catalog-splice: " + msg, file=sys.stderr)
    sys.exit(2)


def git_show(git_dir, rev, path):
    r = subprocess.run(["git", "--git-dir=" + git_dir, "show", rev + ":" + path],
                       capture_output=True)
    if r.returncode != 0:
        die("git show %s:%s failed: %s" % (rev, path, r.stderr.decode("utf-8", "replace").strip()))
    return r.stdout.decode("utf-8")


def parse(text, label):
    """-> (prefix, [(key, lead, entry_text, value)], suffix).

    lead is the spaces from the start of the key's line to the key; prefix ends at the first key's line start.
    Dies unless every entry follows the last one's closing brace after `,` and a newline.
    """
    m = re.search(r'^  "strings" *: *\{', text, re.M)
    if not m:
        die("%s: no top-level \"strings\" object" % label)
    dec = json.JSONDecoder()
    pos = WS.match(text, m.end()).end()
    spans = []
    while text[pos] != "}":
        start = pos
        key, p = dec.raw_decode(text, pos)
        p = WS.match(text, p).end()
        if text[p] != ":":
            die("%s: no colon after key %r" % (label, key))
        p = WS.match(text, p + 1).end()
        val, end = dec.raw_decode(text, p)
        spans.append((key, start, end, val))
        pos = WS.match(text, end).end()
        if text[pos] == ",":
            pos = WS.match(text, pos + 1).end()
        elif text[pos] != "}":
            die("%s: unexpected %r after key %r" % (label, text[pos], key))
    if not spans:
        die("%s: \"strings\" is empty" % label)
    seen = set()
    for key, *_ in spans:
        if key in seen:
            die("%s: key %r appears twice under \"strings\"" % (label, key))
        seen.add(key)
    leads = []
    for i, (key, start, _, _) in enumerate(spans):
        ls = text.rfind("\n", 0, start) + 1
        lead = text[ls:start]
        if lead.strip(" ") != "":
            die("%s: key %r does not start its line" % (label, key))
        leads.append(lead)
        if i and text[spans[i - 1][2]:ls] != ",\n":
            die("%s: entries %r and %r are not joined by a comma and a newline"
                % (label, spans[i - 1][0], key))
    entries = [(k, leads[i], text[s:e], v) for i, (k, s, e, v) in enumerate(spans)]
    return text[:spans[0][1] - len(leads[0])], entries, text[spans[-1][2]:]


def assemble(prefix, entries, suffix):
    """entries: (key, lead, text, ...) in order."""
    return prefix + ",\n".join(e[1] + e[2] for e in entries) + suffix


def count_duplicate_keys(text):
    dups = []

    def hook(pairs):
        seen = set()
        for k, _ in pairs:
            if k in seen:
                dups.append(k)
            seen.add(k)
        return dict(pairs)

    json.loads(text, object_pairs_hook=hook)
    return dups


def main():
    env = os.environ.get
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--git-dir", default=env("SYNC_GIT_DIR"))
    ap.add_argument("--base", default=env("BASE"))
    ap.add_argument("--pre", default=env("PRE"))
    ap.add_argument("--up", default=env("UP"))
    ap.add_argument("--path", default="Resources/Localizable.xcstrings")
    ap.add_argument("--out", default=None)
    ap.add_argument("--on-both-changed", choices=POLICIES, default="stop",
                    help="a key both sides changed: stop (exit 3, nothing written), keep-pre (the fork's text) or "
                         "take-up (upstream's); each key decided is printed")
    ap.add_argument("--on-outside", choices=POLICIES, default="stop",
                    help="upstream changed the text outside \"strings\": stop (exit 2), keep-pre or take-up; "
                         "each part decided is printed")
    a = ap.parse_args()
    if not a.out and env("SYNC_W"):
        a.out = os.path.join(env("SYNC_W"), a.path)  # the same catalog --path names, never a fixed one
    for name in ("git_dir", "base", "pre", "up", "out"):
        if not getattr(a, name):
            die("missing --%s (or its export: SYNC_GIT_DIR, BASE, PRE, UP, SYNC_W)" % name.replace("_", "-"))

    texts = {n: git_show(a.git_dir, r, a.path) for n, r in (("base", a.base), ("pre", a.pre), ("up", a.up))}
    parsed = {n: parse(t, n.upper()) for n, t in texts.items()}
    pre_prefix, pre_entries, pre_suffix = parsed["pre"]
    if assemble(*parsed["pre"]) != texts["pre"]:
        die("PRE's file does not reassemble byte for byte; refusing to touch it")
    # Everything outside "strings" (sourceLanguage, version, …) is PRE's unless told otherwise. An upstream
    # change there would be dropped without a word, so by default it stops the run.
    for part, i in (("before \"strings\"", 0), ("after \"strings\"", 2)):
        if parsed["up"][i] == parsed["base"][i]:
            continue
        shown = [l for l in difflib.unified_diff(parsed["base"][i].splitlines(), parsed["up"][i].splitlines(),
                                                 "BASE", "UP", lineterm="", n=0) if l[0] in "+-" and l[:3] not in ("+++", "---")][:8]
        if a.on_outside == "stop":
            die("upstream changed the catalog's top-level text %s between BASE and UP (%s); nothing written. "
                "Re-run with --on-outside keep-pre (PRE's text) or --on-outside take-up (UP's)"
                % (part, " | ".join(shown)))
        print("catalog-splice: outside \"strings\", %s: %s (%s)"
              % (part, "took UP's text" if a.on_outside == "take-up" else "kept PRE's text", " | ".join(shown)))
        if a.on_outside == "take-up":
            if i == 0:
                pre_prefix = parsed["up"][0]
            else:
                pre_suffix = parsed["up"][2]

    val = {n: {e[0]: e[3] for e in parsed[n][1]} for n in parsed}
    txt = {n: {e[0]: e[2] for e in parsed[n][1]} for n in parsed}
    up_order = [e[0] for e in parsed["up"][1]]

    result = [[k, lead, t] for k, lead, t, _ in pre_entries]
    expected = {k: v for k, _, _, v in pre_entries}  # what each key must hold at the end

    added, changed, deleted, both, text_only = [], [], [], [], []

    def insert_up(k):
        """UP's entry text for k, beside the key that precedes it in UP's file."""
        i = up_order.index(k)
        present = {r[0] for r in result}
        anchor = next((up_order[j] for j in range(i - 1, -1, -1) if up_order[j] in present), None)
        pos = 0 if anchor is None else next(n for n, r in enumerate(result) if r[0] == anchor) + 1
        result.insert(pos, [k, STD_LEAD, txt["up"][k]])
        expected[k] = val["up"][k]

    # upstream added (not in BASE)
    for k in up_order:
        if k in val["base"]:
            continue
        if k in val["pre"]:
            if val["pre"][k] != val["up"][k]:
                both.append((k, "both added it, differently"))
            continue
        insert_up(k)
        added.append(k)

    # keys BASE had
    for k, bv in val["base"].items():
        in_pre, in_up = k in val["pre"], k in val["up"]
        if in_up:
            if txt["up"][k] != txt["base"][k]:
                text_only.append(k)
            if val["up"][k] == bv:
                continue
            if not in_pre:
                both.append((k, "the fork deleted it, upstream changed it"))
            elif val["pre"][k] == bv:
                next(r for r in result if r[0] == k)[2] = txt["up"][k]
                expected[k] = val["up"][k]
                changed.append(k)
            elif val["pre"][k] != val["up"][k]:
                both.append((k, "both changed it, differently"))
        elif in_pre:
            if val["pre"][k] == bv:
                result.remove(next(r for r in result if r[0] == k))
                del expected[k]
                deleted.append(k)
            else:
                both.append((k, "upstream deleted it, the fork changed it"))

    print("catalog-splice: added=%d changed_json=%d changed_text=%d deleted=%d both_changed=%d"
          % (len(added), len(changed), len(text_only), len(deleted), len(both)))
    for label, keys in (("changed", changed), ("deleted", deleted),
                        ("entry text differs between BASE and UP (applied only where the JSON differs too)", text_only)):
        for k in keys:
            print("  %s: %s" % (label, k))
    if both and a.on_both_changed == "stop":
        for k, why in both:
            print("  both changed: %s  (%s)" % (k, why))
        print("catalog-splice: %d key(s) changed on both sides, listed above; nothing written. Re-run with "
              "--on-both-changed keep-pre (the fork's text) or --on-both-changed take-up (upstream's), then "
              "hand-edit any key where neither is right" % len(both), file=sys.stderr)
        sys.exit(3)
    for k, why in both:  # keep-pre leaves PRE's entry as it is; take-up applies UP's
        if a.on_both_changed == "take-up":
            if why.startswith("upstream deleted"):
                result.remove(next(r for r in result if r[0] == k))
                del expected[k]
            elif why.startswith("the fork deleted"):
                insert_up(k)
            else:
                next(r for r in result if r[0] == k)[2] = txt["up"][k]
                expected[k] = val["up"][k]
        print("  both changed: %s  (%s): %s" % (k, why, "took UP's" if a.on_both_changed == "take-up" else "kept PRE's"))

    out_text = assemble(pre_prefix, result, pre_suffix)

    # check our own output
    fails = []
    try:
        dups = count_duplicate_keys(out_text)
    except ValueError as e:
        dups, fails = [], ["output is not JSON: %s" % e]
    if dups:
        fails.append("%d duplicate keys at some level, first: %r" % (len(dups), dups[0]))
    _, got_entries, _ = parse(out_text, "OUTPUT")
    got = {e[0]: e[3] for e in got_entries}
    missing = sorted(set(expected) - set(got))
    extra = sorted(set(got) - set(expected))
    wrong = sorted(k for k in expected if k in got and got[k] != expected[k])
    if missing:
        fails.append("%d expected keys missing, first: %r" % (len(missing), missing[0]))
    if extra:
        fails.append("%d keys present that should not be, first: %r" % (len(extra), extra[0]))
    if wrong:
        fails.append("%d keys hold the wrong value, first: %r" % (len(wrong), wrong[0]))
    if len(got_entries) != len(expected):
        fails.append("entry count %d, expected %d" % (len(got_entries), len(expected)))
    print("catalog-splice: check: %d keys, duplicate keys %d, missing %d, extra %d, wrong value %d"
          % (len(got_entries), len(dups), len(missing), len(extra), len(wrong)))
    if fails:
        for f in fails:
            print("catalog-splice: FAIL: " + f, file=sys.stderr)
        print("catalog-splice: nothing written", file=sys.stderr)
        sys.exit(1)
    # the result passed its own checks: write beside the output, then rename over it
    tmp = a.out + ".splice-tmp"
    with open(tmp, "wb") as f:
        f.write(out_text.encode("utf-8"))
    os.replace(tmp, a.out)


if __name__ == "__main__":
    main()
