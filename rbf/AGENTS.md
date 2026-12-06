---
title: Use skills when starting work with the product and its projects
rules: |
  - Name where a value lives instead of copying it (a count, a version, a line number). If you must copy one, date it
---

# 🔵⋯ Common Project Rules
Session memory, the product plan, and pickup notes live on the external rb-drive — not in this repo.
Don't start cold; resume.

## 🟠⋯ Session lifecycle
- **Start** — `session-block-pick-up minimal generalist`: loads prior memory, the ship plan, and what to pick up
- **Before designing or building anything** — `conduct-product-dimensions`
- **End** — `session-block-wrap-up`: writes memory and pickup notes back

### 🟣⋯ The exemption has to speak
Skip Start or the dimensions pass only for a throwaway one-off — and **say which, before your first edit or design note**. Silence is not an exemption. It's a skip.
> One-off, skipping `<start | dimensions | both>`: `<why>`.

Trigger on that first edit or design note, not on whether the request sounded like a feature.
*"Lower the contrast of the background color of workspaces"* got built and handed back as a one-off, then earned a ship-plan entry and exposed a latent defect. Nothing about the request looked like that.

**Refuse this rationalization:** *"I'll run the pass afterwards if it turns out to matter."* → A pass over an existing implementation ratifies rather than verifies. A gate downstream of the thing it gates is not a gate.

## 🟠⋯ Where it lives (reference — the skills above resolve these for you)
`prj-use` fills `<PROJECT_NAME>`. If a path here ever disagrees with reality, trust the skill.

### 🟣⋯ Session block — `rb-drive/agents/<PROJECT_NAME>/`
- **Core Memories:** `agents-core-memories.md`
- **Turning Memories:** `agents-turning-memories.md`
- **Find My Bearings:** `agents-find-my-bearings.md`
- **Agent & Human Shared Understanding:** `agents-shared-understanding.md`
- **What to pick up next session:** `agents-pickup.md`

### 🟣⋯ Product — `rb-drive/projects/<PROJECT_NAME>/06_plan-execute/`
- **Product/Feature Ship Plan:** `product-ship-plan.md`
- **Released Features:** `product-ship-released.md`

### 🟣⋯ Project — `rb-drive/projects/<PROJECT_NAME>/06_plan-execute/`
- **Project Workblock Plan:** `project-wb-plan.md`

---

# 🔵⋯ Custom Project Rules
Read `rbf/LANGUAGE.md` — this project's own words and the sense each one carries.

Before changing a pane header or tab bar, a workspace's status or todo state, or a key handler, read `rbf/CODE-NOTES.md`: what that code does that one file won't tell you.

## 🔴 There is no CI. Nothing runs on push or on a PR.
`.github/workflows/ci.yml` has exactly one trigger, `workflow_dispatch`, and no workflow file can start by itself: `python3 rbf/scripts/audit-workflows.py .github/workflows` counts them.
**We are our own fork and we do not run one. Never propose wiring up CI as a prerequisite for other work.**

`CLAUDE.md` is upstream's file and assumed CI throughout. **Those claims have been pruned out of it** — each removal left an inline `<!-- cmux-rbf: pruned upstream text ... -->` comment naming what was cut and why, ending "Reject this hunk on upstream sync." Read those comments as the record of what upstream says and we don't.

Grep them at any time:

```bash
rg -n "cmux-rbf: pruned upstream text" CLAUDE.md skills/ docs/ .claude/commands/
```

**Two places still carry upstream's version wholesale**, banner-warned rather than pruned, because they are mostly upstream changelog or upstream procedure: `docs/ghostty-fork.md` and `.claude/commands/release*.md`. Trust their banners over their bodies.

### 🟣⋯ Build, run and test: `make`
The front door, so you never invent a **build-id** or hunt a DerivedData path.

**Where the build-id comes from: your jj bookmark first, then a git branch.** `tom-rigelblu/cm-19` → `cm-19`. jj keeps git's HEAD detached permanently, so in this checkout `git branch --show-current` is *empty* — the jj lookup is the one that fires, and the git path only matters in the git worktrees used for isolated builds. If neither resolves you get `detached-<sha>` **and a warning on stderr**, because that mints a fresh ~6GB DerivedData dir per commit. Git's `HEAD` follows jj's working copy, so it's often someone's undescribed work in progress, not a release. When you make a checkout or worktree, name the release commit; the tell is `git log --oneline -1 <sha>` printing a sha with no subject. The jj lookup is `heads(::@ & bookmarks())`, skipping `zz-` bookmarks: the nearest bookmarked ancestor wins, so a probe change on a release builds into the release's slot, and of several bookmarks on one commit the alphabetically first wins. When a bookmark you didn't set lands on your commit, say so and pass `BUILD_ID=<yours>`.

