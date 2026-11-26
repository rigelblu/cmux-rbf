#!/usr/bin/env python3
"""compare-state.py <before.json> <after.json>

Scenarios 13 and 40 of cm-142's brief: the workspaces an app saved are the workspaces it shows after. Run as
  python3 $SYNC_TOOLS/compare-state.py $T/state-before.json $T/state-after.json          (Scenario 13, steps 3a, 5, 7)
  python3 $SYNC_TOOLS/compare-state.py $T/s40-before.json $T/s40-after.json              (Scenario 40)
What it implements:
  - 16_verification.md:212 (Scenario 13): "the synced app's workspace list matches the staged one: same ids, names,
    groups, colors, statuses and order, in both windows"; step 3: "Save the state: `list-windows --json`, then
    `workspace list --window <id> --json` for each window, into `$T/state-before.json`, and `workspace-group list
    --json` beside it"; step 7: "expecting only the renamed workspace to differ"
  - 16_verification.md:832-833 (Scenario 40): "`compare-state.py` reports the same windows, and in each the same
    workspace ids, titles, colors, pinned flags and order"; "`for w in …; do "$DCLI" --socket $S workspace list
    --window "$w" --json; done > $T/s40-before.json`" ... "matching windows by their order in `list-windows`"

Input: each file is one or more JSON documents written one after another (what the loops above produce). Each
document is classed by its shape:
  windows     a list of objects with `workspace_count` (`list-windows --json`)
  workspaces  an object with `workspaces` (`workspace list --window <id> --json`, i.e. `workspace.list`)
  groups      an object with `groups`, or a list of objects with `member_workspace_ids` (`workspace-group list --json`)
A groups document may also sit in a file "beside" the state file: `<stem>.groups.json` or `<stem>-groups.json`;
when one exists it is read too.
Windows are matched by id when both files hold a `list-windows` document (since 2026-11-24: their order flips on a
relaunch); otherwise by order, the n-th workspaces document of one file against the n-th of the other.

What it compares, per window: the workspace ids in order, and per workspace `title`, `custom_title`, `description`,
`custom_color`, `pinned`, and every field whose name holds `status` or `group` (`workspace.list` carries no status on
ee0dc596698f; a status field the synced app adds is compared once it is there). Per group: `name`, `custom_color`,
`is_collapsed`, `is_pinned`, `parent_group_id`, `member_workspace_ids` in order, `icon_symbol`. Window ids and
`selected`, `ref`, `listening_ports`, `current_directory` and the `latest_*` fields are not compared: they change
with use or between apps.

Prints one line per difference, then the last line `windows: <n>  workspaces: <m>  groups: <g>  differences: <d>`.
Fail-closed choices (CONTROLS.md lists them): a document kind one file has and the other lacks, a different number of
windows, a file with no workspaces document, and a document that does not parse are each a difference; an empty or
unparsable file exits 2. Exit 0 only with 0 differences.
"""
import json, os, sys

WS_KEYS = ("title", "custom_title", "description", "custom_color", "pinned")
GROUP_KEYS = ("name", "custom_color", "is_collapsed", "is_pinned", "parent_group_id", "member_workspace_ids",
              "icon_symbol",
              # cm-142.1 (2026-11-24): upstream #15892 changed how groups anchor; compare the anchor itself, not only
              # that its workspace is present. The ref form is left out: it renumbers across a launch.
              "anchor_workspace_id", "anchor_workspace_is_generated", "anchor_workspace_provenance")


def docs(path):
    text = open(path).read()
    dec, pos, out = json.JSONDecoder(), 0, []
    while True:
        while pos < len(text) and text[pos].isspace():
            pos += 1
        if pos >= len(text):
            break
        try:
            obj, pos = dec.raw_decode(text, pos)
        except json.JSONDecodeError as e:
            print(f"compare-state: {path} does not parse at {pos}: {e}", file=sys.stderr)
            sys.exit(2)
        out.append(obj)
    if not out:
        print(f"compare-state: {path} holds no JSON", file=sys.stderr)
        sys.exit(2)
    return out


def classify(path):
    kinds = {"windows": [], "workspaces": [], "groups": []}
    stem = os.path.splitext(path)[0]
    extra = [p for p in (stem + ".groups.json", stem + "-groups.json") if os.path.exists(p)]
    for p in [path] + extra:
        for d in docs(p):
            if isinstance(d, dict) and "workspaces" in d:
                kinds["workspaces"].append(d["workspaces"])
            elif isinstance(d, dict) and "groups" in d:
                kinds["groups"].append(d["groups"])
            elif isinstance(d, dict) and "windows" in d:
                kinds["windows"].append(d["windows"])
            elif isinstance(d, list) and d and all(isinstance(x, dict) and "member_workspace_ids" in x for x in d):
                kinds["groups"].append(d)
            elif isinstance(d, list) and all(isinstance(x, dict) and "workspace_count" in x for x in d):
                kinds["windows"].append(d)
            else:
                kinds.setdefault("unknown", []).append(d)
    return kinds


