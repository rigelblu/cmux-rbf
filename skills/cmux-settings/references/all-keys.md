# All settings keys

Hand-maintained from `web/data/cmux.schema.json` and known to lag it. The schema is
authoritative; `cmux-settings list-supported` enumerates what the helper accepts. For the
rendered docs, see `https://cmux.com/docs/configuration`.

## app

General app preferences from Settings > App.

| Key | Type | Default | Description |
|---|---|---|---|
| `app.language` | `"system"` or `"en"` or `"ar"` or `"bs"` or `"zh-Hans"` or `"zh-Hant"` or `"da"` or `"de"` or `"es"` or `"fr"` or `"it"` or `"ja"` or `"ko"` or `"nb"` or `"pl"` or `"pt-BR"` or `"ru"` or `"th"` or `"tr"` | `"system"` | Preferred app language. |
| `app.appearance` | `"system"` or `"light"` or `"dark"` | `"system"` | App appearance mode. |
| `app.accentColor` | `"cmux"` or `"system"` | `"cmux"` | Accent for cmux-drawn chrome: the selected workspace, attention ring and pane flash, agent status, pane swap, canvas focus, and scroll markers. "cmux" uses cmux blue; "system" follows the macOS accent color and updates when it changes. workspaceColors.selectionColor and notifications.paneFlashColor still override their parts. Native controls always use the macOS accent. |
| `app.appIcon` | `"automatic"` or `"light"` or `"dark"` | `"automatic"` | Dock and app switcher icon style. |
| `app.menuBarOnly` | boolean | `false` | Hide the Dock icon and app switcher entry while keeping cmux available from the menu bar. |
| `app.newWorkspacePlacement` | `"top"` or `"afterCurrent"` or `"end"` | `"afterCurrent"` | Where new workspaces are inserted in the sidebar. |
| `app.goToWorkspaceOrder` | `"sidebar"` or `"recent"` | `"sidebar"` | Order used by Go to Workspace (Cmd-P): sidebar order, or most recently focused workspaces. |
| `app.workspaceInheritWorkingDirectory` | boolean | `true` | When true, new workspaces inherit the current workspace working directory. When false, new workspaces use Ghostty's working-directory setting instead. |
| `app.minimalMode` | boolean | `false` | Hide the workspace title bar and move controls into the sidebar. |
| `app.keepWorkspaceOpenWhenClosingLastSurface` | boolean | `false` | When true, closing the last surface keeps the workspace open. |
| `app.focusPaneOnFirstClick` | boolean | `false` | When cmux is inactive, the first click can activate and focus the clicked pane. |
| `app.preferredEditor` | string | `""` | Custom editor command used when Cmd-click file previews are disabled or a file is unsupported. Leave empty to use the default. |
| `app.defaultWorkspacePath` | string | `""` | Folder the Open Folder panel starts in, for example ~/code. Supports a leading ~. Leave empty to start in the active workspace's directory. |
| `app.openSupportedFilesInCmux` | boolean | `true` | When enabled, Cmd-clicking readable local files opens supported previews in cmux, including text, code, PDFs, images, audio, video, and Quick Look files. Preview headers include an Open With menu based on the user's default and compatible macOS apps for that file. |
| `app.openMarkdownInCmuxViewer` | boolean | `true` | When enabled, Cmd-clicking .md/.markdown/.mkd/.mdx files opens the rendered cmux markdown viewer panel (with live reload) instead of the generic file preview. |
| `app.devWindowDisplay` | string | `""` | DEBUG-only display name used when opening new windows. An empty value uses the system default. |
| `app.reorderOnNotification` | boolean or `off`, `notifications`, `agentActivity` | `true` | Move workspaces with new notifications toward the top. `agentActivity` also moves them when a prompt is sent or an agent finishes a turn, needs input, or fails, throttled and never while the pointer is over the sidebar. |
| `app.iMessageMode` | boolean | `false` | Move a workspace to the top and show the submitted message when sending an agent prompt. |
| `app.sendAnonymousTelemetry` | boolean | `true` | Allow anonymous telemetry. |
| `app.warnBeforeQuit` | boolean | `true` | Show a confirmation before quitting cmux. |
| `app.warnBeforeClosingTab` | boolean | `true` | Show a confirmation before closing a tab. |
| `app.warnBeforeClosingAgentSession` | boolean | `true` | Show a confirmation before closing an agent session while it is mid-turn. |
| `app.renameSelectsExistingName` | boolean | `true` | Select the current name when opening rename flows. |
| `app.commandPaletteSearchesAllSurfaces` | boolean | `false` | Search every surface in the command palette switcher instead of only the active workspace. |
| `app.windowTitleTemplate` | string | `""` | Optional NSWindow title template. Blank preserves cmux's existing default title behavior, including the current-directory fallback. Supported placeholders: {windowId}, {windowToken}, {activeWorkspace}, {activeDirectory}, {defaultTitle}, {appName}. |
| `app.forkConversationDefaultDestination` | `"right"` or `"left"` or `"top"` or `"bottom"` or `"newTab"` or `"newWorkspace"` | `"right"` | Default destination for the tab context menu's primary Fork Conversation action. The submenu still exposes every destination. |
| `app.paneResizeStepPixels` | integer | `20` | Pixels moved per keypress when using pane-resize shortcuts. |
| `app.focusHistoryIncludesPanesAndTabs` | boolean | `false` | When true, Back and Forward include focus changes between panes and tabs. When false, they navigate between workspaces only. |
| `app.equalizeSplitsOnCreate` | boolean | `false` | When true, creating a split resizes the panes in that split's row or column to equal sizes. When false, a new split halves the pane it was created from. |
| `app.equalizeSplitsOnDividerDoubleClick` | boolean | `true` | When true, double-clicking a split divider makes the panes in its row or column equal in size. Other rows and columns keep their sizes. |
| `app.globalFontMagnification` | integer | `100` | Scales cmux-owned terminals, tab titles, sidebars, settings, overlays, and app chrome by this percentage. Rendered browser page content is excluded. |
| `app.confirmQuit` | `"always"` or `"dirty-only"` or `"never"` | `"always"` | Control when cmux asks for confirmation before quitting. DEV builds always quit immediately regardless of this setting. Legacy app.warnBeforeQuit is still accepted as a boolean fallback. |
| `app.warnBeforeClosingTabXButton` | boolean | `false` | Show a confirmation before closing a tab with the tab close button. |
| `app.warnBeforeClosingWorkspace` | boolean | `true` | Show a confirmation before closing a workspace with a running process, or several workspaces at once. Pinned workspaces still ask when this is off. |
| `app.alwaysConfirmWorkspaceClose` | boolean | `false` | Ask before every workspace close, even when nothing in it is running. Overrides warnBeforeClosingWorkspace for workspace closes. |
| `app.warnBeforeClosingWindow` | boolean | `true` | Show a confirmation before closing a window with a running process, or all of a window's workspaces at once. |
| `app.hideTabCloseButton` | boolean | `false` | Hide tab close buttons in the pane tab bar. |
| `app.tabBarVisibility` | `"always"` or `"multiple-tabs"` | `"always"` | Control when each pane's surface tab bar is shown. `"always"` shows it even when the pane has a single tab; `"multiple-tabs"` hides the bar until the pane has two or more tabs. Minimal mode (app.minimalMode) always shows it, because there the top tab bar is the titlebar row. |

