# Hammertime Architecture Specification

> Current baseline: **v0.4.6** (`Package.swift` / `Packaging/Info.plist`).
> For detailed per-module invariants and behavioral contracts, see:
> [Sources/HammertimeCore/AGENTS.md](../Sources/HammertimeCore/AGENTS.md),
> [Sources/HammertimeApp/AGENTS.md](../Sources/HammertimeApp/AGENTS.md),
> [Sources/HammertimeCLI/AGENTS.md](../Sources/HammertimeCLI/AGENTS.md).

## 1. Purpose & Positioning

**Hammertime** is a lightweight, open-source, native macOS 15+ **AIDE (Agentic Integrated Development Environment)** licensed under **MIT**.

It is designed around **CLI AI agents** (Claude Code, Codex, Antigravity, OpenCode, and custom CLI runners) while preserving **JetBrains IDEA-like ergonomics** for keyboard navigation, file operations, Git workflows, and inline diff review—without Electron, WebViews, or heavy LSP indexing.

Core principles:
- **Terminal-first, editor-assisted**: CLI agents run inside GPU-accelerated embedded Ghostty terminals (`libghostty`); the file tree, editor, gutter markers, and diff views react immediately to disk and agent events.
- **Zero-LSP responsiveness**: Syntax highlighting via `STPluginNeon` (`SwiftTreeSitter`), search via `ripgrep` (`rg --json` with `git grep` and native Swift fallbacks), and formatting via user-configured external CLI formatters.
- **Native macOS performance**: Swift 6 strict concurrency and AppKit core with Metal-backed terminal rendering, TextKit 2 editing, and `FSEvents` watching.

---

## 2. Targets, Dependencies & Packaging

`Package.swift` (`swift-tools-version: 6.0`, platform `.macOS(.v15)`) defines three production targets and one test target:

| Target | Product | Responsibility | Dependencies |
| --- | --- | --- | --- |
| `HammertimeCore` | Library `HammertimeCore` | Pure Swift/Foundation domain state, Git, search, config/plugins/themes, control socket protocol, hook parsers, file operations | Apple Foundation/Darwin only |
| `HammertimeApp` | Executable `HammertimeApp` | AppKit UI, DesignSystem (`HT*`), windows/panes/HUD panels, embedded Ghostty terminal, `STTextView` editor, macOS notifications & LaunchServices | `HammertimeCore`, `GhosttyTerminal`, `STTextView`, `STTextView-Plugin-Neon` |
| `HammertimeCLI` | Executable `hammer` | CLI bridge for agent lifecycle events, hook adapters (`claude`, `agy`, `codex`), hook installers, and workspace commands (`open`, `diff`, `notify`) | `HammertimeCore` |
| `HammertimeCoreTests` | Test target | Unit and integration tests on Swift Testing (`import Testing`, 13 suites) | `HammertimeCore` |

All external dependencies are scoped strictly to `HammertimeApp`, keeping `HammertimeCore` and `HammertimeCLI` free of AppKit and third-party packages:
- **`Vendor/libghostty-spm`** (vendored local SwiftPM wrapper exposing `GhosttyTerminal`, `GhosttyKit`, `ShellCraftKit`, `GhosttyTheme`): wraps the `GhosttyKit.xcframework` binary (`upstream.0538f7535be0`) and `MSDisplayLink` (`2.2.1`), exposing direct viewport text reads (`ghostty_surface_read_text`) for `Cmd+Click` link detection.
- **`STTextView`** (`2.4.1`, with `STTextKitPlus 0.3.1` and `CoreTextSwift 0.2.0`): TextKit 2 code editor with gutter markers, current-line highlight, and `NSTextFinder`.
- **`STTextView-Plugin-Neon`** (revision `5a30db4`, with `Neon ce8d252`, `SwiftTreeSitter 0.25.0`, `tree-sitter 0.25.10`, `Rearrange 1.8.1`): incremental Tree-sitter syntax highlighting.

