#!/usr/bin/env python3
"""fork-caller-sweep.py --base B --pre P --merged M [--moved TSV] [--ledger TSV]

Scenario 4 of cm-142's brief: nothing the fork added lost its file, its targets or its callers. Run as
  python3 $SYNC_TOOLS/fork-caller-sweep.py --base b685a275c2e4 --pre $PRE --merged ${MERGED:?} \
      --moved $T/moved-map.tsv --ledger $T/resolution-ledger.tsv | tail -1

The rules it implements, 13_design-technical-system.md:107-111 ("Caller sweep"):
  "for each of the 861 files the fork added (on `ee0dc596698f`, `measure/tip-ee0dc596698f-3167a90f59ad/fork-added.txt`):
  - missing: it exists on `$MERGED`, at the same or moved path
  - built differently: the set of targets that compile it is the same on `$PRE` and `$MERGED`. For an app file, the
    targets whose `PBXSourcesBuildPhase` lists it in `project.pbxproj`. For a package file, the target folder under
    `Sources/` it sits in
  - lost callers: for each type or function it declares, the count of references outside its own file is not lower
    on `$MERGED`, or a ledger row explains it
  - left behind: for each moved file, the old path is gone and the new path exists"
And 16_verification.md:101 (Scenario 4): "the sweep's last line reads `missing files: 0  built differently: 0  lost
callers: 0  left behind: 0`, or each non-zero entry has a ledger row and the line ends `unexplained: 0`".

The fork-added files are `git diff --name-only --no-renames --diff-filter=A B P` (861 on ee0dc596698f).
Output: one line per finding, `<kind><TAB><path><TAB><detail>`:
  missing file       <path>          -
  built differently  <path>          pre=<targets> merged=<targets>
  lost callers       <path>          <name> pre=<refs> merged=<refs> declared-in=<files on --pre declaring it>
  left behind        <old path>      old present=<y|n> new present=<y|n> (<new path>)
then the last line `missing files: a  built differently: b  lost callers: c  left behind: d`, and with --ledger
`  unexplained: n` on the same line.

Choices where the brief is silent (CONTROLS.md lists them):
  - declarations read: Swift `class|struct|enum|protocol|actor|typealias|func NAME` (not `extension`, which declares
    nothing new), Python `def|class NAME`, shell `NAME() {` / `function NAME`, TS/JS `function|class NAME` and
    `const NAME =`. Names of 3 characters or fewer are skipped (`get`, `run`: their counts carry no signal), and a
    short stoplist (`this`, `self`, `init`, `body`, …)
  - a name many files declare (`resolve`, `menu`) is still checked, as the rule says, so one lost `resolve` lists
    every fork file declaring it; `declared-in=` says how many files declare it, so a reader can read those
    together. `--unique-names` checks only names one file declares: not the brief's rule, offered for triage
  - a reference is any whole-word occurrence of the name in a code file (.swift .m .mm .h .c .cpp .py .sh .zsh .bash
    .ts .tsx .js .mjs .go .rs .zig; JSON, plists and Markdown are not read); "outside its own file" excludes the file at its
    path on that tree (moved path on the merge)
  - a package file's target is `<package dir>:<Sources|Tests>/<target folder>`. A file under neither the app's build
    phases nor a package target has the empty set, so it compares equal
  - `left behind` is checked for every row of --moved. Without --moved it checks nothing
  - a ledger `line` row settles a finding when its path is the listed path and its `line or hunk` column is the
    finding's kind (`missing file`, `built differently`, `left behind`) or, for lost callers, the name; a `rule` row
    whose path is a prefix of the listed path settles it too
  - a project.pbxproj that does not parse (a conflict marker left in it) stops the run with exit 2
"""
import argparse, os, re, subprocess, sys
from collections import Counter, defaultdict

G = os.environ.get("SYNC_GIT_DIR") or sys.exit('set SYNC_GIT_DIR: export SYNC_GIT_DIR="$(jj --ignore-working-copy git root)"')
PBX = "cmux.xcodeproj/project.pbxproj"
CODE_EXT = (".swift", ".m", ".mm", ".h", ".c", ".cpp", ".py", ".sh", ".zsh", ".bash", ".ts", ".tsx", ".js", ".mjs",
            ".go", ".rs", ".zig")