## surfaceTabBar

Surface tab bar typography from Settings > Terminal.

| Key | Type | Default | Description |
|---|---|---|---|
| `surfaceTabBar.fontSize` | number | `11.0` | Default surface tab bar font size in points. The legacy Ghostty key `surface-tab-bar-font-size` remains a fallback alias. |

## terminal

Terminal presentation settings from Settings > Terminal.

| Key | Type | Default | Description |
|---|---|---|---|
| `terminal.showScrollBar` | boolean | `true` | Show the right-edge terminal scroll bar when scrollback is available. cmux automatically suppresses it for alternate-screen style TUI surfaces. |
| `terminal.autoResumeAgentSessions` | boolean | `true` | Automatically run agent resume commands for restored terminal sessions when cmux reopens after quit. Set false to restore panes while keeping Claude Code, Codex, OpenCode, and other saved agent sessions idle until you resume them manually. |
| `terminal.adaptiveDefaultTheme` | boolean | `true` | When true (the default), cmux supplies an appearance-adaptive default palette unless a Ghostty theme or terminal colors are configured. Font and other settings are preserved. When false, Ghostty uses its fixed built-in palette. Explicit themes and colors always take precedence, including theme = light:X,dark:Y. |
| `terminal.scrollSpeed` | number | `1.0` | Multiplier applied to terminal scroll wheel and trackpad deltas. Higher values scroll faster; lower values scroll slower. |
| `terminal.sessionContentMaxWidth` | boolean or number | `false` | Optional maximum width, in points, for terminal and built-in agent chat content. Set false to use the full pane width. |
| `terminal.sessionContentAlignment` | `"left"` or `"center"` or `"right"` | `"center"` | Horizontal placement for terminal and built-in agent chat content when sessionContentMaxWidth is enabled. |
| `terminal.titleUpdates` | object | — | Terminal title update throttling and diagnostics. |
| `terminal.runawayMemoryGuardrail` | object | — | Per-pane process-tree memory monitoring. |
| `terminal.copyOnSelect` | boolean | `false` | When true, copy selected terminal text to the system clipboard when the selection is committed. When false, cmux does not emit a Ghostty copy-on-select override; Ghostty config and defaults control selection-clipboard behavior. |
| `terminal.showCopyConfirmation` | boolean | `false` | Briefly show "Copied to clipboard" at the bottom of a terminal after selecting text copies it. Applies whether copyOnSelect or Ghostty's copy-on-select turned copying on. Copies made with a keyboard shortcut or by a program (OSC 52) never show it. |
| `terminal.confirmUnsafePaste` | boolean | `false` | When true, a paste that Ghostty's clipboard-paste-protection flags as unsafe (for example, text with a line break going to a program that has not enabled bracketed paste) waits for confirmation in a sheet attached to the terminal's window. When false, cmux pastes it without asking. OSC 52 clipboard reads are not affected. |
| `terminal.reflowHardWrapOnCopy` | boolean | `false` | When true, copying terminal text also joins a line that exactly fills the terminal width onto the next line, undoing hard wraps a program inserted at the grid edge. Soft-wrapped rows are always joined. |
| `terminal.textEditingGestures` | boolean | `false` | Replay macOS text-editing gestures as line-editor keys at the shell prompt: Command and Option arrow keys move by line and word, and Command and Option Delete kill by line and word. While a full-screen application (vim, less, htop, tmux) has the terminal on the alternate screen, it gets the keys as if gestures were off, unless textEditingGesturesInFullScreenApps is on. Ghostty's own bindings still apply there, so Command+Left sends Ctrl+A and Option+Left sends Esc b. |
| `terminal.textEditingCommandMovesByWord` | boolean | `false` | With textEditingGestures on, switch to a browser-style layout: Command arrow and Delete keys move and delete by word, like Option, and Control+Left/Right move to the start and end of the line. Every other Control chord, including Ctrl+W and Ctrl+C, still reaches the terminal. macOS reserves Control+Left/Right for switching Spaces by default; turn those off in System Settings > Keyboard > Keyboard Shortcuts > Mission Control for Control+arrows to reach cmux. |
| `terminal.textEditingGesturesInFullScreenApps` | boolean | `false` | Keep textEditingGestures active while a full-screen application has the terminal on the alternate screen. tmux, screen, and zellij keep the outer terminal on the alternate screen even at their shell prompt, so turn this on to use gestures inside a multiplexer. Applications that bind the gesture chords themselves then receive the translated keys. |
| `terminal.showPasswordInputIndicator` | boolean | `true` | Show a lock badge in the terminal corner while the foreground program has turned echo off for a password prompt (sudo, ssh, passwd, gpg). cmux draws the badge itself and never changes terminal text. Only prompts on the local terminal are detected: an ssh password prompt counts, but sudo run inside an ssh session does not. Changes apply to an open prompt at once. |
| `terminal.showPasswordInputDots` | boolean | `false` | When the password input badge is shown, also draw one dot per typed character. cmux keeps only a count, never the typed characters. Backspace removes a dot; Enter or echo turning back on clears them. Pasted text is not counted. |
| `terminal.showJumpToBottomButton` | boolean | — | Removed. cmux no longer shows a Jump to Bottom button in terminal panes, and ignores this key. It stays in the schema so existing configs still validate. |
| `terminal.predictiveLocalEcho` | boolean | `true` | Draw typed characters immediately in a terminal whose shell runs on another machine (cmux ssh, Cloud, remote tmux) when the link is slow, underlined until the remote echo confirms them, and withdraw them if the remote disagrees. Local terminals, password prompts and full-screen apps are excluded. |
| `terminal.showTextBoxOnNewTerminals` | boolean | `false` | Show the TextBox input by default for newly created workspaces, terminal tabs, and terminal splits. |
| `terminal.focusTextBoxOnNewTerminals` | boolean | `false` | Focus the TextBox input by default for newly created workspaces, terminal tabs, and terminal splits. Focusing also shows the TextBox. |
| `terminal.agentHibernation` | object | — | Routine Agent Hibernation settings. cmux kills idle background agent processes to free RAM and CPU, then resumes them with their saved session when their tab is visited. Routine hibernation requires a restorable coding agent whose lifecycle reports idle, an off-screen terminal, a live-terminal count above the configured limit, and unchanged output through the idle and confirmation windows. Independently, under memory pressure (critical pressure from macOS or from the cmux app's own footprint, or cmux's total memory use past its aggregate warning threshold) cmux may hibernate every safe idle background agent even when enabled is false; visible, running, needs-input, recently changed, and unprotectable agents remain excluded. The placeholder Resume button is a manual fallback. |
| `terminal.rendererRealization` | object | — | Reclaim off-screen terminal GPU renderer memory. cmux releases the Metal renderer (IOSurface) of a terminal that has stayed off-screen and idle while keeping its process and terminal state alive, then rebuilds the renderer instantly when the tab is visited again. Non-destructive and on by default. |
| `terminal.textBoxMaxLines` | integer | `10` | Maximum number of lines the rich terminal TextBox input can grow to before it scrolls. |
| `terminal.textBoxDefaultSubmitAction` | string | `"text-entry"` | Default TextBox submit action ID for new terminal sessions. Use text-entry for plain input or one of the configured action IDs. |
| `terminal.textBoxSubmitActions` | array<object> | `[]` | Configurable TextBox submit actions shown on the submit button, Shift-Tab cycle, and right-click menu. |
| `terminal.resumeCommands` | array<object> | `[]` | Signed command-prefix approvals for restoring non-agent terminal surfaces. cmux writes this list when you approve a surface resume command. |
| `terminal.uploadCommands` | array<object> | `[]` | Host-scoped rules that replace the built-in scp for terminal file drops and pastes over SSH. When the ssh destination matches a rule, cmux runs that rule's command once per file instead of scp, and inserts the command's stdout at the cursor (verbatim, with control characters stripped); if the command prints nothing, cmux inserts the shell-escaped remote path it chose instead. Per-file outputs are space-joined. First matching enabled rule wins; no match runs the built-in scp unchanged. A non-zero exit, timeout, or cancel inserts nothing. |

