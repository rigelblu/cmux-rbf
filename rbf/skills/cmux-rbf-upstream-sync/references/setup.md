---
title: Setting up a sync's checkouts
---

`cm-142` made these by hand. Its brief writes each command out, with why: `13_design-technical-system.md`, *System components* and *Boundaries & cross-cutting concerns*. The commands below are those, with `cm-142`'s names replaced by the skill's variables. Run them with `$SYNC_T/sync.env` sourced. After every jj write, log the operation:
```sh
echo "$(jj --ignore-working-copy -R $SYNC_W op log --no-graph -n 1 -T 'id.short(12)')" >> $SYNC_T/ops.txt
```

# 🔵⋯ The sync's workspace
Make it as `follow-repo-worktree-guardrails` says, at `$SYNC_W`, on `$PRE`, with the bookmark `tom-rigelblu/$SYNC_ID` on its empty `@` (#cm-148.1). Then:
```sh
jj -R $SYNC_W config set --workspace ui.conflict-marker-style git   # git's three-way markers, this workspace only
make -C $SYNC_W help | grep 'current build-id'                       # $SYNC_ID
```
- **Keep the bookmark on the line's tip.** Otherwise a merge commit's nearest bookmarked ancestor is `main` (or the base line's own bookmark), and `dev.sh` builds into that slot and quits the app running there. Step 6 makes the merge from this workspace's own `@`, so the bookmark sits on it (#cm-148.1)
- **Its `ghostty` links to the sync's ghostty worktree** (below), not to the shared checkout. When step 4 is skipped because the ghostty pin didn't move, there is no such worktree: link the shared checkout, as `cm-148` did (#cm-148.1)

# 🔵⋯ The pre-sync control
```sh
C=$SYNC_T/control-ws
jj -R $SYNC_W workspace add --name $SYNC_ID-control -r "$PRE" $C
rmdir "$C/ghostty" && ln -s <default checkout>/ghostty "$C/ghostty"
ln -s "$(readlink <default checkout>/GhosttyKit.xcframework)" "$C/GhosttyKit.xcframework"
make -C $C help BUILD_ID=$SYNC_ID-control | grep 'current build-id'
```
- `jj workspace add` never takes `--ignore-working-copy`: on 2026-11-16 that made a workspace on the root commit, with no files
- `jj workspace add` leaves `ghostty` as an empty folder, so remove it before the link
- Pass `BUILD_ID=$SYNC_ID-control` on every `make` line in `$C`: the nearest bookmark under `$PRE` is `main`, or the base line's own bookmark when `$PRE` is a bookmarked line (`cm-148`: `tom-rigelblu/cm-97.3`) (#cm-148.1)
- It links the shared ghostty checkout because `$PRE` records that checkout's commit, so it builds against it and never changes it

# 🔵⋯ The upstream control
```sh
U=$SYNC_T/upstream-clone
git clone --shared --no-checkout <default checkout> $U
git -C $U checkout --detach "$UP"
git -C $U submodule update --init --recursive
cd $U && ./scripts/reload.sh --tag $SYNC_ID-upstream
```
- **Reuse the last sync's clone and its warm DerivedData slot** when one exists, which saves a full upstream build (#cm-148.1). Move the clone to `$UP`, then build with upstream's `reload.sh` pointed at the warm slot, and `--build-only` so it never replaces a running app:
  ```sh
  U=<the last sync's clone>                                   # cm-148: /Volumes/tom-ssd/tmp/cm-142/upstream-clone
  git -C $U fetch --no-tags --no-recurse-submodules $SYNC_GIT_DIR "$UP" && git -C $U checkout --detach "$UP" && git -C $U submodule update --init --recursive
  cd $U && CMUX_DEV_BACKEND_MODE=local ./scripts/reload.sh --tag $SYNC_ID-upstream --build-only --no-global-cli-links --derived-data <the warm slot>   # cm-148: $HOME/Library/Developer/Xcode/DerivedData/cmux-cm-142-upstream
  ```
  Upstream has no `Makefile`, so its tests run by a direct `xcodebuild` line. Export a writable `GOPATH` first (*Set up*)
- A separate clone: it reads the shared repo's objects through `--shared` and writes only under `$U`, plus upstream's own DerivedData folder
- It has no fork tooling, so none of `rbf/AGENTS.md`'s landmine guards apply to it. Expect to set `CMUX_DEV_BACKEND_MODE=local` yourself
- Build it first, unconditionally: it decides whether the target is a state to merge at all

# 🔵⋯ The ghostty worktrees
- **The sync's ghostty:** a git worktree of the fork's ghostty, branch `$SYNC_ID-ghostty`, at the commit `$PRE` records. Merge upstream's ghostty commit into it there, and link `$SYNC_W/ghostty` to it
- **The old pin, for landing:** before the shared checkout moves, a detached worktree at the commit `$PRE` records, for any workspace still on it: `git -C <default checkout>/ghostty worktree add --detach <path> <old commit>`
- `dev.sh`'s `check_submodule_sync` compares a ghostty checkout's `HEAD` with the commit the tree records, and `scripts/ensure-ghosttykit.sh` keys the built framework on that sha plus a hash of any uncommitted diff. So once the merge is committed on `$SYNC_ID-ghostty`, put `HEAD` back on the recorded commit with the merged tree uncommitted: `git checkout --detach && git reset --soft <recorded commit> && git reset`. Detach first: without it the reset moves the branch back too, and the merge commit drops off it (tried in a scratch repo, 2026-11-29). `HEAD` moves onto the branch only with the pointer bump

# 🔵⋯ The test tab
Title the sync's own cmux workspace so it starts `$SYNC_ID |` (`cm-142 | sync with upstream` was the last one), open a terminal tab in it, and title the tab `$SYNC_ID tests`. Check `launchctl managername` prints `Aqua` there. `run-tests.sh` finds the workspace by that title through the dogfood app's CLI, and types every test command into that tab and nothing else. `SYNC_TEST_WS_TITLE` overrides the title it looks for, `RUN_WS=workspace:<n>` skips the lookup, and `SYNC_TEST_TAB` overrides the tab's title.