Packaging and CI:
- `./Scripts/build-app.sh` builds both `HammertimeApp` and `hammer`, bundles them into `dist/Hammertime.app` (`dev.hammertime.app`) or isolated `dist/Hammertime-Dev.app` (`dev.hammertime.app.dev` with `--dev`), copies resource bundles (`Hammertime_HammertimeApp.bundle`, `GhosttyKit_GhosttyTerminal.bundle`) and `AppIcon.icns` (rasterized from `Packaging/AppIcon.svg` via `Scripts/make-icns.sh`), strips quarantine attributes, and ad-hoc signs the bundle.
- `.github/workflows/ci.yml` runs `swift build` and `swift test` on `macos-15` with `permissions: contents: read`; `release.yml` packages tagged `v*` releases.

---

## 3. Workspace-Centric Layout Model

```
+-------------------------------------------------------------------------------+
| T |  Workspace Sidebar       |  Unified Splittable Main Area                  |
| o |  [ + Add ▾ ]             |  +---------------------+---------------------+ |
| o |                          |  | Files | Code | Diff  | Terminal (Agent)    | |
| l |  WorkSpaces              |  +---------------------+---------------------+ |
| R |   > hammertime           |  |                     |                     | |
| a |     api-server           |  | STTextView /        | libghostty Metal    | |
| i |                          |  | DiffView /          | NSView              | |
| l |  Terminal Works          |  | Project Tree        |                     | |
|   |   ● Fix auth bug         |  |                     |                     | |
|   |     claude · hammertime  |  | (Arbitrary H/V      | (Split via          | |
|   |   ? Approve tool call    |  |  MainPaneNode       |  MainPaneNode)      | |
|   |     codex · api-server   |  |  tab groups)        |                     | |
|   |                          |  +---------------------+---------------------+ |
|   |  GitInfo                 |                                                |
|   |   main ↑1 ↓0 [↓][↑][⋯]   |                                                |
|   |   Changes / Stashes      |                                                |
+---+--------------------------+------------------------------------------------+
| workspace · branch (+a/-b) · changes | cursor · encoding · lang / cwd · proc  |
+-------------------------------------------------------------------------------+
```

1. **ToolRail (`ToolRailView`)**: Far-left icon strip toggling `Workspace Sidebar` sections (**Workspaces**, **Terminals**, **Git**).
2. **Collapsible `Workspace Sidebar` (`LeftSidebarViewController`)**:
   - **`+ Add ▾` Bar**: Open workspace folder or launch a shell / configured `AgentPreset` (`Claude Code`, `Codex`, `Antigravity`, `OpenCode`, or custom/plugin agents).
   - **`WorkSpaces`**: Multi-repository switcher inside one window (plus multi-window saved `HammertimeProject` support).
   - **`Terminal Works`**: Cross-workspace live list of `.terminal` sessions with agent status badges (`working`, `needsInput`, `done`, `error`, `idle`), task-promoted 2-line rows when active, subagent tracking, command duration, and exit status.
   - **`GitInfo`**: Branch switcher + `New Branch...`, ahead/behind counts, `Pull`/`Push`/`Fetch`/`Stage All`/`Unstage All`, commit input (with amend), staged/unstaged/untracked lists, and `Stashes` section with pop/apply/drop.
3. **Unified Splittable `Main Area` (`MainAreaViewController`)**:
   - Recursive binary tree (`MainPaneNode`) of `MainTabGroup` leaves hosting `.projectTree` (`Files`), `.file` (`Code` / image preview), `.diff` (`Unified` / `Side-by-Side` + inline review comments), and `.terminal` tabs side-by-side.
   - Supports drag-and-drop across panes, automatic empty-branch collapse, and LRU cleanup of unmodified tabs.
4. **Floating HUD Panels & Secondary Windows**:
   - `QuickOpenPanelController` (`⌘⇧O`), `FindInFilesPanelController` (`⌘⇧F`), `CommandPalettePanelController` (`⌘⇧P`, plugin actions + live theme switching), `SettingsWindowController` (`⌘,`), `KeymapsWindowController`, `GitConsoleWindowController`, and `OnboardingWindowController`.
5. **Bottom 2-Segment `Statusbar`**:
   - Left: active workspace, Git branch, ahead/behind, and change counts.
   - Right: active editor cursor (`Ln, Col`), encoding, language, and `[Agent]` badge; or terminal `cwd`, foreground process, duration, and exit code.

---

## 4. Module Map