## notifications

Notification behavior from Settings > Notifications.

| Key | Type | Default | Description |
|---|---|---|---|
| `notifications.dockBadge` | boolean | `true` | Show the unread count in the Dock tile. |
| `notifications.showInMenuBar` | boolean | `true` | Show the menu bar extra. |
| `notifications.unreadPaneRing` | boolean | `true` | Highlight panes with unread notifications. |
| `notifications.paneFlash` | boolean | `true` | Flash the focused pane when requested. |
| `notifications.agentIdleReminder` | boolean | `true` | Notify when an agent is waiting for input, including Claude idle prompts and generic-agent waiting/attention alerts; suppress these while background work is pending. Also remind once when a finished turn stays unread for about 1 minute, except screen-detected prompt turns (Ollama). Skip the reminder for a turn that ended with pending background work, or while you are looking at that pane and present (screen awake and unlocked, input in the last 2 minutes). |
| `notifications.paneFlashDoubleBlink` | boolean | `true` | Use the default double blink; set false for the configurable single 0.6-second pulse. |
| `notifications.paneFlashOnTyping` | boolean | `true` | Flash the pane when terminal typing dismisses its notification. Set false for a calmer typing interaction. |
| `notifications.sound` | `"default"` or `"Basso"` or `"Blow"` or `"Bottle"` or `"Frog"` or `"Funk"` or `"Glass"` or `"Hero"` or `"Morse"` or `"Ping"` or `"Pop"` or `"Purr"` or `"Sosumi"` or `"Submarine"` or `"Tink"` or `"custom_file"` or `"none"` | `"default"` | Notification sound preset. |
| `notifications.soundWhenFocused` | boolean | `false` | Play the notification sound even when the pane that notified is already focused. Off by default, so a focused pane shows only its ring and flash. |
| `notifications.customSoundFilePath` | string | `""` | Local path to the custom notification sound file. |
| `notifications.command` | string | `""` | Optional shell command to run alongside notification delivery. |
| `notifications.hooksMode` | `"append"` or `"replace"` | `"append"` | Controls whether project-local notification hooks append to inherited hooks or replace them. |
| `notifications.hooks` | array<object> | `[]` | Composable shell hooks that receive notification policy JSON on stdin and return updated policy JSON on stdout. |
| `notifications.paneFlashColor` | string or null | `null` | Override the pane flash and unread ring color. Null keeps the cmux blue default. |
| `notifications.paneFlashThemeColor` | boolean | `false` | Use the terminal theme foreground for flashes when paneFlashColor is unset; unread rings remain cmux blue. |
| `notifications.suppressOnlyFocusedSurface` | boolean | `false` | When enabled, a notification banner is auto-withdrawn only when its surface is the exact focused surface. A banner delivered for a non-focused surface in the currently visible workspace stays up until you focus that surface (or click/dismiss it), instead of being retracted when the workspace becomes visible. Off preserves the legacy workspace-visibility withdraw. |
| `notifications.suppressWhenAppFocused` | boolean | `false` | When enabled, cmux skips the desktop banner for every notification while cmux is the active app, not only for the focused pane. Notifications still appear in the sidebar, the sound and custom command still run, and phone forwarding is unchanged. Off keeps showing banners for other workspaces and panes while cmux is focused. |
| `notifications.agentPermissionPrompt` | boolean | `true` | Notify when an agent (e.g. Claude Code) is blocked waiting for your permission to run a tool. On by default, since this is the alert you must act on to unblock the agent. |
| `notifications.agentTurnComplete` | `"whenIdle"` or `"always"` or `"never"` | `"whenIdle"` | When to notify that an agent finished a turn. whenIdle (default) suppresses the notification while the agent still has a running background task or a pending scheduled wakeup, so you are pinged once work truly drains. always notifies on every turn end; never disables it. |
| `notifications.agentIdleReminder` | boolean | `true` | Notify when an agent has been idle waiting for your input (about 60s after a turn ends). Suppressed while background work from the last turn is still pending, so a running build or watcher does not trigger a false waiting alert. |
| `notifications.soundOverrides` | object | `{}` | Sparse per-agent and per-alert-type notification sound overrides. Missing cells use notifications.sound. |