The build-id is what `scripts/reload.sh --tag` takes. It decides the DerivedData dir, the debug socket, the app name, and the bundle id suffix — so two dev builds never collide. It is a *component* of the bundle id, not a peer: build-id `cm-18` gives `com.cmuxterm.app.debug.cm.18` (reload.sh maps non-alnum runs to dots, so the hyphen does not survive). That is why changing it resets TCC grants and keychain-backed sign-in.

```bash
make run                       # build this branch's build-id and launch it
make build                     # build only; prints the App path
make test                      # cmux-unit, then cmux-cli-tests; no package tests. Nothing else compiles the unit tests
make test-packages             # swift test for every package in rbf-package-tests.sh's list; not the app
make clean-builds              # reclaim ~6GB per build-id; keeps running/most-recent/current, no branch check (-plan previews)
make install-rbf               # build + install `cmux RBF.app` (install-rbf-plan previews)
make install-dogfood           # build + install `cmux RBF (dogfood).app` (install-dogfood-plan previews)
make run BUILD_ID=spike        # a second build alongside your branch's
make build ARGS=--prod-auth    # extra flags → reload.sh (for `make test`, → xcodebuild)
make help
```

Logic lives in `rbf/scripts/dev.sh`, except what `make install-rbf` also needs — that lives in `rbf/scripts/lib/`, because `make install-rbf` calls `rbf/scripts/install-rbf.sh` directly and never passes through `dev.sh`.

**`make test` runs two schemes, `cmux-unit` then `cmux-cli-tests`** (`#cm-142.1`). The sync moved upstream's CLI test classes into a second target, `cmuxCLITests`, and only `cmux-cli-tests` runs it. The `ARGS` rules (`rbf/scripts/dev.sh`, the `test)` branch):
- `ARGS` naming only `-only-testing:cmuxCLITests/…` runs the CLI scheme alone; naming only `-only-testing:cmuxTests/…` runs the unit scheme alone
- with both kinds, each scheme gets only its own `-only-testing` filters, because `xcodebuild` refuses a filter that names a target outside the scheme. Every other argument goes to both
- each scheme writes its own result bundle, `cmux-<id>.xcresult` and `cmux-<id>-cli.xcresult`. The exit status is the first failing scheme's, so read both bundles before calling a run green

### 🟣⋯ How to hand a build back
**Give Tom the command, not the path.** When a change is ready to look at, end with the `make` line he should run:

```
Ready to look at:  make run
```

Name a non-default build-id only when the work genuinely needs one (`make run BUILD_ID=spike`), and say why in the same breath.

**Never hand back a `file://` link to a `.app`** — that is upstream's convention and it is pruned from `CLAUDE.md`. A path addresses a bundle *that was already built*, so it keeps resolving after the tree moves on and launches the previous build without saying so. `make run` rebuilds, so it cannot be stale; a link cannot know whether it is.

The same holds for pasting a DerivedData path as prose, and `BUILD_ID` takes a **build-id**, never a filename — `BUILD_ID=cm-17.app` mints `cmux DEV cm-17.app.app` with its own ~6GB DerivedData dir and its own bundle id, which resets TCC grants and keychain sign-in.

#### 🟡⋯ If you did not build in Tom's checkout, say where you built
Bare `make run` means *"whatever your current directory's branch resolves to"*. Run in Tom's tree it builds **Tom's** branch, not yours — so an agent working in its own worktree that hands back bare `make run` is handing back someone else's build. Give the directory:

```
Ready to look at:  make -C <absolute path of your worktree> run
```

Absolute path, always. `make -C` moves make's working directory before anything runs, and the derivation is **cwd-relative** (`derive_build_id()` tests `.jj` and `git branch --show-current` in `$PWD`), so `-C` is what makes it read *your* branch.

**Do not reach for `BUILD_ID` to do this.** The build-id names the *output slot*; the checkout names the *source*. `make run BUILD_ID=<yours>` in Tom's tree compiles **his** working copy into a slot wearing **your** name — wrong code, right-looking app, no error. That is strictly worse than a stale link, which at least shows an app someone really built.