### `Sources/HammertimeCore/` (pure Swift/Foundation)
- **`Workspace/`**: `AppWorkspaceState` (multi-workspace state, `MainPaneNode`, `MainTabGroup`, `MainTabItem`), `AgentSessionState` (lifecycle states & subagents), `AgentChangeTracker` (500ms editor-save suppression), `FileWatcher` (`FSEvents`), `FileTreeNode`, `FileTreeOperations` (symlink-safe containment, unique copy names, path formatting), `ProjectFileIndex` & `FuzzyMatcher`, `FileContentClassifier` (large/binary/image checks), `EditorEditing` (auto-close, smart newline, comments, move lines, bracket matching), `InlineReview` (diff review comments & prompt/reference formatting), `ProjectStore` (multi-window `HammertimeProject` persistence with `storeRevision`, `flock` coordination, and concurrent merge), `SharedUIStateStore` (bundle-independent `ui-state.json`), `DevReleaseStoreMigrator` (one-time backup+merge from legacy `Hammertime-Dev`), `SessionTitleFormatter` & `TerminalSmartTitleResolver`, `CloseConfirmation`.
- **`SessionRadar/`**: `SessionRadarModels`, `MacOSProcessScanner` (Darwin `libproc`/`sysctl`), `AgentSessionStoreScanner` (read-only `agy` SQLite + isolated WAL snapshot + `transcript.jsonl` cache, `codex`/`claude` JSONL), `LiveInstanceSessionRegistry` (`live-instances/pid-*.json` peer discovery across Dev/Release), `SessionRadarEngine`.
- **`Control/`**: `ControlProtocol` (`ControlRequest` incl. `openStage`, `ControlAgentEvent`, `ControlResponse`, `ControlSocketPath`), `StageTargetValidator`, `ControlSocketServer` / `ControlSocketClient` (Unix domain socket IPC on `hammertime.sock`), `HammertimeCLIParser`, `HookCommandSupport`, and native agent hook mappers/installers: `ClaudeHookSupport`, `AgyHookSupport`, `CodexHookSupport`.
- **`Git/`**: `GitService` + `GitService+Log` + `GitWorktreeService` + `GitWorktreeModels` (async `git` runner: status, diff, hunk patch apply, stage/unstage, discard, commit/amend, fetch/pull/push, branch switch/create, stash CRUD, two-phase Git Log loading, revision operations, repo-local `<repo>/.worktrees/` and legacy `~/.hammertime/wt/` worktree lifecycle with automatic `.git/info/exclude`, rollback-safe local promotion, and conflict-safe squash-merge), `GitStatusParser`, `GitDiffParser`, `GitGutterDiff`, `GitLogModels`, `GitLogParser`, `GitLogGraphEngine`, `GitModels`, `GitDiagnostics`.
- **`Config/`**: `HammertimeConfig`, `HammertimeConfigWriter`, `HammertimePlugin` (`HammertimePluginLoader`, `PluginAction`), `PluginActionService` (background/terminal/hook execution), `CLIFormatterService` (stdin/stdout external formatters), `HammertimeTheme` (`HammertimeColorPalette`, `HammertimeThemePresets`, `GhosttyThemeParser`).
- **`Search/`**: `RipgrepSearchService` (`rg --json` streaming parser with `git grep` and native Swift search fallbacks).
- **`Terminal/`**: `TerminalLinkDetector` (`path:line[:col]` extraction).

### `Sources/HammertimeApp/` (AppKit UI & macOS integration)
- **`AppMain.swift`**: `HammertimeAppDelegate`, menu bar, `MainWindowController` (window orchestration, save/format pipeline, git & watcher coordination, agent control server lifecycle, plugin execution, theme application).
- **`DesignSystem/`**: Three-layer 90/8/2 Islands design system (`HTDesignTokens`, `HTColors`, `HTTypography`, `HTThemeRefreshable`, `HTChromeControls`, `HTIslandView`, `HTIsolationChipView`, `HTStatusDotView`, `HTSegmentedPillView`, `HTActionButton`, `HTBifrostHammerView` + `HTSplitFlapAnimator`).
- **Layout & Views**: `Shell/` (`MainShellToolbarView`, `TerminalStageDeckViewController`), `Sidebar/` (`WorkspacePodsListViewController`, `WorkspacePodCardView`, `WorkspacePodTerminalRowView`), `Worktrees/` (`WorktreePromptSheetController`, `WorktreeMergeSheetController`, `WorktreeOverlayBridge`), `Stage/` (`RightStagePanelViewController`, `StageWebPreviewViewController`, `StageMarkdownRenderer`, `StageBridgeScript`), `ToolRailView`, `LeftSidebarViewController`, `MainWorkspaceHostViewController`, `MainAreaViewController`, `GitLog/` (`GitLogDockViewController`, `GitLogBranchesViewController`, `GitLogTableViewController`, `GitLogInspectorViewController`, `GitLogGraphCellView`, `GitLogGeometry`), `ProjectTreeViewController`, `EditorDocumentViewController`, `EditorLanguage`, `EditorNonTextViews`, `DiffContentView`, `TerminalTabContentView`.
- **Panels & System Services**: `QuickOpenPanelController`, `FindInFilesPanelController`, `CommandPalettePanelController`, `SettingsWindowController`, `OnboardingWindowController`, `KeymapsWindowController`, `GitConsoleWindowController`, `HammertimeNamePrompt`, `AgentNotificationManager`, `FileAssociationService`, `HammertimeIcons`.