## sidebar

Sidebar content and metadata visibility from Settings > Sidebar.

`sidebar.sectionNames` is an optional object. Its defaults are localized. Names are trimmed; blank or non-string names use their section's default. A non-object `sectionNames` uses all three defaults.

| Key | Type | Default | Description |
|---|---|---|---|
| `sidebar.fontSize` | number | `12.5` | Sidebar font size in points. The legacy Ghostty key `sidebar-font-size` remains a fallback alias. |
| `sidebar.hideAllDetails` | boolean | `false` | Hide all per-workspace detail rows. |
| `sidebar.sectionNames.pinned` | string | `"Pinned"` | Name of the Pinned sidebar section header. |
| `sidebar.sectionNames.workspaces` | string | `"Workspaces"` | Name of the Workspaces sidebar section header. |
| `sidebar.sectionNames.statuses` | string | `"Workblocks"` | Name of the status sidebar section header. |
| `sidebar.showWorkspaceDescription` | boolean | `true` | Show custom workspace descriptions in the sidebar. |
| `sidebar.workspaceDescriptionColor` | colorHexOrNull | `null` | Override the workspace description text color in the sidebar. |
| `sidebar.branchLayout` | `"vertical"` or `"inline"` | `"vertical"` | Show git branch details stacked vertically or inline. |
| `sidebar.stackBranchDirectory` | boolean | `false` | Render the git branch and working directory on separate lines instead of sharing one line. |
| `sidebar.pathLastSegmentOnly` | boolean | `false` | Truncate sidebar paths from the start, showing as much of the trailing path as fits with a leading …/. When false, full paths are abbreviated with ~/. |
| `sidebar.showNotificationMessage` | boolean | `true` | Show the latest notification text in the sidebar. |
| `sidebar.showBranchDirectory` | boolean | `true` | Show the workspace working directory. |
| `sidebar.showCloudDeviceIcons` | boolean | `true` | Show Cloud machine and device icons beside remote workspace titles independently of Git branch and directory details. |
| `sidebar.showPullRequests` | boolean | `true` | Show pull request metadata in the sidebar. |
| `sidebar.makePullRequestsClickable` | boolean | `true` | Allow sidebar pull request metadata to open links when clicked. |
| `sidebar.openPullRequestLinksInCmuxBrowser` | boolean | `true` | Open sidebar pull request links in the embedded cmux browser. |
| `sidebar.openPortLinksInCmuxBrowser` | boolean | `true` | Open sidebar port links in the embedded cmux browser. |
| `sidebar.showSSH` | boolean | `true` | Show SSH connection details. |
| `sidebar.showPorts` | boolean | `true` | Show listening ports. |
| `sidebar.showLog` | boolean | `true` | Show recent log snippets. |
| `sidebar.showProgress` | boolean | `true` | Show progress indicators. |
| `sidebar.showAgentUsage` | boolean | `false` | Append coding-agent usage to the Claude Code or Codex status entry: model and context window used, plus for Claude Code an estimated API cost (main thread and subagents) at published Anthropic list prices. The cost is an estimate, not your subscription bill; batch/priority tiers, partner pricing, fast mode and server-tool fees are not modelled. |
| `sidebar.showCustomMetadata` | boolean | `true` | Show custom metadata pills. |
| `sidebar.compactAgentStatus` | boolean | `false` | Fold a workspace's agent status, branch, pull request and unread rows into one colored icon before the title, with the details in its tooltip. Rows you added yourself keep their lines. |
| `sidebar.compactStatusIcons` | object | `{}` | SF Symbol names that replace the compactAgentStatus glyph for each state, for example {"terminal": "apple.terminal", "needsInput": "hand.raised.fill"}. Unset states keep the built-in symbol, and a name that does not render falls back to it. |
| `sidebar.wrapWorkspaceTitles` | boolean | `false` | Allow workspace titles in the sidebar to wrap to multiple lines instead of truncating after one line. |
| `sidebar.beta` | object | — | Experimental sidebar features. |
| `sidebar.branchVerticalLayout` | boolean | `true` | Show git branch details stacked vertically when true, or inline when false. |
| `sidebar.selectionColor` | colorHexOrNull | `null` | Override the selected workspace background color in the sidebar. |
| `sidebar.notificationBadgeColor` | colorHexOrNull | `null` | Override the unread notification badge color in the sidebar. |
| `sidebar.notificationMessageLineLimit` | integer | `12` | Maximum lines shown for the latest notification below each workspace title. |
| `sidebar.watchGitStatus` | boolean | `true` | Watch repository files for sidebar branch and pull request metadata without polling git. |
| `sidebar.showAgentActivity` | boolean | `true` | Show the loading spinner on workspaces with running coding agents or active loaders. |
| `sidebar.loadingSpinnerPosition` | `"leading"` or `"trailing"` | `"leading"` | Which side of the workspace row the loading spinner appears on: leading (left, sharing the unread-badge slot) or trailing (right). |
| `sidebar.notificationBadgePosition` | `"leading"` or `"trailing"` | `"leading"` | Which side of the workspace row the unread notification badge appears on: leading (left) or trailing (right). |
| `sidebar.rightMaxWidth` | number | — | Maximum width in points for the right sidebar. When omitted, the built-in dynamic cap applies. |

