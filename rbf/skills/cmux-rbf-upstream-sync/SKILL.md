---
name: cmux-rbf-upstream-sync
description: Take upstream cmux's newer code into cmux-rbf as one merge commit, without losing a fork feature. Use when planning, measuring or running an upstream sync, or before any merge or rebase onto upstream
argument-hint: id:<sync feature id> target:[release | tip | <upstream rev>]
---
Set `$SYNC_ID` = `$0` (default: the sync's own ship-plan id, a new one per sync), `$TARGET` = `$1` (default: ask Tom)
- `release` is upstream's newest release tag, `tip` is upstream `main`'s tip, and any other value is that commit
- A `$TARGET` in the invocation is Tom's pick. Unset, step 1 measures the newest release and the tip, and asks him

A sync fails silently. Fork lines vanish from files that merged without a conflict, a fork rule stops holding on upstream's new code path, and the app still builds. So most of this skill is checking, not merging.

Each sync is its own feature, with its own brief, run through the session lifecycle like any other. This skill holds what one sync hands the next: the shape, the rules, the steps, the tools, and `references/what-to-keep.md`, where each fork feature writes what a sync must keep.

`cm-142`'s brief is the worked example, with every command written out: `rb-drive/projects/v0.x/06_plan-execute/cm-142-feat-upstream-fixes-since-september/`, above all `13_design-technical-system.md` (*System components*, *Flow through the system*) and `16_verification.md`.

# 🔵⋯ What a sync is in this fork
- **One merge commit.** Its first parent is the fork side, `$PRE`, its second the upstream commit. `$PRE` is `main`, unless Tom's everyday app runs an unmerged line above `main`: then it is that line's tip (`cm-148`: `cm-97.3`'s), because a sync built on `main` drops the stack his app runs (#cm-148.1). It rewrites nothing already pushed, so every SHA a brief or the changelog cites still resolves. It records upstream as an ancestor, so the next sync measures from it
- **Never a rebase of pushed fork commits, never a force-push.** jj refuses to rewrite `main` unless told `--ignore-immutable`; never pass it in a sync. The fork's old `rbf/scripts/upstream-sync.sh` did, and was retired on 2026-11-26 for it
- **The last sync point is the upstream commit the last sync took: the second parent of the newest `sync |` merge on `main`.** On 2026-11-29 that was `e151175863`'s, `3167a90f59ad`, `cm-142`'s pin; *Set up* finds it. A PR's merge commit sits above the sync's, so the newest merge is the wrong one
  - **Not `git merge-base main upstream/main`:** it agrees only while the last sync took upstream `main`. A release cut off `main` (`v0.65.2.2` is one) isn't on `upstream/main`, so after a sync onto one the merge base drops that release's own commits, and every tool counts them as fork changes
- **The target is Tom's call, every sync.** `cm-97` took upstream's release `v0.64.25`. `cm-142` took upstream `main` at `3167a90f59ad`, because no release was newer than one the tip already carried
- **One sync merges one upstream commit.** A newer one is the next sync, unless Tom re-targets this one, as he did `cm-142` before its build

# 🔵⋯ Before the first step
- Read `references/what-to-keep.md` whole: what each fork feature needs kept, and the last sync's rulings. Its newest *Where the next sync starts* says where this one starts
- Read `rbf/AGENTS.md`'s *Build landmines*, *Traps a build, test or install run hits* and *Known base reds*
- **Ask Tom, this sync, for each word that widens what you may do:** push, PR, merge, the GitHub Actions setting, and any install into his everyday app. A yes from an earlier sync doesn't carry over
- **GitHub Actions is off for `rigelblu/cmux-rbf` before any push,** and stays off until `rbf/scripts/disarm-workflows.py` has run on the sync's line (Tom, 2026-11-16). Save the setting before changing it: `gh api repos/rigelblu/cmux-rbf/actions/permissions > $SYNC_T/policy-actions-before.json`
- **Fetch narrowly, never `jj git fetch` of `origin`,** which deletes merged branches and abandons their commits
  - `git --git-dir=$SYNC_GIT_DIR fetch --no-tags origin main`
  - `git --git-dir=$SYNC_GIT_DIR fetch --no-tags --no-recurse-submodules upstream main`
  - a release tag by name, before step 1 measures it: `REL=$(gh api repos/manaflow-ai/cmux/releases/latest --jq .tag_name)` names the newest published release (`v0.65.2.2` on 2026-11-30), then `git --git-dir=$SYNC_GIT_DIR fetch --no-tags --no-recurse-submodules upstream "refs/tags/$REL:refs/tags/$REL"` (#cm-148.1)
    - Don't sort the tags by version name: `ls-remote --sort=-v:refname` picked `v1.38.1`, a 2026-02-18 tag 21,252 commits behind the sync point, because tag names don't follow the release order
  - then `jj -R $SYNC_W git import`, and log the operation: jj books an import to whichever workspace runs the next command
- **Log every jj write's operation id to `$SYNC_T/ops.txt`, and undo with `jj op revert <id>`.** `jj op restore` rolls back every session's operations, so it never runs beside a live session
- **Leave the shared ghostty checkout alone until landing.** Every jj workspace's `ghostty` links to `<default checkout>/ghostty`. `dev.sh` refuses to build a tree whose recorded ghostty isn't that checkout's commit, so moving it stops Tom's builds

# 🔵⋯ Set up
Pick the sync's work folder on the drive, and export the values the tools read. Write them to `$SYNC_T/sync.env` and source it in every shell the sync uses:
```sh
export SYNC_ID=<the sync's feature id>                           # names the test tab, the workspace title and the tagged apps
export SYNC_T=/Volumes/tom-ssd/tmp/$SYNC_ID                      # ledger, lists, logs, outputs; never the repo
export SYNC_GIT_DIR="$(jj --ignore-working-copy git root)"       # the shared git dir, from any workspace
export SYNC_W=/Volumes/tom-ssd/src/worktrees/cmux-rbf/$SYNC_ID   # the sync's jj workspace
export SYNC_TOOLS=<this checkout>/rbf/skills/cmux-rbf-upstream-sync/scripts
export MAIN="$(git --git-dir=$SYNC_GIT_DIR rev-parse main)"      # fork main when the sync started; step 6's guard checks it hasn't moved (#cm-148.1)
export PRE="$MAIN"                                               # the fork side of the merge: main, or the tip of the unmerged line above it that Tom's app runs (cm-148: cm-97.3's tip, set by hand) (#cm-148.1)
LAST_SYNC="$(git --git-dir=$SYNC_GIT_DIR log --merges --format='%H %s' main | awk '$2 == "sync" && $3 == "|" {print $1; exit}')"   # the newest sync merge
export BASE="$(git --git-dir=$SYNC_GIT_DIR rev-parse "${LAST_SYNC:?no sync merge on main}^2")"   # the last sync point: the upstream commit it took
export CMUX_ZIG="$(bash -c 'source rbf/scripts/lib/rbf-zig.sh && rbf_ensure_zig --required >/dev/null 2>&1 && printf %s "$CMUX_ZIG"')"   # from this checkout's root: the zig ghostty pins, for run-batches.sh
export UP=<the target commit>                                    # after Tom's pick
export SYNC_MEASURE=$SYNC_T/measure/<name>                       # step 1's measure.sh folder for this PRE and UP; classify.py reads it
export SYNC_TEST_WS_TITLE="<the cmux workspace's title up to its first |>"   # only when it differs from $SYNC_ID: cm-148's session titled its workspace "cm-149 | sync upstream", so "cm-149 |" (#cm-148.1)
export T=$SYNC_T                                                 # the scenarios' short name for the work folder (#cm-148.1)
export GOPATH=$SYNC_T/gopath GOCACHE=$SYNC_T/gopath/build        # a writable Go path for every build (#cm-148.1)
```
- **`GOPATH` and `GOCACHE` under `$SYNC_T`:** a build started outside `run-tests.sh` (the upstream control, `make build`, the Release build) inherits the shell's `GOPATH`, which was `/go`, read-only, in `cm-148`'s session, and the `wireguard-go` step fails (upstream build, exit 65). `run-tests.sh` already resets it for test runs (its `GOPATH` line) (#cm-148.1)
- **`PRE` and `MAIN`:** when `PRE` is a line above `main`, write its commit into `sync.env` by hand and say why in the brief. Every tool reads `PRE` as "the fork before the sync" (#cm-148.1)
A tool that needs one of these refuses to start without it. `references/tools.md` lists the optional ones each tool also reads. Before going on, `git --git-dir=$SYNC_GIT_DIR log -1 --format='%h %s' $LAST_SYNC` must name the last sync.

Then make the four checkouts. `references/setup.md` has the commands:
- **The sync's jj workspace,** bookmark `tom-rigelblu/$SYNC_ID`, build-id `$SYNC_ID`, with git's conflict markers for this workspace only
- **A pre-sync control workspace** on `$PRE`, build-id `$SYNC_ID-control`
- **An upstream control:** a plain git clone at `$UP` with real submodules, built by upstream's own `scripts/reload.sh`
- **A ghostty worktree** of the fork's ghostty, where upstream's ghostty commit is merged

And one cmux terminal tab, titled `$SYNC_ID tests`, in a cmux workspace whose title starts `$SYNC_ID |`, where `launchctl managername` prints `Aqua`. `run-tests.sh` finds that workspace by its title and types every test command into that tab. The session's workspace title can differ from `$SYNC_ID`: then set `SYNC_TEST_WS_TITLE` in `sync.env` to what its title starts with (`cm-148`: `cm-149 |`) (#cm-148.1).

# 🔵⋯ The steps, in order
A step that fails stops before it writes. `references/tools.md` says what each tool reads and prints.
1. **Measure.** `$SYNC_TOOLS/measure.sh $PRE <candidate> --out $SYNC_T/measure/<name>` counts commits, conflicted paths and moved files, and names the fork features each conflict touches, before any merge exists. `$TARGET` set: measure it and go on. Unset: fetch the newest release's tag (*Fetch narrowly*, above), measure it and the tip, and ask Tom for the target with both summaries in front of him. Then build the moved map from the target's folder, which `classify.py`, `run-instruments.sh`, `ledger-audit.py` and `roster-check.py` read. An empty map means no fork-edited file moved:
   ```sh
   command cp -f $SYNC_MEASURE/moved-fork-edited.txt $SYNC_T/moved-map.tsv               # old<TAB>new
   awk -F'\t' '{print "s|^" $1 ":|" $2 ":|"}' $SYNC_T/moved-map.tsv > $SYNC_T/moved-map.sed   # rewrites a path: prefix
   ```
2. **Build pure upstream first.** It shows whether the target compiles under this Mac's Xcode, and separates toolchain errors from resolution errors before anyone resolves. A target that won't build, or has a half-finished refactor in a file the fork touches, goes back to Tom for another pick
3. **Build and test the pre-sync control.** Its per-class results are what the merge's reds are compared against, by test name
4. **Ghostty.** *Skip it when the measure shows the pin didn't move* (upstream's ghostty commit is an ancestor of the fork's: `summary.txt`'s ghostty line says 0 commits the fork lacks). Then there is no merged ghostty commit, so write the three line lists step 10 reads, empty: `: > $SYNC_T/s43-ghostty-both.txt`, `s44-ghostty-readded.txt` and `s43-ghostty-doubled.txt` (S19 audits the last two) (#cm-148.1). Otherwise merge upstream's ghostty commit (`git --git-dir=$SYNC_GIT_DIR ls-tree $UP ghostty`) into the fork's ghostty, in its worktree, and commit the merge on `$SYNC_ID-ghostty`: S18 reads that branch. Then put the worktree's `HEAD` back on the recorded commit, with the merged tree as uncommitted content, so `dev.sh` keeps building (`references/setup.md`, *The ghostty worktrees*, has the commands). It reaches `rigelblu/ghostty-rbf` by its own PR, on Tom's word, before the parent pointer moves
5. **Bonsplit.** *Skip it when `vendor/bonsplit` is the same commit at `$BASE` and `$UP`* (`summary.txt`'s Bonsplit line). Then write the empty list: `mkdir -p $SYNC_T/bonsplit && : > $SYNC_T/bonsplit/conflicts.txt`, because `partition.py` opens it whether or not this step ran (#cm-148.1). Otherwise: the fork holds it as a subtree at `Packages/macOS/Bonsplit`; upstream pins it as the submodule `vendor/bonsplit`. Merge it with git plumbing, as `cm-142` did. Don't use `git subtree pull`: it needs a git working tree, which a jj workspace isn't, and no Bonsplit catch-up since the subtree's add on 2026-07-31 has used it, so it would merge from that add's `bfaefdfd2`. The base is the Bonsplit commit `$BASE`'s `vendor/bonsplit` names, the one the fork caught up to at the last sync:
    ```sh
    BS0=$(git --git-dir=$SYNC_GIT_DIR ls-tree $BASE vendor/bonsplit | awk '{print $3}'); BSUP=$(git --git-dir=$SYNC_GIT_DIR ls-tree $UP vendor/bonsplit | awk '{print $3}')
    git --git-dir=$SYNC_GIT_DIR fetch https://github.com/manaflow-ai/bonsplit.git $BS0 $BSUP
    OURS=$(git --git-dir=$SYNC_GIT_DIR commit-tree "$(git --git-dir=$SYNC_GIT_DIR rev-parse ${PRE}:Packages/macOS/Bonsplit)" -p $BS0 -m "zz bonsplit fork copy ($SYNC_ID, unreferenced)")
    mkdir -p $SYNC_T/bonsplit; git --git-dir=$SYNC_GIT_DIR merge-tree --write-tree --name-only $OURS $BSUP > $SYNC_T/bonsplit/merge-tree.out
    export BSM=$(head -1 $SYNC_T/bonsplit/merge-tree.out); awk 'NR>1 && /^$/{exit} NR>1' $SYNC_T/bonsplit/merge-tree.out > $SYNC_T/bonsplit/conflicts.txt
    ```
    `$BSM` is the merged tree, with conflict markers in each path `conflicts.txt` lists. `partition.py` reads that list, and an empty file means none. Keep the braces in `${PRE}:`: zsh reads `$PRE:P` as a modifier. On `cm-142`'s commits these lines give its 6 conflicted paths, and its tree `ebdb4168` given its own `OURS` (the markers name that commit). Once step 6's merge exists, put `$BSM` into its working copy, removing the files upstream removed:
    ```sh
    B=$SYNC_W/Packages/macOS/Bonsplit
    comm -23 <(git --git-dir=$SYNC_GIT_DIR ls-tree -r --name-only ${PRE}:Packages/macOS/Bonsplit | sort) <(git --git-dir=$SYNC_GIT_DIR ls-tree -r --name-only $BSM | sort) | (cd $B && while IFS= read -r f; do command rm -f -- "$f"; done)
    git --git-dir=$SYNC_GIT_DIR archive $BSM | tar -x -C $B
    ```
    `vendor/bonsplit` and `homebrew-cmux` stay deleted
6. **Merge.** First check `main` hasn't moved since *Set up* read it, and, when `PRE` is a line above `main`, that the line's own bookmark still names `PRE`: `[ "$(git --git-dir=$SYNC_GIT_DIR rev-parse main)" = "$MAIN" ]` and `[ "$(git --git-dir=$SYNC_GIT_DIR rev-parse <the line's bookmark>)" = "$PRE" ]` (#cm-148.1). If either moved, the measures, the control and every list were made against the old one: tell Tom, and re-run *Set up* and steps 1–5. Then make the merge from the workspace's own `@`, which sits empty on `$PRE` with the bookmark `tom-rigelblu/$SYNC_ID`: `jj -R $SYNC_W rebase -r @ -d $PRE -d $UP`, then `jj -R $SYNC_W describe -m "sync | take upstream cmux <target> without losing what this fork adds (#$SYNC_ID)"` (#cm-148.1). The bookmark then sits on the merge with no move: `jj new $PRE $UP` leaves it behind, and moving it sideways is refused. `PRE` first, so it stays the first parent. Both earlier syncs used that subject, and the next sync's *Set up* finds its base by it. Log the operation. **Every build or test in `$SYNC_W` first checks** `[ "$(cd $SYNC_W && bash rbf/scripts/dev.sh build-id)" = $SYNC_ID ]`: with no bookmark on the merge, `make` builds into the base's slot and quits that session's running app (#cm-148.1). Then `(cd $SYNC_W && jj resolve --list -r @) > $SYNC_T/conflicts-real.txt`, from inside the workspace: jj prints each path relative to the shell's folder, and from anywhere else `classify.py` files every path as deleted by the fork. Work from that list; the trial lists are measurements only. If jj can't update the working copy over the `ghostty` symlink, `cm-142`'s section of `references/what-to-keep.md` has the repair
7. **Classify.** `classify.py` turns the conflict list into the resolution ledger, `$SYNC_T/resolution-ledger.tsv`: one row per path, with its kind and a proposed strategy. `partition.py` splits the paths into disjoint sets, one per resolver; write its `SETS` for this sync
8. **Resolve.** One writer per file. Keep the fork's side of every `cmux-rbf: pruned upstream text` hunk. **`Resources/Localizable.xcstrings` is resolved whole, never region by region:** `python3 -I $SYNC_TOOLS/catalog-splice.py` merges it three-way by key, as text, and prints its counts (`cm-148`: git lined up two different entries on one skeleton in 101 of its 157 regions, so no region holds one entry) (#cm-148.1). **Tom's review hook opens a jj change above the merge on the first file edit of a turn,** so the resolution lands in a child and the merge keeps its conflicts. Leave those changes alone: folding them into the merge waits for Tom's word at landing (`cm-142` folded 32 at his word) (#cm-148.1). Each resolver reports the strategy it used, and sends an unsure row to the lead. Run `python3 $SYNC_W/rbf/scripts/disarm-workflows.py $SYNC_W/.github/workflows`, on the merge's own workflow folder
9. **Compile.** `make build` in `$SYNC_W`. Class each fix: a resolution error, a toolchain repair recorded as upstream's, or the fork adapting to a changed upstream API
10. **Run the instruments.** `run-instruments.sh` runs unedited, under `cm-142`'s scenario numbers. Two inputs are this sync's to write: add the markers of the features shipped since the last sync to `references/fork-markers.txt`, and name the lists this sync's own scenarios wrote, one per line, in `$SYNC_T/s19-lists.txt` (an empty file when there are none). Then the merge's id and the line lists it reads from `$SYNC_T`. `measure.sh` already ran `readded-lines.py` with these arguments, so its list is a copy:
    ```sh
    export MERGED="$(jj -R $SYNC_W log -r @ --no-graph -T commit_id)"   # no --ignore-working-copy: jj snapshots steps 8–9's edits first
    command cp -f $SYNC_MEASURE/readded.txt $SYNC_T/s44-readded.txt
    python3 -I $SYNC_TOOLS/doubled-blocks.py $BASE $PRE $UP $MERGED $SYNC_MEASURE/both-changed.txt > $SYNC_T/s43-doubled.txt
    GG=$SYNC_GIT_DIR/modules/ghostty                                      # ghostty's two, from its own git dir
    GB=$(git --git-dir=$SYNC_GIT_DIR ls-tree $BASE ghostty | awk '{print $3}'); GF=$(git --git-dir=$SYNC_GIT_DIR ls-tree $PRE ghostty | awk '{print $3}'); GU=$(git --git-dir=$SYNC_GIT_DIR ls-tree $UP ghostty | awk '{print $3}')
    comm -12 <(git --git-dir=$GG diff --name-only $GB $GF | sort) <(git --git-dir=$GG diff --name-only $GB $GU | sort) > $SYNC_T/s43-ghostty-both.txt
    python3 -I $SYNC_TOOLS/readded-lines.py $GB $GF $GU $SYNC_T/s43-ghostty-both.txt --git-dir $GG > $SYNC_T/s44-ghostty-readded.txt
    python3 -I $SYNC_TOOLS/doubled-blocks.py $GB $GF $GU <the merged ghostty commit> $SYNC_T/s43-ghostty-both.txt --git-dir $GG > $SYNC_T/s43-ghostty-doubled.txt
    ```
    Then `run-instruments.sh $MERGED` runs every read-only check and writes a PASS/FAIL summary. A clean merge still drops fork lines: `fork-delta.py` finds fork lines that vanished from files that merged cleanly, `readded-lines.py` and `doubled-blocks.py` find what a three-way merge keeps without a conflict, and `fork-caller-sweep.py` finds fork code that lost its callers. `upstream-delta.py` checks upstream's own changes arrived. Every hit becomes a ledger row or a defect, and `ledger-audit.py` proves the ledger accounts for every path and every listed line. Write every row's `state` as `done` (any other value counts as open), and a `rule` row's `checks:` as bare S-numbers, `checks: S3 S8 S14`: the audit's pattern stops at `-`, so `S3-e` would drop what follows it (#cm-148.1)
11. **Test three trees.** First write the batch list `run-batches.sh` runs, `$SYNC_T/tests/batches.txt`: one batch per line, `<id><TAB><target><TAB><classes, space-separated>`, every class `test-classes.py` lists for each test target on `$PRE`, in batches that each finish inside 20 minutes: 35 classes a batch, for both targets (`cm-148`: 1,776 classes, 52 batches) (#cm-148.1). `cm-142`'s 8 are in `/Volumes/tom-ssd/tmp/cm-142/tests/batches.txt`. The control and the merge run the same list, and a batch split on one tree is split in the list for both. Then the merge, the pre-sync control and upstream, each through `run-tests.sh`, in the batches `run-batches.sh` runs. `compare-tests.py` reads each test across the three:
    - red on the merge and on the control: a base red, not the sync's
    - red on the merge and on upstream: upstream's
    - red on the merge only: the sync's. Rerun it alone before calling it new
    - then `make test-packages`, and the per-suite package runs S24 counts from, on both trees:
      ```sh
      python3 -I $SYNC_TOOLS/feature-test-roster.py --base $BASE --fork $PRE > $SYNC_T/feature-test-roster.tsv
      bash $SYNC_TOOLS/run-package-suites.sh $SYNC_T/feature-test-roster.tsv $SYNC_W $SYNC_T/packages/merge/suites $SYNC_T/moved-map.tsv
      bash $SYNC_TOOLS/run-package-suites.sh $SYNC_T/feature-test-roster.tsv <the control workspace> $SYNC_T/packages/control/suites
      ```
    - then `run-instruments.sh $MERGED` again, for S24: every fork feature's tests still exist and still run. A fork test class with no result in either tree fails it, unless a ledger rule row naming S24 says why
12. **Run the fork's own checks.** Each feature section of `references/what-to-keep.md` names what to check after a sync; `python3 -I $SYNC_TOOLS/what-to-keep-sweep.py rbf/skills/cmux-rbf-upstream-sync/references/what-to-keep.md <the control workspace> $SYNC_W` runs every `rg` command it gives in both trees and marks each count that differs (#cm-148.1). Also the three checks nothing runs for you (`rbf/AGENTS.md`, *A green result exists only if you personally produced it*), `python3 rbf/scripts/audit-workflows.py <merge>` (must pass), and the three copies of the fork's Claude hook settings
13. **Carry state across.** Stage workspaces in the control app, carry them into the merge's app and back: `copy-id-state.sh`, then `compare-state.py`. Save groups with the global `--id-format both` (without it the list holds refs only, and the group half of the compare can't fail), and read them window by window with `--window`: `workspace-group list` reads only the caller's window, so one read compares two different windows' groups (`cm-148`'s first read reported 4 differences that weren't). `cm-148`'s driver, with its unread-mark check and that check's negative control, is `/Volumes/tom-ssd/tmp/cm-148/tools-frozen/S18c.zsh` and `S18c-negative.zsh`, kept only as long as that evidence folder is; it names `cm-148` throughout, so copy it and rename (#cm-148.1)
14. **Review cold.** A code review, a scope check and a brief reconcile, each by an agent that didn't resolve
15. **Build Release.** `RBF_KEEP_PREVIOUS=1 rbf/scripts/install-rbf.sh --dogfood --build-only` builds, stages and signs what his install will, and never touches his app
16. **Dogfood.** Tom runs `RBF_KEEP_PREVIOUS=1 make install-dogfood` himself, at a pause: it quits `cmux RBF (dogfood)` and every shell and agent in it. `bash rbf/scripts/restore-rbf-install.sh "<kept folder>"` puts the old build and its state back
17. **Land.** Each outward step on Tom's word, in this order: Actions off, the ghostty PR, the pointer bump, the fold, the sync's PR, `main` moved onto the merge, then the release. **The fold:** squash the review hook's changes into the merge, `jj -R $SYNC_W squash --from '<first>::<last>' --into <the merge's change id> -u`, then check `jj diff --from <old tip> --to <the merge>` prints nothing and the merge holds no conflict. Name the merge by its change id: once changes sit above it, `-r @` names the top one. **`main` moves by fast-forward, never by the PR's merge button:** the repo allows rebase-merge only, and a rebase flattens the merge, so the next sync would meet upstream's changes again. Tom runs `jj -R <his checkout> bookmark set main -r <the merge> && jj -R <his checkout> git push --bookmark main`; his push bypasses `main`'s two rules (protected ref, no merge commits), and GitHub marks the PR merged (`cm-148`, 2026-12-06). **If `main` moves while the merge waits,** move the merge onto it (`jj rebase -s <merge> -d main -d $UP`) and re-run only the scenarios the moved-in files reach, as `cm-148` did on 2026-12-05 (#cm-148.1). Then the landing handoff:
    - the shared ghostty checkout moves last, when Tom moves his default checkout onto the synced `main`, which is his move
    - each live session gets the new ghostty pointer, `jj workspace update-stale` after it rebases, and the files of its own the merge changed (`comm -12` of the two `--name-only` diffs)

**Refuse this rationalization:** "The file merged without a conflict, so the fork's change is in it." → In `cm-142`, Reply mode, the restart-summary popover and `#cm-73.40`'s reload URL vanished from files with no conflict. A conflict list never shows these; `fork-delta.py` does.

**Refuse this rationalization:** "Building pure upstream is a 25-minute detour." → It's the only way to tell a toolchain error from a resolution error. `v0.64.25` needed an Xcode repair of its own.

# 🔵⋯ Tests during a sync
- Follow the host protocol in `rbf/AGENTS.md`, *Traps a build, test or install run hits*: one unit-test host serves every session. Ask the live sessions for a window before a long run
- `run-tests.sh` waits for any live test run or running dev app, tagged or not, refuses any make command that would run outside `$SYNC_W` or the control (make must be the first word and take no option but `-C` or `--directory`; it doesn't read make under another name, a make variable such as `DEV=`, or a make inside a shell string), scrubs the tab's `CMUX_*`, `cmux_*`, `HERDR_*` and `CLAUDE_*`, and bounds each batch at 20 minutes (#cm-148.1)
- Builds start under `taskpolicy -c utility`. Tests run at default priority: utility QoS fails Swift yield-based waits, which reads as new failures

# 🔵⋯ After landing
- Add this sync's section to `references/what-to-keep.md`: where the next sync starts, the rulings, the merge repairs, and the upstream tests changed on purpose. Mark each changed line `(#$SYNC_ID)`
- Update `rbf/AGENTS.md`'s *Known base reds*
- A tool written or fixed for this sync goes into this skill's `scripts/`, with its row in `references/tools.md`. A tool left only in the evidence folder was the gap this skill exists to close
- Change this skill wherever the sync ran differently from it
