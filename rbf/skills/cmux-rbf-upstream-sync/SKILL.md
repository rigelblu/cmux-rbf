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
- **One merge commit.** Its first parent is the fork's `main`, its second the upstream commit. It rewrites nothing already pushed, so every SHA a brief or the changelog cites still resolves. It records upstream as an ancestor, so the next sync measures from it
- **Never a rebase of pushed fork commits, never a force-push.** jj refuses to rewrite `main` unless told `--ignore-immutable`; never pass it in a sync. The fork's old `rbf/scripts/upstream-sync.sh` did, and was retired on 2026-11-26 for it
- **The last sync point is `git merge-base main upstream/main`.** On 2026-11-26 it printed `3167a90f59ad`, `cm-142`'s pin. Don't read it off "the newest merge": a PR's merge commit sits above the sync's
- **The target is Tom's call, every sync.** `cm-97` took upstream's release `v0.64.25`. `cm-142` took upstream `main` at `3167a90f59ad`, because no release was newer than one the tip already carried
- **One sync merges one upstream commit.** A newer one is the next sync, unless Tom re-targets this one, as he did `cm-142` before its build

# 🔵⋯ Before the first step
- Read `references/what-to-keep.md` whole: what each fork feature needs kept, and the last sync's rulings. Its newest *Where the next sync starts* says where this one starts
- Read `rbf/AGENTS.md`'s *Build landmines*, *Traps a build, test or install run hits* and *Known base reds*
- **Ask Tom, this sync, for each word that widens what you may do:** push, PR, merge, the GitHub Actions setting, the merge-commit settings exception, and any install into his everyday app. A yes from an earlier sync doesn't carry over
- **GitHub Actions is off for `rigelblu/cmux-rbf` before any push,** and stays off until `rbf/scripts/disarm-workflows.py` has run on the sync's line (Tom, 2026-11-16). Save the setting before changing it: `gh api repos/rigelblu/cmux-rbf/actions/permissions > $SYNC_T/policy-actions-before.json`
- **Fetch narrowly, never `jj git fetch` of `origin`,** which deletes merged branches and abandons their commits
  - `git --git-dir=$SYNC_GIT_DIR fetch --no-tags origin main`
  - `git --git-dir=$SYNC_GIT_DIR fetch --no-tags --no-recurse-submodules upstream main`, and a release tag by name when Tom picks one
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
export PRE="$(git --git-dir=$SYNC_GIT_DIR rev-parse main)"       # the fork before the sync
export BASE="$(git --git-dir=$SYNC_GIT_DIR merge-base main upstream/main)"   # the last sync point
export UP=<the target commit>                                    # after Tom's pick
export SYNC_MEASURE=$SYNC_T/measure/<name>                       # step 1's measure.sh folder for this PRE and UP; classify.py reads it
```
A tool that needs one of these refuses to start without it. `references/tools.md` lists the optional ones each tool also reads.

Then make the four checkouts. `references/setup.md` has the commands:
- **The sync's jj workspace,** bookmark `tom-rigelblu/$SYNC_ID`, build-id `$SYNC_ID`, with git's conflict markers for this workspace only
- **A pre-sync control workspace** on `$PRE`, build-id `$SYNC_ID-control`
- **An upstream control:** a plain git clone at `$UP` with real submodules, built by upstream's own `scripts/reload.sh`
- **A ghostty worktree** of the fork's ghostty, where upstream's ghostty commit is merged

And one cmux terminal tab, titled `$SYNC_ID tests`, in a cmux workspace whose title starts `$SYNC_ID |`, where `launchctl managername` prints `Aqua`. `run-tests.sh` finds that workspace by its title and types every test command into that tab.

# 🔵⋯ The steps, in order
A step that fails stops before it writes. `references/tools.md` says what each tool reads and prints.
1. **Measure.** `$SYNC_TOOLS/measure.sh $PRE <candidate> --out $SYNC_T/measure/<name>` counts commits, conflicted paths and moved files, and names the fork features each conflict touches, before any merge exists. `$TARGET` set: measure it and go on. Unset: measure the newest release and the tip, and ask Tom for the target with both summaries in front of him
2. **Build pure upstream first.** It shows whether the target compiles under this Mac's Xcode, and separates toolchain errors from resolution errors before anyone resolves. A target that won't build, or has a half-finished refactor in a file the fork touches, goes back to Tom for another pick
3. **Build and test the pre-sync control.** Its per-class results are what the merge's reds are compared against, by test name
4. **Ghostty.** Merge upstream's ghostty commit (`git --git-dir=$SYNC_GIT_DIR ls-tree $UP ghostty`) into the fork's ghostty, in its worktree. Keep the merged tree uncommitted over the recorded commit until the pointer bump (`rbf/AGENTS.md`, *Traps*). It reaches `rigelblu/ghostty-rbf` by its own PR, on Tom's word, before the parent pointer moves
5. **Bonsplit.** The fork holds it as a subtree at `Packages/macOS/Bonsplit`; upstream pins it as the submodule `vendor/bonsplit`. `git subtree pull` the commit upstream's `vendor/bonsplit` gitlink names, from `https://github.com/manaflow-ai/bonsplit.git`. `vendor/bonsplit` and `homebrew-cmux` stay deleted
6. **Merge.** `jj -R $SYNC_W new main $UP`, `main` first so it stays the first parent. Log the operation. Then `jj -R $SYNC_W resolve --list -r @ > $SYNC_T/conflicts-real.txt`: work from that list; the trial lists are measurements only. If jj can't update the working copy over the `ghostty` symlink, `cm-142`'s section of `references/what-to-keep.md` has the repair
7. **Classify.** `classify.py` turns the conflict list into the resolution ledger, `$SYNC_T/resolution-ledger.tsv`: one row per path, with its kind and a proposed strategy. `partition.py` splits the paths into disjoint sets, one per resolver; write its `SETS` for this sync
8. **Resolve.** One writer per file. Keep the fork's side of every `cmux-rbf: pruned upstream text` hunk. Each resolver reports the strategy it used, and sends an unsure row to the lead. Run `python3 rbf/scripts/disarm-workflows.py .github/workflows` on the sync's line
9. **Compile.** `make build` in `$SYNC_W`. Class each fix: a resolution error, a toolchain repair recorded as upstream's, or the fork adapting to a changed upstream API
10. **Run the instruments.** `run-instruments.sh <merge>` runs every read-only check and writes a PASS/FAIL summary. A clean merge still drops fork lines: `fork-delta.py` finds fork lines that vanished from files that merged cleanly, `readded-lines.py` and `doubled-blocks.py` find what a three-way merge keeps without a conflict, and `fork-caller-sweep.py` finds fork code that lost its callers. `upstream-delta.py` checks upstream's own changes arrived. Every hit becomes a ledger row or a defect, and `ledger-audit.py` proves the ledger accounts for every path and every listed line
11. **Test three trees.** The merge, the pre-sync control and upstream, each through `run-tests.sh`, in the batches `run-batches.sh` runs. `compare-tests.py` reads each test across the three:
    - red on the merge and on the control: a base red, not the sync's
    - red on the merge and on upstream: upstream's
    - red on the merge only: the sync's. Rerun it alone before calling it new
    - then `make test-packages`, and `feature-test-roster.py` with `roster-check.py`: every fork feature's tests still exist and still run