## panes

Pane layout settings that are not part of the inherited root-level pane chrome keys.

| Key | Type | Default | Description |
|---|---|---|---|
| `panes.arrangePatterns` | object | `{}` | Your own Arrange Splits patterns, keyed by the name shown in the menu and command palette, valued by the colon ratio notation the menu prints as its hints (e.g. `"Triptych": "1:1:0.5"`). They appear beside the four built-ins, marked `(Custom)`. Weights are shares, not percentages; the second weight repeats to fill when a workspace has more splits than you wrote. An entry with fewer than two weights, or any weight that is non-numeric, zero, negative, or infinite, is dropped on its own and leaves the rest working. |

## workspaceColors

Workspace tab and badge colors from Settings > Workspace Colors.

| Key | Type | Default | Description |
|---|---|---|---|
| `workspaceColors.selectionColor` | colorHexOrNull | `null` | Override the selected workspace background color. |
| `workspaceColors.subtleSelection` | boolean | `false` | Show the selected workspace as a faint accent tint with a thin edge instead of a solid fill. |
| `workspaceColors.brightenInDarkMode` | boolean | `true` | Lighten workspace colors in dark mode. `false` shows colors exactly as chosen (`solidFill` only). |
| `workspaceColors.unselectedFillOpacity` | number (0–1) | `0.7` | Opacity of the workspace color on rows that are not selected (`solidFill` only). `1` shows the full color. |
| `workspaceColors.notificationBadgeColor` | colorHexOrNull | `null` | Override the unread notification badge color. |
| `workspaceColors.colors` | object | `{"Red": "#C0392B", "Crimson": "#922B21", "Orange": "#A04000", "Amber": "#7D6608", "Olive": "#4A5C18", "Green": "#196F3D", "Teal": "#006B6B", "Aqua": "#0E6B8C", "Blue": "#1565C0", "Navy": "#1A5276", "Indigo": "#283593", "Purple": "#6A1B9A", "Magenta": "#AD1457", "Rose": "#880E4F", "Brown": "#7B3F00", "Charcoal": "#3E4B5E"}` | Full named workspace color palette. Include built-in entries you want to keep, remove keys to remove colors, and add more named entries to extend the picker. |
| `workspaceColors.labels` | object | `{}` | Optional semantic labels for palette colors, keyed by the raw color name. Shown as "Label (Raw Name)" wherever a workspace color is picked. A label never changes a color's value: raw names and hex values keep working in config, commands, and the CLI. Clear or omit a label to show the raw name alone. |
| `workspaceColors.displayNames` | object | `{}` | Optional editable names for custom palette entries, keyed by stable raw color name. Display names, semantic labels, and raw names share one case-insensitive namespace. Clear or omit a value to show the raw `Custom N` name again. |
| `workspaceColors.paletteOverrides` | object | `{}` | Legacy workspace color overrides for built-in palette names. Prefer workspaceColors.colors for new configs. |
| `workspaceColors.customColors` | array<colorHex> | `[]` | Legacy list of custom workspace colors. Prefer workspaceColors.colors for new configs. |

## workspaceStatuses

Your own list of workspace statuses, in the order the Status menu and Cycle Status use. A top-level array of entries, each with the five fields below.

| Key | Type | Default | Description |
|---|---|---|---|
| `workspaceStatuses.id` | string | required | The status's stable id, at least one character, used by `cmux workspace status set`. One of cmux's five ids (`todo`, `working`, `needs-attention`, `review`, `done`) makes that status behave as itself. |
| `workspaceStatuses.name` | string | required | The name shown for the status, at least one character. |
| `workspaceStatuses.extends` | `"todo"`, `"working"`, `"needs-attention"`, `"review"` or `"done"` | none | The cmux status this one behaves as. Needed for your own ids; ignored for one of cmux's five. |
| `workspaceStatuses.color` | string | none | The color setting this status applies, written as the label of one of your workspace colors, a palette or display name, or a hex color such as #1565C0; setting this status replaces the workspace's color with it. |
| `workspaceStatuses.icon` | `"dotted-ring"`, `"ring"`, `"quarter"`, `"half"`, `"three-quarters"`, `"full"`, `"check"`, `"pause"`, symbol name or `null` | none | The shape or symbol drawn for this status: `dotted-ring` is a ring of twelve dashes, `ring` a plain ring, `quarter`, `half`, `three-quarters` and `full` a ring with a pie filled that far, `check` a filled disc with a tick, and `pause` a ring with two vertical bars inside; or an SF Symbol's name in lowercase, such as `moon.zzz.fill`. An editor flags uppercase names (`Zzz`) and emoji (`💤`). With none, or `null`, the status draws the glyph of the cmux status it extends. A name that is neither one of cmux's shapes nor an SF Symbol on this Mac keeps the entry, is drawn as if it named none, and shows a problem in cmux's status-list notice. No other field is allowed in an entry. |

## agentEvents

Tells cmux what a notification type or a Claude tool means, without rebuilding it. A top-level array of rows; a row is a notification row or a tool row, never both, and no other field is allowed in either. Read from the global `~/.config/cmux/cmux.json` only: rows in a repo's own `cmux.json` are ignored. An edit applies whole or not at all: one bad row keeps the last valid rows. Fork-only (cmux-rbf).

A notification row has these three fields:

