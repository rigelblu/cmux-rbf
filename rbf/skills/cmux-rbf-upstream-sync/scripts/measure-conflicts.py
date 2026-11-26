#!/usr/bin/env python3
"""Per conflicted path of a trial merge: its kind, the regions and lines inside git's conflict
markers in the merged tree, and the fork features (#cm-N in fork commit messages) that touched it.
usage: measure-conflicts.py <git-dir> <base> <pre> <merged-tree> <paths-file> <out-tsv> <out-json>
  base         the fork point (merge base of pre and the upstream target)
  pre          the fork before the sync
  merged-tree  the tree `git merge-tree --write-tree` printed (holds the conflict markers)
  paths-file   one conflicted path per line
Writes out-tsv (kind, regions, lines, path, features) and out-json ({path: {features, fork_commits}}),
the same shapes as the 2026-11-16 conflict-regions.tsv and conflict-feature-map.json, and prints
one summary line that always states how many paths it read.
"""
import json, re, subprocess, sys

G, base, pre, tree, paths_file, out_tsv, out_json = sys.argv[1:8]
TAG = re.compile(r"\bcm-(\d+)")
PROJECT = ("cmux.xcodeproj/project.pbxproj", "Resources/Localizable.xcstrings",
           "cmux.xcworkspace/contents.xcworkspacedata")


def git(*a):
    return subprocess.run(["git", "--git-dir", G, *a], capture_output=True)


def is_gitlink(path):
    for rev in (pre, tree):
        out = git("ls-tree", rev, "--", path).stdout.decode()
        if out.startswith("160000 "):
            return True
    return False


def kind(p):
    if is_gitlink(p):
        return "gitlink"
    if p.startswith(".github/"):
        return "workflow/ci"
    if p.startswith("web/messages/") and p.endswith(".json"):
        return "web catalog"
    if p.startswith("web/"):
        return "web"
    if p in PROJECT or p.endswith("Package.resolved"):
        return "project/tool"
    if (p.startswith(("cmuxTests/", "cmuxUITests/", "cmuxCLITests/", "tests/"))
            or (p.startswith("Packages/") and "/Tests/" in p)):
        return "tests"
    if p.startswith(("docs/", "skills/", ".claude/")) or p in ("CLAUDE.md", "AGENTS.md"):
        return "agent docs"
    if p.startswith("CLI/"):
        return "cli source"
    if p.startswith("Packages/"):
        return "package source"
    if p.startswith("Sources/"):
        return "app source"
    if p.startswith(("scripts/", "Resources/")) or ("/" not in p and p.startswith(".")):
        return "scripts/resources"
    return "other"


def regions(p):
    r = git("cat-file", "-p", f"{tree}:{p}")
    if r.returncode != 0:
        return 0, 0
    n = inside = 0
    depth = False
    for line in r.stdout.decode("utf-8", "replace").split("\n"):
        if line.startswith("<<<<<<< "):
            n += 1
            depth = True
        if depth:
            inside += 1
        if line.startswith(">>>>>>> "):
            depth = False
    return n, inside


def features(p):
    # subject lines only: the fork tags a commit `(#cm-N)` there, and bodies name other
    # features in passing (body tags gave 80 features on the 2026-11-16 pair, subjects 59)
    r = git("log", "--format=%s%x00", f"{base}..{pre}", "--", p)
    msgs = [m for m in r.stdout.decode("utf-8", "replace").split("\0") if m.strip()]
    tags = sorted({int(m) for msg in msgs for m in TAG.findall(msg)})
    return [f"cm-{t}" for t in tags], len(msgs)


paths = [l.rstrip("\n") for l in open(paths_file) if l.strip()]
rows, fmap = [], {}
for p in paths:
    k = kind(p)
    n, inside = (0, 0) if k == "gitlink" else regions(p)
    feats, commits = features(p)
    fmap[p] = {"features": feats, "fork_commits": commits}
    rows.append((k, n, inside, p, ",".join(feats)))
with open(out_tsv, "w") as f:
    f.write("kind\tregions\tlines\tpath\tfeatures\n")
    for r in rows:
        f.write("\t".join(str(x) for x in r) + "\n")
with open(out_json, "w") as f:
    json.dump(fmap, f, indent=1, sort_keys=True)
feat_count = {}
for v in fmap.values():
    for t in v["features"]:
        feat_count[t] = feat_count.get(t, 0) + 1
top = sorted(feat_count.items(), key=lambda kv: (-kv[1], int(kv[0][3:])))[:10]
print(f"paths read: {len(paths)}; regions: {sum(r[1] for r in rows)}; lines inside markers: "
      f"{sum(r[2] for r in rows)}; features touching a conflicted path: {len(feat_count)}; "
      f"top: {' '.join(f'{k} {v}' for k, v in top)}")