def require_group_ids(path, kinds):
    # cm-142.1 (conductor, 2026-11-23): `workspace-group list --json` without the global `--id-format both` carries refs
    # only, no `id` and no `member_workspace_ids`. Every group then keys on None and collapses to one, and a dropped
    # member reads `differences: 0` (measured on Tom's 11 groups, scenarios/human/stage/refs/). Refuse such a file.
    for doc in kinds["groups"]:
        for g in doc:
            missing = [k for k in ("id", "member_workspace_ids") if k not in g]
            if missing:
                print(f"compare-state: {path}: group {g.get('name')!r} has no {' or '.join(missing)}: save it with "
                      f"`--id-format both workspace-group list --json`; a refs-only group list can't be compared",
                      file=sys.stderr)
                sys.exit(2)


def ws_fields(w):
    out = {k: w.get(k) for k in WS_KEYS}
    for k, v in w.items():
        if "status" in k or "group" in k:
            out[k] = v
    return out


def main():
    if len(sys.argv) != 3:
        sys.exit("usage: compare-state.py <before.json> <after.json>")
    b, a = classify(sys.argv[1]), classify(sys.argv[2])
    require_group_ids(sys.argv[1], b)
    require_group_ids(sys.argv[2], a)
    diffs = []
    for kind in ("windows", "workspaces", "groups", "unknown"):
        if bool(b.get(kind)) != bool(a.get(kind)):
            diffs.append(f"{kind}: in {'before' if b.get(kind) else 'after'} only")
    if not b["workspaces"]:
        diffs.append("before: no workspaces document")
    if len(b["workspaces"]) != len(a["workspaces"]):
        diffs.append(f"windows: before {len(b['workspaces'])} after {len(a['workspaces'])}")
    if b["windows"] and a["windows"] and len(b["windows"][0]) != len(a["windows"][0]):
        diffs.append(f"list-windows: before {len(b['windows'][0])} after {len(a['windows'][0])}")
    # cm-142.1 (conductor, 2026-11-24 03:4x): pair windows by id, not by their place in `list-windows`. S13's unlock-chain
    # run measured the order flipping on a relaunch (A99A…, 80ED… came back as 80ED…, A99A…, each with the same 4
    # workspaces), which read as 16 differences. A window keeps its id across a relaunch, the control→merge copy and back.
    # The n-th workspaces document belongs to the n-th window of the same file's list-windows (the save loops in that
    # order). Without a list-windows document in both files, order pairing stays, and it says so.
    pairs = list(zip(b["workspaces"], a["workspaces"]))
    labels = [str(i) for i in range(1, len(pairs) + 1)]
    wb_ids = [w.get("id") for w in b["windows"][0]] if b["windows"] else []
    wa_ids = [w.get("id") for w in a["windows"][0]] if a["windows"] else []
    if (wb_ids and wa_ids and len(wb_ids) == len(b["workspaces"]) and len(wa_ids) == len(a["workspaces"])
            and None not in wb_ids and None not in wa_ids):
        if set(wb_ids) == set(wa_ids):
            by_id_a = dict(zip(wa_ids, a["workspaces"]))
            pairs = [(wsb, by_id_a[wid]) for wid, wsb in zip(wb_ids, b["workspaces"])]
            labels = [wid[:8] for wid in wb_ids]
        else:
            diffs.append(f"window ids: before {sorted(wb_ids)} after {sorted(wa_ids)} (paired by order)")
    else:
        print("compare-state: windows paired by order (no list-windows document in both files)", file=sys.stderr)
    n_ws = 0
    for i, (wb, wa) in zip(labels, pairs):
        ib, ia = [w.get("id") for w in wb], [w.get("id") for w in wa]
        n_ws += len(wb)
        for x in [x for x in ib if x not in ia]:
            diffs.append(f"window {i}: workspace {x} missing after")
        for x in [x for x in ia if x not in ib]:
            diffs.append(f"window {i}: workspace {x} new after")
        common_b, common_a = [x for x in ib if x in ia], [x for x in ia if x in ib]
        if common_b != common_a:
            diffs.append(f"window {i}: order before {common_b} after {common_a}")
        by_a = {w.get("id"): w for w in wa}
        for w in wb:
            if w.get("id") not in by_a:
                continue
            fb, fa = ws_fields(w), ws_fields(by_a[w.get("id")])
            for k in sorted(set(fb) | set(fa)):
                if fb.get(k) != fa.get(k):
                    diffs.append(f"window {i}: workspace {w.get('id')} {k}: {fb.get(k)!r} -> {fa.get(k)!r}")
    gb = {g.get("id"): g for doc in b["groups"] for g in doc}
    ga = {g.get("id"): g for doc in a["groups"] for g in doc}
    for gid in sorted(set(gb) | set(ga), key=str):
        if gid not in ga:
            diffs.append(f"group {gid}: missing after"); continue
        if gid not in gb:
            diffs.append(f"group {gid}: new after"); continue
        for k in GROUP_KEYS:
            if gb[gid].get(k) != ga[gid].get(k):
                diffs.append(f"group {gid} {k}: {gb[gid].get(k)!r} -> {ga[gid].get(k)!r}")
    for d in diffs:
        print(d)
    print(f"windows: {len(b['workspaces'])}  workspaces: {n_ws}  groups: {len(gb)}  differences: {len(diffs)}")
    sys.exit(0 if not diffs else 1)


if __name__ == "__main__":
    main()