`BUILD_ID` has exactly one use in a multi-agent session: **two agents on the same branch name**. Distinct branches already isolate everything — build-id, DerivedData, debug socket, bundle id — with no flag at all. Same branch in two worktrees collides on all four, and one of the two must pass `BUILD_ID=<something>` and say so.

Before handing back, confirm the tree you built is the tree you are naming: `make -C <path> help` prints `current build-id:` and costs nothing.

### 🟣⋯ Build landmines

**Build landmines, each disarmed below every `make` entrypoint rather than at one** (`dev.sh` numbers them 1–7 in its comments; 3, artifacts on the near-full internal disk, and 4, a Metal compiler Xcode can't run, are described only there):

- **SwiftPM must not resolve forward.** `dev.sh` defaults `CMUX_DISABLE_AUTOMATIC_PACKAGE_RESOLUTION=1` (its Landmine 1 comment): `reload.sh` turns it into `-disableAutomaticPackageResolution`, and `make test` passes the flag itself, so no `make` entrypoint lets SwiftPM move a lockfile. Set it to `0` when you add a dependency on purpose. If `Packages/macOS/CMUXProjectModel` takes XcodeProj again, cap its version (its `Package.swift` comment says why)
- **ghostty pins one exact Zig version, and nothing here hardcodes which.** `rbf/scripts/lib/rbf-zig.sh` reads it from `ghostty/build.zig.zon` through upstream's `ghostty_minimum_zig_version`, the same function `scripts/build-ghostty-cli-helper.sh` derives `ZIG_REQUIRED` from, then exports both `CMUX_ZIG` and `PATH`. `make install-rbf` enforces it (`--required`) before building; `dev.sh` only warns, since a cached GhosttyKit may carry the build there. A stock `brew install zig` need not match the pin, so never type the version.
- **In a jj workspace `ghostty` is a symlink where git expects a submodule, so `git status` exits 128 and `Build wireguard-go` fails.** `rbf/scripts/lib/rbf-git-env.sh` sets `diff.ignoreSubmodules=all` for that build only, and the build prints `==> git diff.ignoreSubmodules=all` when it does. The tell is `go: error obtaining VCS status: exit status 128` in the reload log. A workspace older than the fix can prefix the build with `GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=diff.ignoreSubmodules GIT_CONFIG_VALUE_0=all`. Test: `bash rbf/scripts/lib/rbf-git-env.test.sh` (also `/bin/bash`).
- **Landmine 6: upstream's `reload.sh` wants a cmuxterm-hq checkout, which this fork never has.** `rbf/scripts/lib/rbf-backend-mode.sh` defaults `CMUX_DEV_BACKEND_MODE=local`, so a dev build points at `http://localhost:<port>`. A value you export wins, and `--prod-auth` skips it. The build prints `==> CMUX_DEV_BACKEND_MODE=local`. Test: `bash rbf/scripts/lib/rbf-backend-mode.test.sh` (also `/bin/bash`)
- **Landmine 7: no published cmux-tui client exists for a fork commit.** `rbf/scripts/lib/rbf-tui-client.sh` uses upstream's client for the upstream commit this fork last merged. **It needs `refs/remotes/upstream/main` fetched**: without it the build stops with `error: no published cmux-tui client for this checkout`. A `CMUX_TUI_CLIENT_LOCAL` or `CMUX_TUI_CLIENT_MANIFEST_URL` you set wins. Test: `bash rbf/scripts/lib/rbf-tui-client.test.sh` (also `/bin/bash`; no network)

**A guard written inside one entrypoint cannot be inherited by a second; only a copy can, and nobody copies what they don't know exists.** Put new ones in `Package.swift` or `rbf/scripts/lib/`.

### 🟣⋯ Traps a build, test or install run hits

**Where the installs build, and when only a full wipe fixes them.** `rbf/scripts/install-rbf.sh` puts DerivedData at `rbf_tmp_dir cmux-rbf-cm-17-install`/derived, and for `install-dogfood` at `rbf_tmp_dir cmux-rbf-dogfood-install`/derived. That is `tmp/` on the drive `RBF_EXTERNAL_DRIVE` or `EXTERNAL_DRIVE` names while it is mounted, and `$TMPDIR` only when it isn't. In the `$TMPDIR` case macOS prunes by **access time** around 03:35: it takes whatever the last build didn't touch and leaves everything else, so what you get back is a tree xcodebuild still believes in.

Measured 2026-09-17 on `#cm-96.3`'s v0.27.5 install — three failures, three different symptoms, one cause:

1. `Info.plist` missing from the Sparkle, Sentry and Iroh xcframeworks. Removing `SourcePackages/artifacts` was not enough.
2. `There is no XCFramework found` — `workspace-state.json` still recorded the artifacts as resolved, so `-resolvePackageDependencies` trusted its own record. Removing all of `SourcePackages` and re-resolving fixed that leg, and the build then failed on the next one.
3. `module 'GhosttyKit' not found` — the Headers directory beside `Build/Products/Release/libghostty-internal.a` had been pruned while the `.a` survived.

**Delete the whole DerivedData directory and re-run.** It is ~10 GB and about 25 minutes, which is cheaper than the third guess. The tell that you are in this and not in a real build break: the failure names a dependency nobody touched, and `jj diff` shows nothing near it. The same wipe cures a stale module cache left by an earlier install, on either disk (the `cm-142` dogfood install failed that way in IrohLib, `rbf/CHANGELOG.md`).

**Quit any running tagged app before `make test`**, or the run dies with "Test runner never began executing tests", exit 65, zero tests run.

**A test that runs a resume command through `zsh` must never read your real `$HOME`.** A login shell reads `~/.zprofile`, which can put a real `codex` ahead of the test's fake; the test then starts an interactive `codex resume` and waits on it forever. **Copy the fixed shape** for any new test that executes one: outer `zsh -fc`; an environment of only a sandbox `HOME`, a minimal `PATH` and the test's own variables; a `.zprofile` in that `HOME` that puts the fake's dir first again (`path=('<bin>' $path)`, with any `'` in the path written `'\''` — an unmatched quote makes zsh skip the file silently), because every login shell runs `/etc/zprofile`'s `path_helper`, which moves `/usr/local/bin`, `/opt/homebrew/bin` and the rest ahead of whatever `PATH` it was given; and a bounded wait like the file-scope `runWithBoundedWait` in `cmuxTests/SessionPersistenceTests.swift`, which throws within 32 s (30 s, terminate, 2 s grace) and says whether the process was still running. That helper is `private` to its file, so a test in another file copies it too. **Still possible:** `#cm-35`'s unrelated stall in `AppDelegateShortcutRoutingTests`, so a hang is not automatically this one. Diagnose with `pgrep -fl '^codex resume session-duplicate-turn'` — anchor the pattern, since an unanchored one also matches any shell whose command line contains it, including the one you typed it in. A real hit's parent is the tagged test-host app, or `PPID 1` for an orphan from an interrupted run; kill that pid.

**More traps a build or test run hits here**:
- **`make build` and `make run` quit the running app of the same build-id.** Gate on it in the same command, `pgrep -f 'cmux DEV <id>' && { echo STOP; exit 1; }`, then ask Tom: `reload.sh` once quit his `cmux DEV cm-73` with a Claude session inside. It runs the other way too: his own `make run` mid-build kills both builds (`database is locked`), so tell him the app relaunches by itself, and check `ps` for a login-shell `make run` before diagnosing a failure. A compile-only check can use `xcodebuild` with its own `-derivedDataPath`, which never touches the app
- **Check `ps` before any `pkill`, and never match `cmux RBF`**, which also names `cmux RBF (dogfood)`, Tom's everyday app. A too-broad pattern killed two apps that weren't blocking anything
- **`make test` goes silent for two reasons:** `xcodebuild` wedged at 0% CPU, or `dev.sh` refusing because a killed run left its unit-test host alive (the refusal never says `error:`). The Xcode build also waits on any cargo on the machine, since `~/.cargo/.package-cache-mutate` is machine-global: find the holder with `lsof -p <cargo-pid> | grep cargo`, and don't kill it — it's someone's live work
- **A test run prints two result streams.** Swift Testing prints the function name, never the suite; read `Test run with N tests`. For a Swift Testing `@Suite`, XCTest's `Executed 0 tests` is the healthy result. A failure prints `􀢄  Test name() failed`, not `✘`, and `swift test --filter` takes the type name. Anchor log patterns to the line shape (`^/.*\.swift:[0-9]+:[0-9]+: error:`, `\*\* (BUILD|TEST) (SUCCEEDED|FAILED) \*\*`): a bare `error:` matched source text echoed into a passing log
- **Run tests under the host protocol, at default priority.** One unit-test host serves every session: check for a live test run first (`xcodebuild … test`, or a running `cmux DEV.app`), unset the tab's `CMUX_*`, `cmux_*`, `HERDR_*`, `CLAUDE_*` and `CLAUDECODE`, run from an Aqua tab (`launchctl managername` prints `Aqua`), and rerun a new failure alone before calling it new. Utility QoS fails Swift yield-based waits
- **`make test`'s tail is app logs.** Get failures from the `.xcresult` printed above `** TEST FAILED **`: `xcrun xcresulttool get test-results tests --path <path> --format json`. After "Restarting after unexpected exit", the tests that were running get no result, and the summary still counts only the rest — 14 crashed tests hid that way on `#cm-110.1`
- **`#expect(Double == CGFloat)` fails even on identical values** (Swift 6.4, measured 2026-10-26). Convert one side with `Double(...)` first. Neither `XCTWaiter().wait` nor a nested `RunLoop.main.run(until:)` drains the main dispatch queue, so a test awaiting a timer-delivered result fails every time
- **A fresh build-id resolves every feature flag to its `defaultWhenUnavailable`** until the remote config arrives. `strings` on `Contents/MacOS/<name>` proves nothing in a Debug build (the code is in `<name>.debug.dylib`), and `open --env VAR=1 <app>` exits 0 even when it drops the variable — exec the binary instead
- **A `Sources/*.swift` file needs pbxproj wiring too**, not only `cmuxTests/`: an unwired one compiles nowhere while every test passes. Check its reference with `rg -n "path = <Dir>;" -B3 cmux.xcodeproj/project.pbxproj`
- **Never round-trip `Resources/Localizable.xcstrings` through a JSON serializer.** Its mixed formatting and unsorted keys turn a rewrite into tens of thousands of changed lines. Insert a key as text beside a neighbour, then validate with `json.load`. Check duplicates with `object_pairs_hook`, since plain `json.load` hides them; the count was 0 at every level on 2026-11-23, so a duplicate you find is new
- **A settings key needs four registrations:** the `DefaultsKey` in a `*CatalogSection`; a `parseXSection` and its dispatch in `parseSettingsRoot`; the dotted path in `supportedSettingsJSONPaths`; and `web/data/cmux.schema.json` plus `skills/cmux-settings/references/all-keys.md`. `#cm-67.1` shipped with the first alone. Read `defaults read <bundle-id> <key>` on the running app before handing it over
- **A tagged build's socket accepts agent hooks; the Settings picker can't change it.** `scripts/reload.sh` writes `CMUX_SOCKET_MODE=allowAll` into every tagged app's `LSEnvironment` and passes it again at launch, so however it is opened it runs as "Full open access" and the Socket Control Mode picker stays pinned there (Tom, 2026-12-01: "nothing happens when i try to change the dropdown selection"). The stored mode (`SocketControlSettings.defaultMode`, `cmuxOnly`, per bundle id) applies only to a build without that override, such as an install. Before trusting a hook-driven check (resume bindings, waits, running), read the running app's mode: `ps -E -p <pid> -o command= | tr ' ' '\n' | grep CMUX_SOCKET`
- **`make test`'s test host reads your real `~/.config/cmux/cmux.json` and `~/.config/ghostty/config`**. Some upstream tests fail here and pass on upstream's CI, likely because of what those files set: the suspect for upstream's `CloudRestoreReplayGridTests` is `adjust-cell-height = 20%` in the ghostty config. Before calling a failure new, rerun it with a clean config (`HOME`, `CFFIXED_USER_HOME` and `XDG_CONFIG_HOME` all pointed at an empty folder, since `HOME` alone doesn't move `cmux.json`).
- **`ghostty`'s `HEAD` must stay at the commit the tree records until the pointer bump.** `dev.sh` refuses to build otherwise (`check_submodule_sync`, `REFUSING TO BUILD — 'ghostty' is not at the commit this tree records`). During a sync, commit the merged ghostty on its own branch, then keep `HEAD` on the recorded commit with the merged tree as uncommitted content. `HEAD` moves onto the branch only with the pointer bump. The commands: `rbf/skills/cmux-rbf-upstream-sync/references/setup.md`, *The ghostty worktrees*
- **Never run ghostty's `zig build test` on Tom's Mac.** On 2026-11-23 WindowServer was killed by its watchdog at 07:13 while that suite ran, and his whole GUI session ended, every app with it. Nothing proves the suite caused it, and the record keeps it as unproven. The suite also holds upstream's `subprocess stop kills a distinct foreground process group`, which SIGKILLs its own process group. Run it on another machine, or not at all