12. **Run the fork's own checks.** Each feature section of `references/what-to-keep.md` names what to check after a sync. Also the three checks nothing runs for you (`rbf/AGENTS.md`, *A green result exists only if you personally produced it*), `python3 rbf/scripts/audit-workflows.py <merge>` (must pass), and the three copies of the fork's Claude hook settings
13. **Carry state across.** Stage workspaces in the control app, carry them into the merge's app and back: `copy-id-state.sh`, then `compare-state.py`
14. **Review cold.** A code review, a scope check and a brief reconcile, each by an agent that didn't resolve
15. **Build Release.** `RBF_KEEP_PREVIOUS=1 rbf/scripts/install-rbf.sh --dogfood --build-only` builds, stages and signs what his install will, and never touches his app
16. **Dogfood.** Tom runs `RBF_KEEP_PREVIOUS=1 make install-dogfood` himself, at a pause: it quits `cmux RBF (dogfood)` and every shell and agent in it. `bash rbf/scripts/restore-rbf-install.sh "<kept folder>"` puts the old build and its state back
17. **Land.** Each outward step on Tom's word, in this order: Actions off, the ghostty PR, the pointer bump, the sync's PR merged as a merge commit under his temporary settings exception, the settings put back exactly, then the release. Then the landing handoff:
    - the shared ghostty checkout moves last, when Tom moves his default checkout onto the synced `main`, which is his move
    - each live session gets the new ghostty pointer, `jj workspace update-stale` after it rebases, and the files of its own the merge changed (`comm -12` of the two `--name-only` diffs)

**Refuse this rationalization:** "The file merged without a conflict, so the fork's change is in it." → In `cm-142`, Reply mode, the restart-summary popover and `#cm-73.40`'s reload URL vanished from files with no conflict. A conflict list never shows these; `fork-delta.py` does.

**Refuse this rationalization:** "Building pure upstream is a 25-minute detour." → It's the only way to tell a toolchain error from a resolution error. `v0.64.25` needed an Xcode repair of its own.

# 🔵⋯ Tests during a sync
- Follow the host protocol in `rbf/AGENTS.md`, *Traps a build, test or install run hits*: one unit-test host serves every session. Ask the live sessions for a window before a long run
- `run-tests.sh` waits for any live test run, scrubs the tab's `CMUX_*`, `cmux_*`, `HERDR_*` and `CLAUDE_*`, and bounds each batch at 20 minutes
- Builds start under `taskpolicy -c utility`. Tests run at default priority: utility QoS fails Swift yield-based waits, which reads as new failures

# 🔵⋯ After landing
- Add this sync's section to `references/what-to-keep.md`: where the next sync starts, the rulings, the merge repairs, and the upstream tests changed on purpose. Mark each changed line `(#$SYNC_ID)`
- Update `rbf/AGENTS.md`'s *Known base reds*
- A tool written or fixed for this sync goes into this skill's `scripts/`, with its row in `references/tools.md`. A tool left only in the evidence folder was the gap this skill exists to close
- Change this skill wherever the sync ran differently from it
