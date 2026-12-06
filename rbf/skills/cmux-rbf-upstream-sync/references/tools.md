---
title: The sync tools
---

Every tool is in `../scripts/`. Each reads the values the skill's *Set up* exports (`SYNC_ID`, `SYNC_T`, `SYNC_GIT_DIR`, `SYNC_W`, `PRE`, `BASE`, `UP`, `SYNC_MEASURE`, `CMUX_ZIG`) and step 10's `MERGED`, and refuses to start without the ones it needs. Run the Python ones with `python3 -I`.

They were written for `cm-142`, so their comments quote that sync's brief. "Scenario N" and `16_verification.md:<line>` say where a rule came from in that brief, not in this sync's. Each one passed a control on that sync's commits, recorded in `rb-drive/projects/v0.x/06_plan-execute/evidence-cm-142/tools/CONTROLS.md`.

# 🔵⋯ Measure, before any merge (step 1)
- **`measure.sh <pre> <up> [--jj] [--out <dir>]`** — sizes one sync. It prints commits each way; git's trial merge (conflicted paths, regions, lines inside markers, and the fork features touching each path); files changed per side; fork-edited files upstream moved; workflow triggers on each side; re-added lines; doubled blocks; lost l10n keys; each side's ghostty, Bonsplit, version and schemes; the fork's pruned-text markers and sync sections; and ghostty's own trial merge
  - `summary.txt` holds one line per measure, each with what it counted over
  - `--jj` adds jj's own conflict count, from a trial merge made in `$SYNC_W` and abandoned at once. Its operations go to `$SYNC_T/ops.txt`, found by the workspace's jj name: `SYNC_WS_NAME`, by default `$SYNC_W`'s folder name. A wrong name leaves them out, and the summary says so. Without `--jj` it writes git objects only
  - its `moved-fork-edited.txt`, `readded.txt` and `both-changed.txt` are step 1's moved map and two of step 10's inputs
- **`measure-conflicts.py`** — called by `measure.sh`: per conflicted path, its kind, its regions and lines inside markers, and the fork features whose commits touched it