### 🟣⋯ `/Applications` holds several cmux apps — check which one you are in
The fork installs beside upstream's apps, on two channels:
- **`cmux RBF (dogfood).app`** (`com.cmuxterm.app.debug.rbf.dogfood`): ours, Tom's everyday app. `make install-dogfood`
- **`cmux RBF.app`** (`com.cmuxterm.app.rbf`): ours. `make install-rbf`
- **`cmux.app`** (`com.cmuxterm.app`): upstream's, never read or written by the installer
- **`cmux NIGHTLY.app`** (`com.cmuxterm.app.nightly`): upstream's nightly, when installed

**`env \| grep CMUX_BUNDLE_ID` is how a session tells which one hosts it.** An agent that assumes `/Applications/cmux.app` is the fork will draw wrong conclusions from a running app, and they will look like product bugs.

Do not read About to answer this. It reports upstream's version numbers, not the fork's.

What the apps share, and what they don't:

- `~/.config/cmux/cmux.json` resolves from `$HOME`, **not** the bundle id, so every cmux app shares it. A settings change in one appears in the others; that is the design, not a leak.
- Everything else is bundle-id scoped — workspaces, window layout, session order, reopen history, and keychain auth. A separate bundle starts signed out **by construction**, and no file copy fixes it.

### 🟣⋯ The install can keep the app it replaces, and one command goes back (`#cm-142.2`)
- **`RBF_KEEP_PREVIOUS=1 make install-dogfood`** keeps the replaced app and its state in `~/Library/Application Support/cmux/migration-backups/<bundle id>/pre-install-<YYYYMMDD-HHMMSS>`. Only `1` keeps. After an install, read its log for `not kept, unknown kind:` lines: each is a store the keep doesn't know yet
- **`bash rbf/scripts/restore-rbf-install.sh "<kept folder>" [--dry-run]`** puts that build and its state back. Run it from Terminal with the app quit
- **`rbf/scripts/install-rbf.sh --build-only`** builds, stages and signs Release as an install does, then stops. Nothing else compiles Release before an install. Put `RBF_KEEP_PREVIOUS=1` in front on a machine's first run
- **Before changing any of them,** read the header comments of `rbf/scripts/restore-rbf-install.sh`, `rbf/scripts/lib/rbf-id-match.sh` and `rbf/scripts/lib/rbf-keep-state.sh`. `make test` runs none of their tests: run `rbf/scripts/lib/rbf-swap.test.sh`, `rbf/scripts/lib/rbf-id-match.test.sh`, `rbf/scripts/restore-rbf-install.test.sh` and `rbf/scripts/install-rbf.test.sh` under both `bash` and `/bin/bash`. Tests pass `RBF_DEFAULTS_BIN` a fake, because `defaults` ignores `HOME` and writes the real `~/Library/Preferences`