| Key | Type | Default | Description |
|---|---|---|---|
| `agentEvents.agent` | string | required | The agent's slug, such as `claude`, or `*` for every agent. A row reaches `claude`, `antigravity`, `kimi` and `grok`; a row for `pi`, `copilot`, `codebuddy`, `factory` or `hermes-agent` is valid and does nothing. |
| `agentEvents.notification` | string | required | The notification type exactly as the agent sends it, such as `worker_permission_prompt`. `cmux config doctor` lists the ones it saw with no row. |
| `agentEvents.means` | `"question"`, `"approval"`, `"resolved"` or `"ignore"` | required | What the next notification of that type does: `question` or `approval` raises the hand, `resolved` retires a lone id-less wait that a typed question raised, `ignore` gives no banner and no hand. Your row beats a built-in row for the same agent and type, and an exact agent beats `*`. |

A tool row has these three fields, with `tool` in place of `notification`:

| Key | Type | Default | Description |
|---|---|---|---|
| `agentEvents.agent` | string | required | `claude` or `*`. A tool row for any other agent is valid and does nothing: only Claude's tool hooks read tool rows. |
| `agentEvents.tool` | string | required | Claude's tool name exactly, case included, such as `AskUserQuestion`. Claude prints it above its prompt as `● <Name>(…)`, and Claude Code's release notes name new tools. |
| `agentEvents.means` | `"question"` or `"plan-review"` | required | What the tool's call does when it starts: raises the hand, the `Needs input` status and one banner, in every permission mode. The hand drops at your first key in the pane or when the tool ends. A row tool gets no Feed card: answer it in Claude's own prompt. Your row beats a built-in row for the same tool, and an exact agent beats `*`. |

## sidebarAppearance

Sidebar tint settings from Settings > Sidebar Appearance.

| Key | Type | Default | Description |
|---|---|---|---|
| `sidebarAppearance.matchTerminalBackground` | boolean | `true` | Use the terminal background instead of the sidebar tint. |
| `sidebarAppearance.tintColor` | colorHex | `"#000000"` | Base sidebar tint color used when light/dark overrides are not set. |
| `sidebarAppearance.lightModeTintColor` | colorHexOrNull | `null` | Sidebar tint override for light appearance. |
| `sidebarAppearance.darkModeTintColor` | colorHexOrNull | `null` | Sidebar tint override for dark appearance. |
| `sidebarAppearance.tintOpacity` | number | `0.18` | Sidebar tint opacity from 0 to 1. Note: this only controls the sidebar tint, not terminal/window transparency. For terminal background transparency or blur, set `background-opacity` and `background-blur` in `~/.config/ghostty/config` and run `cmux reload-config`. |

## automation

Socket control and automation settings from Settings > Automation.

| Key | Type | Default | Description |
|---|---|---|---|
| `automation.socketControlMode` | `"off"` or `"cmuxOnly"` or `"automation"` or `"password"` or `"allowAll"` or `"openAccess"` or `"fullOpenAccess"` or `"notifications"` or `"full"` | `"cmuxOnly"` | Socket control mode. Legacy aliases are accepted and normalized. |
| `automation.socketPassword` | string or null | `""` | Password for password-mode socket access. Use null or an empty string to clear it. |
| `automation.claudeCodeIntegration` | boolean | `true` | Enable cmux integration hooks for Claude Code. |
| `automation.codexIntegration` | boolean | `true` | Enable cmux integration hooks for Codex. When disabled, cmux no longer wraps the codex command but still tracks live Codex sessions it can observe. |
| `automation.canonicalAgentScratch` | boolean | `false` | Use a cmux-owned scratch directory for native agent panels, organized per session. |
| `automation.piIntegration` | boolean | `true` | Enable cmux integration hooks for Pi. |
| `automation.claudeBinaryPath` | string | `""` | Custom path to the claude binary. |
| `automation.cursorIntegration` | boolean | `true` | Enable cmux integration hooks for Cursor. |
| `automation.geminiIntegration` | boolean | `true` | Enable cmux integration hooks for Gemini. |
| `automation.portBase` | integer | `9100` | Starting value for workspace CMUX_PORT assignments. |
| `automation.portRange` | integer | `10` | Number of ports reserved per workspace. |
| `automation.workspaceAutoNaming` | boolean | `false` | Opt-in AI auto-naming of workspaces and tabs from agent conversation content. When enabled, cmux summarizes supported agent sessions into short titles using each agent's own binary; manual renames always win. |
| `automation.autoNamingAgent` | string | `"auto"` | Which agent generates auto-names for every session. "auto" (default) names each session with its own agent; any agent slug (claude, codex, grok, opencode, pi, omp, …) overrides naming for all sessions, even other agents' sessions. Undriveable or uninstalled agents fall back to the session's own agent, so naming never breaks. |
| `automation.ripgrepBinaryPath` | string | `""` | Custom path to the ripgrep (rg) binary used by project search. |
| `automation.suppressSubagentNotifications` | boolean | `true` | Suppress visible completion notifications and status mutations from nested Codex or Claude child agents while keeping their events in Feed telemetry. |
| `automation.agentAutoResume` | boolean | `true` | Send `continue` to a cmux-launched agent whose turn ended on a retryable upstream error (model at capacity, overloaded, or connection lost), with backoff. Turns waiting on a human are never resumed. |
| `automation.ampIntegration` | boolean | `true` | Enable cmux integration hooks for Amp. When disabled, the bundled plugin stays inactive without needing to be removed. |
| `automation.kiroIntegration` | boolean | `true` | Enable cmux integration hooks for Kiro CLI. |
| `automation.kiroNotificationLevel` | `"minimal"` or `"standard"` or `"verbose"` | `"standard"` | Controls how many Kiro tool events appear in Feed. |

## agentMessages

Agent-to-agent messages sent with `cmux agent message`. Per-agent and per-workspace opt-outs are set with `cmux agent messages off`.

| Key | Type | Default | Description |
|---|---|---|---|
| `agentMessages.enabled` | boolean | `true` | Allow agents to message each other through cmux. When false, `cmux agent message` fails, nothing is stored, and messages already queued are marked failed instead of being delivered. |