# 🔵⋯ Plan the resolution (step 7)
- **`classify.py`** — turns `$SYNC_T/conflicts-real.txt` into `$SYNC_T/resolution-ledger.tsv`, one path row each with a proposed strategy, plus `classify-detail.tsv` with the evidence for each. It reads `SYNC_MEASURE`, the `measure.sh` folder for this `PRE` and `UP`
- **`partition.py`** — splits the resolver paths into disjoint sets, one resolver each, into `$SYNC_T/sets/`. Its `SETS` are `cm-142`'s: write this sync's before running it. It also reads step 5's `$SYNC_T/bonsplit/conflicts.txt`, which it opens whether or not step 5 ran: write it empty when the Bonsplit pin didn't move (#cm-148.1)

# 🔵⋯ Resolve the catalog (step 8) (#cm-148.1)
- **`catalog-splice.py [--git-dir D] [--base B] [--pre P] [--up U] [--path P] [--out F] [--on-both-changed POLICY] [--on-outside POLICY]`** — merges `Resources/Localizable.xcstrings` (or the catalog `--path` names) as text, one key at a time, instead of region by region (git fuses different entries into shared skeletons there). Defaults come from `SYNC_GIT_DIR`, `BASE`, `PRE`, `UP`; it writes `$SYNC_W/<--path>`, the same catalog it read, never a fixed one. Run it with `python3 -I`, in place of resolving the file's conflict regions (#cm-148.1)
  - Starts from `PRE`'s file and keeps every byte outside the entries it touches. Compares each key's parsed value three-way against `BASE`: an upstream add goes in beside the key that precedes it in `UP`'s file; an upstream change the fork didn't make replaces the entry text; an upstream delete of an entry the fork didn't change removes it. Never a JSON serializer
  - **Two stops, each with a way through** (#cm-148.1). A key both sides touched in conflicting ways (changed or added differently, or one deleted and the other changed) is listed and the run exits 3 with nothing written; upstream text outside `"strings"` (`version`, `sourceLanguage`) that differs between `BASE` and `UP` exits 2, since the script would drop it. The message names the flag to re-run with: `--on-both-changed` and `--on-outside`, each `stop` (default), `keep-pre` (the fork's text) or `take-up` (upstream's). The other two print every key or top-level part they decided; hand-edit the result after where neither side is right
  - Prints `added=… changed_json=… changed_text=… deleted=… both_changed=…`, then each changed, deleted and both-changed key. Read a different count as a finding, not as a script to adjust (`cm-148`: 64, 4, 4, 1, 0)
  - Checks its own output before writing it: the text parses, no key repeats at any level, no expected key is missing or extra, every key holds the value the rules give it. On a failure it exits 1 and writes nothing; on success it writes a temp file beside `--out` and renames it over. It refuses a `PRE` file it can't write back byte for byte (exit 2) (#cm-148.1)
  - It reads three git blobs and writes one file; it needs no build

# 🔵⋯ Instruments, after the merge (step 10)
- **`run-instruments.sh <merged-rev | tree>`** — runs the instruments below on one revision and writes a summary, one line per check: PASS, FAIL, CHECK (a person reads the list) or NOT RUN
  - Run it unedited. Its checks keep `cm-142`'s scenario numbers. What the commits give, it works out from them: the fork's pre-sync ghostty commit, the catalog count, `PRE`'s pruned-text count, the workflow files the merge should hold (upstream's, minus the fork's deletions since `$BASE`, plus its additions)
  - What a sync decides, it reads from files. The marker list S8 checks is [`references/fork-markers.txt`](fork-markers.txt): add the markers of the features shipped since the last sync. The lists this sync's own scenarios wrote for S19 are named one per line in `$SYNC_T/s19-lists.txt`, empty when there are none: a name, `s33-incoming`, reads `$SYNC_T/s33-incoming.txt`, and `#` lines are comments. Without that file S19 is NOT RUN
  - S9 expects exactly upstream's workflow files, minus the fork's deletions since `$BASE`, plus its additions. A file both sides renamed differently fails it by one: check the merge kept the fork's name
  - It reads step 1's moved map and step 10's line lists from `$SYNC_T`, and stops when the moved map isn't there. S19 audits `s43-ghostty-doubled.txt` and `s44-ghostty-readded.txt`: when step 4 was skipped because the ghostty pin didn't move, write those two and `s43-ghostty-both.txt` empty (#cm-148.1)
  - `RI_OUT` moves its output folder. `RI_SKIP="S3 S14"` skips those scenarios' real runs. `RI_RESULTS` (default `$SYNC_T/tests/merge`) and `RI_PKG` (default `$SYNC_T/packages/merge`) name the test results S24 reads
  - `SYNC_GHOSTTY_WT` names the ghostty worktree its two ghostty checks read, and `SYNC_GHOSTTY_BRANCH` the branch there (default `$SYNC_ID-ghostty`). Without `SYNC_GHOSTTY_WT` both are NOT RUN
  - `SYNC_S4_TRIAGE` names this sync's triage of the caller sweep's lost callers (default `$SYNC_T/triage/s4-triage.py`, where `cm-142` kept its). `S4-explained` is NOT RUN when that file doesn't exist
- **`s8-explained.py`** and **`s12-explained.py`** — read the pruned-text marker check and the default-value diffs against the ledger: each listed line needs a ledger row, an upstream default taken, or a fork Decision
- **`what-to-keep-sweep.py <what-to-keep.md> <control tree> <merge tree>`** — step 12's sweep: runs every `rg` command `what-to-keep.md` gives in both trees and prints each one's line count, `DIFF` where they differ; an `rg` error counts as a difference. Exit 1 on any difference (#cm-148.1)
- **`fork-delta.py`** — does the fork's own change survive? Per file, it compares the fork's change before the sync with its change after, and lists fork additions lost and fork removals undone. This is what finds fork lines gone from files that merged cleanly
- **`upstream-delta.py`** — did upstream's change arrive? Per file both sides changed, it compares upstream's change with what the merge took
- **`readded-lines.py`** — lines one side removed that the other side adds again in the same file. The fork's rule then silently doesn't hold on upstream's new path (`Sources/Feed/FeedWaiterRegistry.swift`, 2026-11-16)
- **`doubled-blocks.py`** — blocks that appear more often after the merge than on the side that added them: both sides added the same lines in different places, and a three-way merge keeps both
- **`fork-caller-sweep.py`** — every file the fork added still exists, at its path or its moved path, is still in its targets, and still has its callers
- **`ledger-audit.py`** — the ledger accounts for every conflicted path and every listed line, with nothing open or unchecked
  - Write each row's `state` as `done`: any other value counts as open (`resolved` read as `open: 22` on `cm-148`) (#cm-148.1)
  - A `rule` row's `checks:` list names bare S-numbers: `checks: S3 S8 S14`. Its pattern stops at the first `-`, so `checks: S3 S3-e S8` silently drops `S8`. Never write `S3-e`: `S3` already covers it (#cm-148.1)
- **`l10n-keys.py`** — every (key, locale) pair on `PRE` exists on the merge. **`l10n-explained.py`** sorts the lost ones into upstream's own deletions and the rest
- **`relay-allowlist.py`** — the remote relay's allowlist on the merge equals upstream's, so no fork command gets through
- **`default-chords.py`** — no new default shortcut collides with a fork shortcut
- **`workflow-triggers.py <rev>`** — a quick count of workflow files that can start by themselves. It reads lines, so it is never the check that passes a tree: `rbf/scripts/audit-workflows.py` is
- **`plant.sh <rev> <op> …`** — a tree with planted changes (a deleted line, a copied line, a removed file), so an instrument's control can prove it catches what it should

# 🔵⋯ Tests (step 11)
- **`run-tests.sh <command …>`** — the one wrapper every test command goes through
  - it types the command into the cmux tab `$SYNC_ID tests`, in the workspace whose title starts `$SYNC_ID |` (or `SYNC_TEST_WS_TITLE`, or `RUN_WS=workspace:<n>`), an Aqua session, because Xcode's test launcher fails from an agent's Background shell
  - it waits while any test run is live or any dev app runs, `cmux DEV.app` or a tagged `cmux DEV <id>.app`, and names each app it waits on: a running tagged app kills `make test`. The wait ends after 2 h, exit 3 (#cm-148.1)
  - it stops, exit 2, on a make command that would run anywhere but `$SYNC_W` or the control, `$SYNC_T/control-ws`: a run in another folder tests that folder's tree (`cm-148`'s first mutation run tested Tom's checkout and passed under the mutation) (#cm-148.1)
    - it follows the caller's folder and each `-C <dir>`, `-C<dir>` and `--directory[=]<dir>`, as make does, and ignores `BUILD_ID=`, which names only the build slot
    - it stops on any other make option, since make also moves on `-sC <dir>` or `--dir=<dir>`, and `--` ends make's options
    - it stops when `make` isn't the first word (`env X=y make test`): put make first, and give it variables as `make … NAME=value` or through `RUN_PASS_ENV`. A make inside one shell word (`zsh -fc 'make …'`) isn't read
    - it reads neither make under another name (`gnumake`, `gmake`) nor a make variable: `make test DEV=<another checkout>/rbf/scripts/dev.sh` runs in `$SYNC_W` but tests the other tree, since `dev.sh` changes to its own root. So it stops a run started in the wrong folder, not a command typed to get past it
  - it scrubs the tab's agent and cmux variables (`scrub-env.zsh`), and bounds the run at 20 minutes (`bounded.pl`, exit 124)
  - it prints the log path and the exit code. `SYNC_CMUX_CLI` and `SYNC_CMUX_SOCK` name the app the tab lives in; the default is the dogfood app
  - `SYNC_TEST_TAB` renames the tab. `RUN_NAME` names the log, `RUN_TIMEOUT_MIN` moves the bound (default 20), `RUN_RESULTS_JSON` saves the run's test results there, and `RUN_PASS_ENV` names more variables to carry into the tab (`CMUX_ZIG` always goes)
- **`run-batches.sh <tree> <checkout> [BUILD_ID] [batch …]`** — runs `$SYNC_T/tests/batches.txt`'s batches on one tree through `run-tests.sh`, and saves each batch's results as JSON. It needs `CMUX_ZIG`
- **`compare-tests.py <control-dir> <upstream-dir> <merge-dir> …`** — reads each test as pass, fail, absent or not run in each tree, matched by class and method, and gives one reading per test. It names each by its identifier, `Type/function`, so the type is the one `-only-testing` takes for the rerun. It stops when a folder doesn't exist, or the control's or the merge's holds no result
- **`roster-check.py`** fails S24 the same way when either side's results hold nothing. A fork test class with no result in either tree fails S24 too, unless a ledger `rule` row whose `line or hunk` starts `checks: S24` and whose path prefixes the class's file says why (Tom, 2026-11-29). A rule row without `checks:` doesn't settle it
  - A class with merge results and no control result fails it as `merge only`, since it can't be judged shrunk: rerun the control's empty or missing batches. The same S24 rule rows settle it
  - It names suites and tests by their identifiers, never by the display name a Swift Testing `@Suite("…")` or `@Test("…")` gives them. Reading display names, it counted 196 of `cm-142`'s 637 classes as not run; 5 of them really were
- **`run-package-suites.sh <roster.tsv> <tree root> <out dir> [<moved-map.tsv>]`** — runs each fork test suite under `Packages/` alone, the per-suite logs S24 counts a package suite's tests from. Run it on the merge's tree (with the moved map) into `$SYNC_T/packages/merge/suites`, and on the control's into `$SYNC_T/packages/control/suites`
  - `SYNC_PKG_SKIP` (default `Packages/macOS/CmuxFoundation`, whose test target doesn't compile under Xcode 27) names the packages left out; their suites need an S24 rule row. `SYNC_SPM` holds SwiftPM's builds, so no tree gets a `.build`
- **`test-classes.py <git-dir> <rev> <dir>`** — the test classes and suites under a folder at a revision, named as `-only-testing` names them
- **`feature-test-roster.py --base B --fork P`** — for each `#cm-N`, the test files and classes its commits changed. **`roster-check.py`** then proves each still exists on the merge and still ran
  - A test class is an `XCTestCase` subclass, or a type that carries `@Suite` or holds an `@Test`. It reads past string literals and `import` lines: before 2026-11-29 a one-line `@Suite(…) struct X {`, a `"{"` in a string, or `import struct M.T` made it list 9 helper types and drop 10 real suites
  - It credits no file through a commit whose subject starts `sync |`. Such a commit carries upstream's files, and the ids in its message would credit every one of them to the fork: the first sync, `78c47c346c`, is one single-parent commit whose 4 ids credited 5 upstream test files to the fork, `MobileMacConnectionPoolTests` among them (`#cm-97.3`)
- **`run-pi-functions.py <path to test_codex_feed_hooks.py>`** — runs that file's Pi test functions one by one, because its own `main()` stops early on a Codex check. `RUN_PI_TIMES` prints each one's time, `RUN_PI_TRACEBACK` each failure's traceback
- **`a11a.py`** — replays recorded Claude hook payloads for AskUserQuestion and ExitPlanMode through two CLI builds, and diffs everything each one did. `A11A_STAMP`, `A11A_STAMP_LABELS` and `A11A_ROW_LABELS` exist for its controls

# 🔵⋯ Carry state across (step 13)
- **`copy-id-state.sh <from bundle id> <to bundle id>`** — copies one app's workspaces and state to another bundle id, by the installer's own id rule (`rbf/scripts/lib/rbf-id-match.sh`). It refuses while either app runs (`SYNC_APP_RE`; the default matches the sync's two tagged apps)
- **`compare-state.py <before.json> <after.json>`** — the workspaces an app saved are the ones it shows after: ids, names, groups, colours, statuses and order
- **`json-keys.py`** — every key path in JSON on stdin, to compare a CLI verb's `--json` shape between two builds

# 🔵⋯ Tools left behind, and why
In `evidence-cm-142/tools/`, not here. Each one served that sync alone:
- `cm-137-drive.sh` — drove `cm-137`'s tagged app for that feature's checks
- `run-in-aqua.cm-128.sh` — `cm-128`'s copy of the Aqua-tab runner; `run-tests.sh` replaced it
- `probe-head-reset.sh` and its result — a one-time probe of whether a secondary jj workspace moves git's `HEAD`; answered on 2026-11-22
- `typecheck-tests.sh` — one `swiftc -typecheck` line over the test target, pinned to `cm-142`'s build folder. The technique carries: it type-checks every test file in seconds, without a build
- **The triage layer** — `triage.py`, `s4-triage.py`, `triage-audit.py` (with `swiftfn.py`), `cite-check.py`, and the other 22 scripts in `evidence-cm-142/tools/triage/` (24 there in all). They sort the instruments' failures into real losses and named rules, round by round (`fix2`, `left.py`, `round4.py`). The next sync writes its own triage; read these first, as the worked example

About 1,400 more scripts sit in `cm-142`'s work folder (`/Volumes/tom-ssd/tmp/cm-142/`, under `check/`, `fix2/` and others): one resolver's or one checker's checks for one area. They aren't kept.