### `Sources/HammertimeCLI/`
- **`main.swift`**: `hammer` CLI dispatching `event`, `hook <claude|agy|codex>`, `install-hooks <claude|agy|codex> [--uninstall]`, `open`, `open-stage`, `diff`, and `notify`.

---

## 5. Core State Model

- **`AppWorkspaceState`**: Multi-workspace root state holding `workspaces: [WorkspaceContext]`, `activeWorkspaceID`, `isSidebarVisible`, `visibleSections`, and `sidebarWidth`.
- **`WorkspaceContext`**: Per-repository state (`id`, `rootURL`, `name`, `mainPaneRoot: MainPaneNode`, `activeGroupID`, `recentFileURLs`, `agentTracker: AgentChangeTracker`, in-memory `reviewComments: [InlineReviewComment]`, `lastFocusedTerminalTabID`).
- **`MainPaneNode` / `MainTabGroup` / `MainTabItem`**: Binary split layout of tab groups tracking `tabAccessOrder` (for LRU eviction) and unified `MainTabKind` (`.file`, `.diff`, `.projectTree`, `.terminal`).
- **`TerminalSession` / `TerminalWorkItem` / `AgentSessionState`**: Terminal metadata (`workingDirectory`, `foregroundProcess`, `activity`, `lastCommandDurationNanos`, `lastExitCode`) paired with `AgentSessionState` (`status: .idle | .working | .needsInput | .done | .error`, `currentTask`, `attentionReason`, `subagents: [AgentSubagentState]`).
- **`HammertimeProject` / `SavedWorkspaceSnapshot`**: Serializable multi-workspace window snapshots persisted by `HammertimeProjectStore` (shared across Release and Dev under `~/Library/Application Support/Hammertime` by default unless `--isolated-dev` is passed, with `storeRevision` optimistic merging, `flock` coordination, saved terminal session restoration, and empty split branch collapse).
- **`HammertimeConfig`**: Effective merged configuration containing UI/editor settings, `theme` + `themes: [HammertimeColorPalette]`, `agents: [AgentPreset]`, `formatOnSave` + `formatters: [FormatterPreset]`, `actions: [PluginAction]`, and loaded `plugins: [HammertimePlugin]`.

---

## 6. Key Data Flows

### 6.1 Agent Hooks & Control Socket
1. When `enable_agent_control` is enabled, `HammertimeAppDelegate` runs `ControlSocketServer` on a per-process Unix domain socket (`hammertime-<pid>.sock`) plus default symlink `hammertime.sock` (omitted in dev mode) in `0o700` directories, accepting only peers whose `getpeereid` UID matches `geteuid()`.
2. Every spawned terminal receives `HAMMERTIME_SOCKET`, `HAMMERTIME_SESSION_ID`, and `HAMMERTIME_WORKSPACE_ID` in its environment.
3. Global hooks for **Claude Code** (`~/.claude/settings.json`), **Codex** (`$CODEX_HOME/hooks.json` or `~/.codex/hooks.json`), **Antigravity** (`~/.gemini/config/hooks.json`, under key `"hammertime"`), or custom plugin agents invoke `hammer hook <agent>` (or `hammer event`).
4. `HammertimeCLI` maps the hook payload to `ControlAgentEvent` and sends it over `HAMMERTIME_SOCKET` (1.0s timeout; `hook` and `event` commands never fall back to the default socket symlink).
5. `AppWorkspaceState` updates `AgentSessionState`, refreshes `Terminal Works`, triggers `AgentNotificationManager` on attention events for unfocused sessions, and exposes waiting sessions to `Cmd+J`.