## chief

Chief, the Home agent: whether it is shown and which harness, model, and effort it uses.

| Key | Type | Default | Description |
|---|---|---|---|
| `chief.enabled` | boolean | `true` | Show the Home row and Chief entry points. When false, the Home row, the Open Chief shortcut, menu item, and command palette entries are hidden. |
| `chief.harness` | `"claude"` or `"codex"` | `"claude"` | Agent harness Chief runs on: `claude` (Claude Code) or `codex` (Codex). |
| `chief.model` | string | `""` | Model passed to the harness. Leave empty to use the harness default. |
| `chief.effort` | string | `""` | Reasoning effort passed to the harness, such as `low`, `medium`, or `high`. Leave empty to use the harness default. |
| `chief.dangerouslySkipPermissions` | boolean | `false` | Allow Chief's selected agent to bypass permission prompts and sandbox guardrails. Off by default. |

## browser

Embedded browser settings from Settings > Browser.

| Key | Type | Default | Description |
|---|---|---|---|
| `browser.defaultSearchEngine` | `"google"` or `"duckduckgo"` or `"bing"` or `"kagi"` or `"startpage"` | `"google"` | Default search engine for non-URL queries. |
| `browser.showSearchSuggestions` | boolean | `true` | Show omnibar search suggestions. |
| `browser.theme` | `"system"` or `"light"` or `"dark"` | `"system"` | Embedded browser theme. |
| `browser.defaultZoomLevel` | number | `1` | Default page zoom factor for newly opened browser pages (0.25–5; 1 = 100%). |
| `browser.openTerminalLinksInCmuxBrowser` | boolean | `true` | Open clicked terminal links in the embedded browser. |
| `browser.interceptTerminalOpenCommandInCmuxBrowser` | boolean | `true` | Intercept terminal open http(s) commands and route them through the embedded browser. |
| `browser.hostsToOpenInEmbeddedBrowser` | array<string> | `[]` | Allowlist of hosts that should stay inside the embedded browser. |
| `browser.urlsToAlwaysOpenExternally` | array<string> | `[]` | Rules that always open matching URLs in the system browser. |
| `browser.insecureHttpHostsAllowedInEmbeddedBrowser` | array<string> | `["localhost", "*.localhost", "127.0.0.1", "::1", "0.0.0.0", "*.localtest.me"]` | HTTP hosts allowed in the embedded browser without a warning prompt. |
| `browser.showImportHintOnBlankTabs` | boolean | `true` | Show the browser import hint on blank tabs. |
| `browser.reactGrabVersion` | string | `"0.1.29"` | Pinned react-grab version for the browser toolbar helper. |
| `browser.customSearchEngineName` | string | `""` | Display name used when defaultSearchEngine is custom. |
| `browser.customSearchEngineURLTemplate` | string | `"https://www.google.com/search?q={query}"` | Search URL used when defaultSearchEngine is custom. Include {query} or %s for the encoded query. If omitted, cmux appends q= to the URL. |
| `browser.discardHiddenWebViews` | boolean | `true` | Allow hidden browser tabs to release page memory. Scroll position, form input, and history come back when a tab is shown again. |
| `browser.hiddenWebViewDiscardMode` | string | `"budget"` | How cmux picks hidden browser tabs to free. `budget` frees the tabs hidden longest once hidden tabs use more than `hiddenWebViewMemoryBudgetMB`; `timer` frees every tab hidden longer than `hiddenWebViewDiscardDelaySeconds`. |
| `browser.hiddenWebViewMemoryBudgetMB` | integer | `2048` | Megabytes of memory hidden browser tabs may use before cmux frees the tabs hidden longest (256 to 65536). Applies when `hiddenWebViewDiscardMode` is `budget`. |
| `browser.hiddenWebViewDiscardDelaySeconds` | number | `300` | Seconds a browser tab must stay hidden before cmux may free its page memory. In timer mode, every tab hidden this long is freed. |
| `browser.autoRestoreUnloadedPages` | boolean | `true` | Restore a browser page unloaded to save memory, or whose web process ended while hidden, as soon as its tab is shown. When `false`, the tab shows the page's last snapshot until you click Restore. |
| `browser.askWhereToSaveDownloads` | boolean | `false` | Show a save panel for browser downloads instead of saving directly to Downloads. |
| `browser.showLinkHoverURL` | boolean | `true` | Show a link's destination at the bottom-left of a browser pane while the pointer is over the link or the link has keyboard focus. |
| `browser.agentPaneDots` | boolean | `true` | Draw the faint dots behind an Agent Pane's posts. When `false`, a post shows its plain background. Also toggled from the Command Palette. |
| `browser.urlAllowlist` | array<string> | `["localhost", "*.localhost", "127.0.0.1", "::1", "0.0.0.0", "*.localtest.me"]` | Host or URL patterns that restrict embedded-browser navigation. The Settings UI suggests local development origins; saving a list opts into the optional restriction. Remove entries to block them, or leave the user value empty to disable it when no managed policy applies. |

## markdown

Built-in Markdown viewer settings from Settings > App.

| Key | Type | Default | Description |
|---|---|---|---|
| `markdown.fontSize` | integer (8–96) | `15` | Default body font size, in points, for newly opened Markdown viewers. Zoom a viewer live with Cmd-+ / Cmd-- / Cmd-0. |
| `markdown.fontFamily` | string | `""` | Default body font family for newly opened Markdown viewers. Leave empty for the system Markdown font stack. |
| `markdown.maxWidth` | integer (320–2400) | `980` | Default maximum reading column width, in CSS pixels, for newly opened Markdown viewers. |
| `markdown.background` | `"terminal"` or `"solid"` | `"terminal"` | What the markdown viewer paints its page on. `"terminal"` leaves the canvas transparent so the terminal background shows through; `"solid"` paints the canvas github-markdown.css was designed against (`#ffffff` light, `#0d1117` dark), so the page's contrast is fixed instead of dependent on the terminal theme. |

## fileEditor

Built-in text editor settings used by text file previews.