STOP = {"this", "self", "super", "init", "main", "body", "description", "true", "false", "null", "none"}
WORD = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")
DECL = {
    ".swift": re.compile(r"\b(?:class|struct|enum|protocol|actor|typealias|func)\s+([A-Za-z_][A-Za-z0-9_]*)"),
    ".py": re.compile(r"^\s*(?:def|class)\s+([A-Za-z_][A-Za-z0-9_]*)", re.M),
    ".sh": re.compile(r"^\s*(?:function\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*\(\)\s*\{", re.M),
    ".ts": re.compile(r"\b(?:function|class)\s+([A-Za-z_][A-Za-z0-9_]*)|\bconst\s+([A-Za-z_][A-Za-z0-9_]*)\s*="),
}
DECL[".zsh"] = DECL[".bash"] = DECL[".sh"]
DECL[".tsx"] = DECL[".js"] = DECL[".mjs"] = DECL[".ts"]


def rule_applies(col4, check):
    """A `rule` row whose `line or hunk` starts `checks: S3 S14 …` covers only those checks; one without it covers
    every check. So the Bonsplit rule (checks: S3 S14) leaves S18's own Bonsplit run alone (2026-11-23)."""
    m = re.match(r"\s*checks:\s*([S0-9 ,]+)", col4 or "")
    return True if not m else check in re.findall(r"S\d+", m.group(1))


def git(*a, ok_fail=False, binary=False):
    r = subprocess.run(["git", f"--git-dir={G}", *a], capture_output=True,
                       env=dict(os.environ, GIT_LITERAL_PATHSPECS="1"))
    if r.returncode:
        if ok_fail:
            return None
        sys.exit(f"git {' '.join(a[:6])}: {r.stderr.decode(errors='replace')}")
    return r.stdout if binary else r.stdout.decode("utf-8", "replace")


def ls_tree(rev):
    """{path: (mode, sha, size)} for blobs."""
    out = {}
    for l in git("-c", "core.quotePath=false", "ls-tree", "-r", "-l", "-z", rev).split("\0"):
        if not l:
            continue
        meta, path = l.split("\t", 1)
        mode, kind, sha, size = meta.split()
        if kind == "blob":
            out[path] = (mode, sha, int(size) if size != "-" else 0)
    return out


def read_blobs(shas):
    """{sha: text} through one cat-file --batch."""
    shas = list(dict.fromkeys(shas))
    if not shas:
        return {}
    p = subprocess.run(["git", f"--git-dir={G}", "cat-file", "--batch"], input=("\n".join(shas) + "\n").encode(),
                       capture_output=True, check=True)
    data, pos, out = p.stdout, 0, {}
    for sha in shas:
        nl = data.index(b"\n", pos)
        head = data[pos:nl].split()
        pos = nl + 1
        if len(head) < 3 or head[1] == b"missing":
            continue
        n = int(head[2])
        out[sha] = data[pos:pos + n].decode("utf-8", "replace")
        pos += n + 1
    return out


# --- project.pbxproj: a minimal OpenStep parser (the approach of $T/tools-set/pbxlib.py) ---
TOK = re.compile(r'(?P<ws>\s+)|(?P<comment>/\*.*?\*/|//[^\n]*)|(?P<string>"(?:\\.|[^"\\])*")|'
                 r'(?P<punct>[{}=;(),])|(?P<word>[^\s{}=;(),"]+)', re.DOTALL)


def pbx_parse(text):
    toks = []
    for m in TOK.finditer(text):
        k = m.lastgroup
        if k in ("ws", "comment"):
            continue
        v = m.group()
        if k == "string":
            v = v[1:-1]
        toks.append((k, v))
    pos = 0

    def val():
        nonlocal pos
        k, v = toks[pos]
        if (k, v) == ("punct", "{"):
            pos += 1
            d = {}
            while toks[pos] != ("punct", "}"):
                key = toks[pos][1]; pos += 1
                if toks[pos] != ("punct", "="):
                    raise ValueError(f"expected = near token {pos}")
                pos += 1
                d[key] = val()
                if toks[pos] != ("punct", ";"):
                    raise ValueError(f"expected ; near token {pos}")
                pos += 1
            pos += 1
            return d
        if (k, v) == ("punct", "("):
            pos += 1
            arr = []
            while toks[pos] != ("punct", ")"):
                arr.append(val())
                if toks[pos] == ("punct", ","):
                    pos += 1
            pos += 1
            return arr
        pos += 1
        return v

    return val()