### 6.2 Agent File Edit → Watcher → UI Sync
1. External edits inside `WorkspaceContext.rootURL` trigger `FSEvents` in `FileWatcher` (debounced with a bounded `1.0s` `maxCoalesceInterval`, delivering callbacks on a dedicated serial queue).
2. `AgentChangeTracker` suppresses Hammertime's own saves within a **500ms window**; external writes are recorded as agent-touched files for badges and `Cmd+E`.
3. The workspace refreshes project trees, Git status/stashes, editor Git gutter markers (`git diff --no-color HEAD`), open `Diff` tabs, and open `Code` tabs (auto-reloading clean buffers or displaying a non-destructive **Reload / Keep** banner on dirty buffers).

### 6.3 Editor Context & Inline Diff Review → Agent Terminal
1. Pressing `Cmd+Shift+L` (or right-click **Send to Terminal ▸**) formats the active editor/diff selection via `InlineReviewFormatter.formatEditorReference` as `@relative/path:Lstart-Lend ` (reference-only, no snippet bloat).
2. In `DiffContentView`, users attach `InlineReviewComment` notes to hunks or selected lines (unified or side-by-side `.old`/`.new`). Clicking **Send Review → Agent** formats all pending workspace comments via `InlineReviewFormatter.formatReviewPrompt`.
3. Text is injected directly into the target terminal PTY via Ghostty bracketed paste (`AppTerminalView.paste(text:)`) without touching the system clipboard or auto-submitting premature newlines.

### 6.4 Terminal Link Navigation (`Cmd+Click` / OSC 8)
1. `Cmd+Click` in `HammertimeTerminalSurfaceView` reads the clicked viewport row directly from `libghostty` via `TerminalSurface.viewportCellAtCursor()` and `readViewportRow(_:)` (`ghostty_surface_read_text`).
2. `TerminalLinkDetector` extracts `path:line[:col]` (ignoring URLs and timestamps), resolves relative paths against terminal `cwd` then `WorkspaceContext.rootURL`, and opens or focuses the `.file` tab at the target line/column.

### 6.5 Save & CLI Formatting Pipeline
1. On `Cmd+S` (`saveTab`) or `Opt+Shift+F` (`formatActiveDocument`), `CLIFormatterService` runs the matching `[[formatters]]` command over stdin/stdout off the main actor with a 10s timeout and placeholder expansion (`{file}`, `{path}`, `{relative_path}`, `{root}`).
2. If the buffer stays unchanged while formatting is in flight, formatted text replaces the buffer while preserving cursor and scroll position and writes cleanly with `AgentChangeTracker` suppression; concurrent edits or formatter errors never discard user input.

---

## 7. Configuration, Plugins & Themes

Configuration layers merge in ascending precedence:
1. Built-in defaults (`HammertimeConfig.defaultAgents`, built-in theme presets including `islands-dark`, `islands-light`, `hammer-forge`)
2. Global plugins (`~/.config/hammertime/plugins/*/plugin.toml`)
3. Global config (`~/.config/hammertime/config.toml`)
4. Project plugins (`<workspace>/.hammertime/plugins/*/plugin.toml`)
5. Project config (`<workspace>/.hammertime.toml`)

- **Declarative Plugins (`plugin.toml`)**: Zero-runtime manifests (no JS/WASM VM) contributing `[[themes]]`, `[[agents]]` (with `env`, `install_hooks`, `uninstall_hooks`), `[[formatters]]`, and `[[actions]]` scoped to `.editor`, `.fileTree`, or `.global` (executed in background or terminal with `HAMMERTIME_FILE`, `HAMMERTIME_LINE`, `HAMMERTIME_SELECTION`, `HAMMERTIME_WORKSPACE`, `HAMMERTIME_SOCKET`, `HAMMERTIME_PLUGIN_DIR`, `HAMMERTIME_CLI`).
- **Themes & 90/8/2 Islands**: `.system`, `.dark`, `.light` (defaulting to `Islands Dark` / `Islands Light`), `.ghostty` (parsed from `~/.config/ghostty/config` with symlink-safe theme lookup), built-in presets (`islands-dark`, `islands-light`, `hammer-forge`, `ayu-dark`, `tokyo-night`, `catppuccin-mocha`, `catppuccin-latte`, `gruvbox-dark`, `nord`, `solarized-light`), and custom `[[themes]]` with deterministic 4-step surface & semantic signal derivation, applied live across AppKit chrome, `STPluginNeon` syntax, and Ghostty terminals.
- **Terminal Config**: `~/.config/ghostty/config` is inherited directly by `libghostty` when `.ghostty` theme is active.