### 🟣⋯ `release-pretag-guard.sh` cannot complete here
Its first check wants our `CURRENT_PROJECT_VERSION` to be greater than the build number in **upstream's** latest published appcast. Ours comes from upstream at each sync, and upstream publishes on past it, so expect it to fail (it did on 2026-11-26). With `set -euo pipefail` that also means its **later checks never run — including the `cmux-unit` compile, which is the only automated release gate this fork has.** Run `make test` yourself instead; do not read the guard's failure as "the release is unsafe" or its absence as "the tests build."

### 🟣⋯ A green result exists only if you personally produced it.
- Never close a task on "CI will catch it," and never report a check as passing that you did not run yourself.
- Run these by hand whenever you touch what they guard:
  - `./scripts/lint-pbxproj-test-wiring.sh` (any `cmuxTests/` file)
  - `python3 scripts/check-workspace-package-groups.py --check` (any package move)
  - `python3 scripts/check-package-resolved-policy.py` (any SwiftPM change). It already exits 1 here (2026-11-26): `.jj/.gitignore` and `Packages/macOS/Bonsplit/.gitignore` ignore `Package.resolved`. A violation naming anything else is yours

### 🟣⋯ Known base reds in `make test-packages` and `make test`
The `cm-142` merge's full runs (2026-11-23) added no new red: every test that failed on the merge also failed on the pre-sync tree, or, for a test only upstream has, at upstream's pin (*Upstream's own reds* below). `make test-packages` passed 15 of 16 packages with 3 tests skipped by name; the one red is Bonsplit's `SurfaceCaptionChromeTests.transparentStyleMeasuresAgainstTheHostChromeItReveals`, a base red in Dark appearance. `check-package-resolved-policy.py` is red too (see *A green result exists only if you personally produced it*).

The `cm-148` merge (`c3151a44e605`, upstream `c17c53f99a0d`) added none either. Its first run (2026-12-01, 54 batches) failed 78 tests: 74 also fail on the pre-sync tree, 2 are upstream's own, failing at its pin, and 2 passed when run alone (flakes). The run on the landed tree (2026-12-05, 55 batches) failed the same 76 and one more flake. Three of upstream's red classes turned green, dropped below (#cm-148.1).

**The names below are a small part of the base reds:** the `cm-142` sync's pre-sync run of the app tests had 160 failures (2026-11-23). More are named in `rbf/skills/cmux-rbf-upstream-sync/references/what-to-keep.md`: `rg -nF '<test name>' rbf/skills/cmux-rbf-upstream-sync/references/what-to-keep.md`. Call a red new only after it passes on the base.

Each fails the same way on the pre-sync tree `ee0dc596698f`:
- `cmux-unit`, `SidebarPinnedIndicatorColorTests.pinnedGroupUsesWorkspacePinColor`: the fork's `#cm-22` row palette returns the system's unresolved secondary label colour, where the group header resolves it, so the two pin tints differ
- `cmux-unit`, `SidebarWorkspaceTableSuspensionTests`, both tests (`optimisticHeaderBailoutRestoresStoredActivePaint`, `groupHeaderReconfigureAfterSuspensionRestoresAuthoritativePaint`): the header's alpha reads 0.4. Not diagnosed. A different class from the six `SidebarWorkspaceRowSuspensionTests` in `rbf/skills/cmux-rbf-upstream-sync/references/what-to-keep.md`, "Send to Back", not a rename of it
- `cmux-unit`, `AgentNotificationSourceLineTests.hookClassifierTokensStillChooseTheirCategories`, the seven cases other than Claude's "Completed": the title is `Claude Code` or `Codex` where the test expects `<Agent> · <kind>`. The CLI's draft carries the bare title on both trees; the app's banner title is a separate path
- `make test-packages` skips three more by name, each with its reason: `RBF_PACKAGE_TEST_SKIPS` in `rbf/scripts/lib/rbf-package-tests.sh`

Upstream's own reds: each fails the same way at an upstream pin, `3167a90f59ad` or, for the two marked, `c17c53f99a0d`, and the fork carries no edit for it (the ruling in `rbf/skills/cmux-rbf-upstream-sync/references/what-to-keep.md`, the `cm-142` sync's *The rulings a sync must keep*):
- `cmux-unit`, `ComputerUseUXTests.permissionRefreshSurvivesHelperSocketReplacement` (`cmuxTests/ComputerUseUXTests+PermissionRefresh.swift:79`, `permissionStatusIsKnown` is false)
- `cmux-unit`, `BrowserDeveloperToolsVisibilityPersistenceTests.testDetachedInspectorChordedCloseTabClosesInspectorWithoutClosingBrowserPanel` (`cmuxTests/BrowserConfigTests.swift:3676`, "Timed out waiting for detached DevTools close resolution", then `:3686` and `:3691`)
- `cmux-unit`, `CloudSCPIntegrationTests.transferUsesRealSFTPAndChecksTheHostKey` (`c17c53f99a0d`): `tests/test_vm_scp.py:200` exits 1, since upstream `#59849`
- `cmux-unit`, `FileDropOverlayDragCompletionTests.cloudRowsDismissFileHints(type:terminal:)` (`c17c53f99a0d`): the file-drop hint on a Cloud row
- Green since the `cm-148` merge, so no longer listed: `CloudMachinesHeaderCountTests`, `RemoteTmuxMirrorCloseDetachTests`' five, and `SidebarNewLocalWorkspaceTests.commandNWithoutAWindowKeepsTheInitialWorkspace`

### 🟣⋯ What a sync must keep: `rbf/skills/cmux-rbf-upstream-sync/references/what-to-keep.md`
What a sync must keep, one section per fork feature. Search it; read it whole only for a sync.
- **Before an upstream sync**, or any merge or rebase onto upstream: **Use skill:** `cmux-rbf-upstream-sync` (`rbf/skills/cmux-rbf-upstream-sync/SKILL.md`, the path an agent without the skill list opens). It has you read this file whole first
- **Before editing a source or test file:** `rg -nF '<file or type name>' rbf/skills/cmux-rbf-upstream-sync/references/what-to-keep.md`, and read each section it hits, not just the line
- **Before changing a line marked `cm-<id>`:** `rg -nF 'cm-<id>' rbf/skills/cmux-rbf-upstream-sync/references/what-to-keep.md`. Most ids have no note

A new "what a sync must keep" note goes there, never here.

These bind even when no search hits:
- **GitHub Actions is turned off for `rigelblu/cmux-rbf` before any push, and never turned back on before `rbf/scripts/disarm-workflows.py` has run** (Tom, 2026-11-16)
- **Never pass `--ignore-immutable` to a jj command on the fork's `main`.** It is the one way round jj's guard on pushed commits. `rbf/scripts/upstream-sync.sh` passed it to rebase the fork and was retired for it (Tom, 2026-11-26)
- Never run `jj op restore` while another session is live: it rolls back every session's operations. Use `jj op revert <id>`
- A new overlay on the browser slot is removed through `removeOverlayOrDefer` (add its kind to `DeferredOverlay`), never a bare `removeFromSuperview()`: freed during full screen, it crashes the whole app
- A script message handler added when a web view is bound is removed first, in the same content world: a second add crashed the app on a Figma page switch
- After any change to the fork's Claude hook settings, change all three copies and run `CMUX_CLI_BIN=<tagged CLI> python3 tests/test_claude_wrapper_generated_settings_fast_path.py`
- Never add `agent_events.rows` or `agent_events.unmapped_types` to the `cmux ssh` relay's allowlist
- Never change the journal marker prefix `notification-type:`
- A new test that mounts `ContentView`, or creates groups and counts rows, calls `ChiefOffForMountedSidebar.turnOff()`

### 🟣⋯ The gate that does exist is the manual suite plus dogfood
- Every feature is shipped through these, not through a pipeline
- In `rb-drive/projects/<PROJECT_NAME>/test-suite/`:
  - `done-full-suite.md` is the accumulated regression suite across shipped features
  - `released-cm-N.md` is per feature
  - `review.md` holds in-flight scenarios
- So before starting a large change, work out how long it will take Tom to re-run done-full-suite.md by hand. That is the real cost — not the coding time — and for something like a bulk upstream merge it dominates everything else.

# 🔵🏗️ Testing — keep the proof, drop the ceremony
- cmux-rbf does **not** use the two-commit red/green structure in `CLAUDE.md`. **Commit once.**

That red/green policy exists to show upstream's maintainers a red check turning green in the GitHub PR Commits tab. With no CI here (above), both commits would sit grey forever, so the structure proves nothing to anyone. It also forces stub commits whenever the test covers a type that doesn't exist yet.

What survives is the part that carries the evidence:
- Run each new behaviour test against the **unfixed** code first
- Confirm it fails *for the intended reason* — not a compile error, not a typo, not an unwired target
- Record the observed failure — the assertion message or the actual value — in the commit body or the feature brief
- Then implement, and commit **once**

A test never observed failing proves nothing, and this repo ships several ways to be fooled:
- An unwired `cmuxTests/` file reports `Executed 0 tests` and still passes review
- `./scripts/lint-pbxproj-test-wiring.sh` catches it, **but only when you run it yourself**; upstream's PR job does not fire here
- The `cmux` scheme compiles no unit tests and still prints `TEST BUILD SUCCEEDED` — use `cmux-unit`
- `-only-testing:` names a **class**, not a file; an unmatched filter runs nothing and still reports `TEST SUCCEEDED`
- A test guarding a production gate that has no consumer stays green no matter what the fix does

Whether a test proves anything at all — reds, mutations, fixtures, reaching the real code — is in the `verify-changes-yourself` skill's `references/proving-a-test.md`. Read it before you trust one.

### 🟣⋯ When you already wrote the test and the code together
It happens, especially for a new pure type where the test cannot compile until the type exists. The recovery is **mutation testing**, not a shrug: deliberately break the implementation one behaviour at a time and confirm the matching test fails.

A mutation nothing catches is the finding. Either the test does not discriminate, or the code is redundant because something downstream already compensates — both are worth knowing, and neither is visible from a green run. Restore from a backup copy afterwards, never by hand.