def app_targets(rev):
    """{full path: set(target names whose PBXSourcesBuildPhase lists it)}."""
    text = git("show", f"{rev}:{PBX}", ok_fail=True)
    if text is None:
        sys.exit(f"error: no {PBX} on {rev}")
    if re.search(r"^(<<<<<<<|>>>>>>>|%%%%%%%|\+\+\+\+\+\+\+) ", text, re.M):
        sys.exit(f"error: {PBX} on {rev} holds a conflict marker")
    try:
        root = pbx_parse(text)
    except (ValueError, IndexError) as e:
        sys.exit(f"error: {PBX} on {rev} does not parse: {e}")
    objs = root["objects"]
    full = {}

    def join(prefix, o):
        tree, path = o.get("sourceTree", "<group>"), o.get("path")
        if tree == "<group>":
            return prefix if path is None else (f"{prefix}/{path}" if prefix else path)
        if tree == "SOURCE_ROOT":
            return path or ""
        return f"${tree}/{path}"

    def walk(gid, prefix):
        g = objs[gid]
        p = join(prefix, g)
        for c in g.get("children", []):
            o = objs.get(c)
            if o is None:
                continue
            if o.get("isa") in ("PBXGroup", "PBXVariantGroup"):
                walk(c, p)
            else:
                full[c] = join(p, o)

    walk(objs[root["rootObject"]]["mainGroup"], "")
    out = defaultdict(set)
    for tid, t in objs.items():
        if t.get("isa") not in ("PBXNativeTarget", "PBXAggregateTarget"):
            continue
        for ph in t.get("buildPhases", []):
            if objs.get(ph, {}).get("isa") != "PBXSourcesBuildPhase":
                continue
            for bf in objs[ph].get("files", []):
                ref = objs.get(bf, {}).get("fileRef")
                if ref in full:
                    out[os.path.normpath(full[ref])].add(t.get("name", tid))
    return out


def pkg_target(path):
    m = re.match(r"^(Packages/[^/]+/[^/]+)/(Sources|Tests)/([^/]+)/", path)
    return {f"{m.group(1)}:{m.group(2)}/{m.group(3)}"} if m else set()