---

## 8. Keybindings & Entrypoints

Entrypoints:
- **GUI**: `File -> Open...` (`⌘O`), `+ Add ▾` in sidebar, Recent Projects / saved `HammertimeProject`, folder/file Drag & Drop, and macOS document/folder handlers (`Info.plist`).
- **CLI**: `hammer open <path[:line[:col]]>`, `hammer open-stage <url-or-path> [--tab preview|diff|source|web]`, `hammer diff <path>`, `hammer notify`, `hammer event`, `hammer hook <claude|agy|codex>`, `hammer install-hooks <claude|agy|codex> [--uninstall]`.

Key shortcuts (full searchable reference in-app via **Help → Keyboard Shortcuts**):

| Shortcut | Scope | Action |
| --- | --- | --- |
| `⌘1` / `⌘2` (`⌥F12`) / `⌘9` / `⌘⇧9` | Global | Project Files / Unified Workspaces & Terminals Pods / Git sidebar / Git Log Tree dock |
| `⌘⇧O` / `⌘E` / `⌘⇧E` / `⌘⇧F` | Global | Quick Open / Right Stage Panel / Recent & Agent Files / Find in Files (`rg`) |
| `⌘⇧P` | Global | Command Palette (plugin actions & live theme switcher) |
| `⌘J` | Global | Jump to next terminal needing attention |
| `⌘⇧L` | Editor / Diff | Send selection reference (`@path:Lstart-Lend`) to agent terminal |
| `⌘\` / `⌘⇧\` / `⌘⇧F12` | Main Area | Split pane right / down / maximize or restore tab group |
| `⌘/` / `⌥↑` / `⌥↓` / `⌥⇧F` | Editor | Toggle comment / move lines / format document |
| `F7` / `⇧F7` | Diff | Next / previous hunk |
| `⌘K` / `⌘W` | Contextual | Commit (Git) or Clear scrollback (Terminal) / Close tab or leaf |
| `⌘,` | Global (incl. Terminal) | Open Settings |
| `Esc`, `Ctrl+*` | Terminal focused | Always passed directly to PTY (never intercepted by IDE chrome) |

---

## 9. Invariants, Technical Risks & Known Backlog

Key architectural invariants:
- **Strict target isolation**: `HammertimeCore` stays pure Swift/Foundation; all UI work runs on `@MainActor`; `git`, `rg`, formatters, plugin background actions, and file indexing execute off the main actor.
- **Filesystem & IPC safety**: All workspace file operations enforce symlink-resolved containment inside `rootURL` (`FileTreeOperations`); shell commands/arguments use strict POSIX quoting; `ControlSocketServer` enforces same-UID peers (`getpeereid`), `0o700` directories, and bounded concurrency (`maxConcurrentConnections = 16`).
- **Large-file responsiveness**: Files exceeding `large_file_threshold_bytes` (default `1 MB`) open in plain-text mode without Tree-sitter highlighting or bracket matching.
- **Ghostty surface lifecycle**: `GHOSTTY_RESOURCES_DIR` resolves bundled resources (falling back to `/Applications/Ghostty.app/Contents/Resources/ghostty` in dev), and surface creation defers until the host `NSView` has non-zero bounds and scale factor.

Tracked technical debt and future direction:
- **Known tech debt**: God-file decomposition backlog (`AppMain.swift`, `LeftSidebarViewController.swift`, `SettingsWindowController.swift`, `OnboardingWindowController.swift`) and low-severity code review items (`L1–L15`) are tracked in [TECH_DEBT.md](./TECH_DEBT.md).
- **Roadmap**: Remaining planned milestones (notably **Worktree Orchestrator** `1 Agent = 1 Git Worktree` and expanded Tree-sitter grammar coverage) are tracked in [ROADMAP.md](./ROADMAP.md).