| Key | Type | Default | Description |
|---|---|---|---|
| `fileEditor.wordWrap` | boolean | `false` | Wrap long lines at the editor's right edge instead of scrolling horizontally. |
| `fileEditor.syntaxHighlighting` | boolean | `true` | Color source tokens in the built-in file editor. |
| `fileEditor.lineNumbers` | boolean | `true` | Show a line-number gutter in the built-in file editor. |
| `fileEditor.indentGuides` | boolean | `true` | Draw vertical indent guides in the built-in file editor. |
| `fileEditor.currentLineHighlight` | boolean | `true` | Highlight the caret's line when the selection is empty. |
| `fileEditor.tabWidth` | integer (1–8) | `4` | Columns per tab stop for indent guides. |

## fileExplorer

Right-sidebar file explorer routing for file previews.

| Key | Type | Default | Description |
|---|---|---|---|
| `fileExplorer.doubleClickAction` | `"preview"` or `"defaultEditor"` or `"preferredEditor"` | `"preview"` | What double-clicking a file in the file explorer does. `preview` opens the built-in cmux file preview; the editor choices use the macOS default app or `app.preferredEditor`. |

## diffViewer

Built-in diff viewer settings. See [the detailed diff configuration](https://cmux.com/docs/configuration#schema-diffViewer) for invocation overrides.

| Key | Type | Default | Description |
|---|---|---|---|
| `diffViewer.defaultLayout` | `"unified"` or `"split"` | `"unified"` | Default layout for newly opened diff viewers. The toolbar choice persists and `cmux diff --layout` overrides this value for one invocation. |

## reply

Reply panel settings — the right sidebar's Reply mode. Top-level rather than under `rightSidebar`, which the validator skips structurally.

| Key | Type | Default | Description |
|---|---|---|---|
| `reply.maxMessagesBack` | integer | `5` | How many replies without unsent notes the back arrow steps through. Replies carrying unsent notes always stay reachable. |
| `reply.labels` | array<string> | `["lgtm", "why?", "redline"]` | Quick labels offered above an open note, in order. As many as fit are chips; the rest are in the ⌄ menu. Clicking one puts its text in the note. An empty list means no labels. |
| `reply.inline.enabled` | boolean | `true` | Show a Reply button over text selected in an agent's pane. Set `false` to turn it off in every window. `⌘⇧`-drag still starts a reply in the panel. |

## agentPane

Agent Pane settings (fork-only, cm-126.15). Top-level, like `reply`. Read from the global `~/.config/cmux/cmux.json`; saving it renames the open panes with no restart.

| Key | Type | Default | Description |
|---|---|---|---|
| `agentPane.names` | object | `{}` | The name each agent's Agent Pane shows in place of "Agent Pane": each key is an agent's slug, such as `claude` or `codex`, or `*` for every agent, and each value is the text of the caption, shown as written. An exact slug beats `*`. The slug is the agent's `CMUX_AGENT_LAUNCH_KIND`, which cmux's wrappers set to `amp`, `campfire`, `claude`, `codex`, `grok`, `hermes-agent`, `omp`, `opencode` or `pi` (a Claude or Codex teammate counts as `claude` or `codex`); an agent they don't mark is named by the terminal's lifecycle key instead, such as `antigravity` or `gemini`. A value that is not text, or is empty, is skipped and the other entries hold. A name you gave the tab with Rename Tab comes first. |

## figma

Figma settings — the default folder new designs go to, and a folder per directory. Top-level, like `reply`. Settings > Automation > Figma Default Folder edits the default. The Figma button's menu and `cmux figma folder set --dir` set a directory's; the command needs no app running.

| Key | Type | Default | Description |
|---|---|---|---|
| `figma.defaultFolder` | string | `""` | Link to the Figma folder where new designs go when figma.folders has no entry for their directory. Use the link from Figma's address bar on the folder's page. Agents read it with "cmux figma folder". |
| `figma.folders` | object | `{}` | Figma folders for directories: each key is a directory, each value the link to the Figma folder where new designs made in that directory, or inside it, should go. The nearest matching directory wins; elsewhere figma.defaultFolder applies. Agents read it with "cmux figma folder". A single entry cannot be set by dotted path, because a directory path holds dots: set the whole object, or use `cmux figma folder set <folder-url> --dir <path>`. |
| `figma.showFileNameInHeader` | boolean | `true` | Show the name of the file a Figma pane shows in its header, as Figma (name). Off, the header reads Figma. |

## shortcuts

Keyboard shortcut settings from Settings > Keyboard Shortcuts.

| Key | Type | Default | Description |
|---|---|---|---|
| `shortcuts.bindings` | object | `{}` | Shortcut overrides keyed by cmux action id. Use a string for a single shortcut, an array for a chord, null, an empty string, none, clear, unbound, or disabled to unbind. |
| `shortcuts.showModifierHoldHints` | boolean | `true` | Show shortcut-hint chips while holding Cmd or Control. |
| `shortcuts.when` | object | `{}` | Optional per-action context predicates (VS Code-style `when` clauses), keyed by cmux action id. Each value is a boolean expression over context keys combined with !, &&, \|\|, and parentheses. Boolean keys: sidebarFocus, browserFocus, markdownFocus, filePreviewTextEditorFocus, simulatorFocus, terminalFocus, commandPaletteVisible, terminalFindVisible, terminalAlternateScreen, workspaceCanvasLayout. Typed keys support comparisons: the string sidebarMode (files, find, sessions, feed, or dock) and the integers paneCount and workspaceCount. Comparison operators are ==, !=, =~ (regex), <, <=, >, >=, and `in [a, b]`; an unknown or absent key reads as false. The boolean literals true and false are also accepted; `key == false` is the same as `!key`. The action's shortcut only fires (and only conflicts with other shortcuts) when the clause holds. Examples: { "selectWorkspaceByNumber": "!sidebarFocus" } selects workspaces with Ctrl+1–9 everywhere except when the right sidebar is focused; { "selectSurfaceByNumber": "sidebarMode == 'find' && paneCount > 1" } scopes a binding to the Find sidebar when the workspace has multiple panes. |