def ext(path):
    e = os.path.splitext(path)[1]
    return e


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--base", required=True); ap.add_argument("--pre", required=True)
    ap.add_argument("--merged", required=True); ap.add_argument("--moved"); ap.add_argument("--ledger")
    ap.add_argument("--unique-names", action="store_true",
                    help="check only names that one file on --pre declares (not the brief's rule; see CONTROLS.md)")
    a = ap.parse_args()
    moved = {}
    if a.moved:
        for l in open(a.moved):
            if "\t" in l:
                o, n = l.rstrip("\n").split("\t")[:2]
                moved[o] = n
    added = [p for p in git("-c", "core.quotePath=false", "diff", "--name-only", "--no-renames", "--diff-filter=A",
                            "-z", a.base, a.pre).split("\0") if p]
    pre_tree, m_tree = ls_tree(a.pre), ls_tree(a.merged)
    findings = []

    def at_merge(p):
        return moved.get(p, p)

    # missing
    for p in added:
        if at_merge(p) not in m_tree:
            findings.append(("missing file", p, "-", "missing file"))
    # built differently
    pre_app, m_app = app_targets(a.pre), app_targets(a.merged)
    for p in added:
        q = at_merge(p)
        tp = pre_app.get(p, set()) | pkg_target(p)
        tm = m_app.get(q, set()) | pkg_target(q)
        if q in m_tree and tp != tm:
            findings.append(("built differently", p, f"pre={','.join(sorted(tp)) or '-'} "
                                                     f"merged={','.join(sorted(tm)) or '-'}", "built differently"))
    # lost callers
    decl_files = [p for p in added if ext(p) in DECL and p in pre_tree]
    texts = read_blobs(pre_tree[p][1] for p in decl_files)
    names_of = {}
    for p in decl_files:
        rx = DECL[ext(p)]
        ns = set()
        for m in rx.finditer(texts.get(pre_tree[p][1], "")):
            n = next(g for g in m.groups() if g)
            if len(n) > 3 and n not in STOP:
                ns.add(n)
        names_of[p] = ns
    wanted = set().union(*names_of.values()) if names_of else set()

    def ref_counts(tree):
        files = [p for p, (mode, sha, size) in tree.items() if p.endswith(CODE_EXT) and size < 4_000_000]
        blobs = read_blobs(tree[p][1] for p in files)
        total, per_file = Counter(), {}
        for p in files:
            c = Counter(t for t in WORD.findall(blobs.get(tree[p][1], "")) if t in wanted)
            if c:
                per_file[p] = c
                total.update(c)
        return total, per_file, files, blobs

    pre_total, pre_pf, pre_files, pre_blobs = ref_counts(pre_tree)
    m_total, m_pf, _, _ = ref_counts(m_tree)
    declared_in = Counter()  # how many files on --pre declare each name: 1 means the name is the fork file's own
    for p in pre_files:
        rx = DECL.get(ext(p))
        if rx is None:
            continue
        seen = set()
        for m in rx.finditer(pre_blobs.get(pre_tree[p][1], "")):
            n = next((g for g in m.groups() if g), None)
            if n in wanted:
                seen.add(n)
        declared_in.update(seen)
    for p in decl_files:
        q = at_merge(p)
        for n in sorted(names_of[p]):
            before = pre_total[n] - pre_pf.get(p, Counter())[n]
            after = m_total[n] - m_pf.get(q, Counter())[n]
            if after < before and not (a.unique_names and declared_in[n] > 1):
                findings.append(("lost callers", p, f"{n} pre={before} merged={after} declared-in={declared_in[n]}", n))
    # left behind
    for o, n in sorted(moved.items()):
        if o in m_tree or n not in m_tree:
            findings.append(("left behind", o, f"old present={'y' if o in m_tree else 'n'} "
                                               f"new present={'y' if n in m_tree else 'n'} ({n})", "left behind"))
    rows, rules, named = defaultdict(set), [], set()
    if a.ledger:
        if os.path.exists(a.ledger):
            for l in open(a.ledger):
                c = l.rstrip("\n").split("\t")
                if len(c) >= 4 and c[1] == "line":
                    rows[c[2]].add(" ".join(c[3].split()))
                elif len(c) >= 4 and c[1] == "rule" and re.match(r"\s*checks:\s*S4\b.*?—[^:]*:", c[3]):
                    # a named S4 rule (2026-11-23): `checks: S4 — <category>: name@path, …` covers exactly those
                    # (name, declaring file) findings, never a path prefix
                    named.update(tuple(x.strip().split("@", 1)) for x in c[3].split(":", 2)[-1].split(",")
                                 if "@" in x)
                elif len(c) >= 3 and c[1] == "rule" and c[2] and rule_applies(c[3] if len(c) > 3 else "", "S4"):
                    rules.append(c[2])
        else:
            print(f"warning: no ledger at {a.ledger}; every finding is unexplained", file=sys.stderr)
    counts, unexplained = Counter(), 0
    for kind, p, detail, key in findings:
        counts[kind] += 1
        q = at_merge(p)
        if not (key in rows.get(p, ()) or key in rows.get(q, ()) or any(p.startswith(r) for r in rules)
                or (key, p) in named):
            unexplained += 1
        print(f"{kind}\t{p}\t{detail}")
    print(f"fork-added files: {len(added)}  with declarations: {len(decl_files)}  names: {len(wanted)}",
          file=sys.stderr)
    last = (f"missing files: {counts['missing file']}  built differently: {counts['built differently']}"
            f"  lost callers: {counts['lost callers']}  left behind: {counts['left behind']}")
    if a.ledger:
        last += f"  unexplained: {unexplained}"
    print(last)
    if not added:
        print("error: no fork-added files read; check --base and --pre", file=sys.stderr)
        sys.exit(2)


if __name__ == "__main__":
    main()
