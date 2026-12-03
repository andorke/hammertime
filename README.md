<p align="center">
  <img src="Packaging/AppIcon.png" width="96" height="96" alt="Hammertime Icon">
</p>

<h1 align="center">Hammertime</h1>

<p align="center">
  English | <a href="README.ru.md">Русский</a> · <a href="https://andorke.github.io/hammertime/">Website</a>
</p>

<p align="center">
  A lightweight, 100% native macOS 15+ AppKit &amp; Swift IDE built around CLI AI agents — pairing an embedded GPU-accelerated <a href="https://ghostty.org/">Ghostty</a> terminal and <a href="https://github.com/krzyzanowskim/STTextView">STTextView</a> editor with Tree-sitter highlighting, multi-workspace support, keyboard-first navigation, and Git inline review.
</p>

<p align="center">
  <img src="docs/assets/screenshot.png" alt="Hammertime Screenshot">
</p>

## Why Hammertime

- **Lightweight & Native** — 100% native macOS 15+ AppKit & Swift with zero Electron or WebView bloat. Instant startup, GPU-accelerated embedded Ghostty terminal, STTextView with Tree-sitter syntax highlighting, and automatic LRU cleanup of unmodified tabs.
- **Fast, Effortless Navigation** — Built for a keyboard-first workflow: Quick Open (`⌘⇧O`), slide-out Right Stage Panel (`⌘E` — Diff/Source + native `WKWebView` Preview with `hammer open-stage`), Recent & Agent Files (`⌘⇧E`), ripgrep-powered Find in Files (`⌘⇧F`), Command Palette (`⌘⇧P`), 4-pane Git Log Tree (`⌘⇧9`), unified Workspace Pods sidebar (`⌘2`), `Terminal | Split | Swarm` stage layouts, Git Worktree Orchestrator (`WT` vs `Local`), and instant jump (`⌘J`) to the next terminal needing attention.
- **Multiple Workspaces** — Open and work across multiple repositories side by side in a single window, monitor all terminals and agent tasks live across workspaces, and apply per-workspace `.hammertime.toml` overrides.
- **Deep CLI AI Agent Integration** — Native hook support for **Claude Code**, **Codex**, and **Antigravity** via the bundled `hammer` CLI, built-in preset for **OpenCode**, custom CLI agents via config, live activity states (`Working`, `Needs Input`, `Done`, `Error`, `Idle`), `⌘⇧L` / **Send to Terminal** (`@path:L10` or `@path`), inline Git diff review comments sent straight to an active agent terminal, and live badges on agent-edited files.

## Highlights

### Multiple Workspaces & Live Terminal Monitoring

Open and manage multiple repositories side by side in a single window. Track every running terminal and AI agent task live from the sidebar across all workspaces, and jump straight to the next terminal needing attention with `⌘J`.

<p align="center">
  <img src="Sources/HammertimeApp/Resources/Onboarding/workspaces-terminal-works.png" width="360" alt="Workspaces & Terminals">
</p>

### Unified Tab Space & Keyboard Navigation

Project files, Tree-sitter code editors, Git diffs, and terminals/agents share one unified tab space with flexible splits (`⌘\` right, `⌘⇧\` down), drag-and-drop tab movement across panes, and automatic LRU cleanup of old unmodified tabs. Toggle sidebars anytime with `⌘1` (Files), `⌘2` (Terminals), and `⌘9` (Git).

| Shortcut | Action |
| --- | --- |
| `⌘⇧O` | Quick Open |
| `⌘E` | Toggle Right Stage Panel (`Diff & Source` / `Preview`) |
| `⌘⇧E` | Recent & Agent Files |
| `⌘⇧9` | Toggle Git Log Tree Dock |
| `⌘⇧F` | Find in Files (`ripgrep`) |
| `⌘⇧P` | Command Palette |
| `⌘J` | Next Attention Terminal |
| `⌘⇧L` | Send Selection to Agent |
| `⌘\` / `⌘⇧\` | Split Pane Right / Down |

<p align="center">
  <img src="Sources/HammertimeApp/Resources/Onboarding/unified-tabs.png" width="360" alt="Unified Tab Space">
</p>

### CLI AI Agents & Live Hooks

Monitor live agent activity across workspaces with native hook support for **Claude Code**, **Codex**, and **Antigravity** (`hammer install-hooks <claude|agy|codex>`), plus a built-in preset for **OpenCode** (or configure any custom CLI agent):

- **Working** — agent is actively running a task
- **Needs Input** — waiting for approval or reply (amber row; jump with `⌘J`)
- **Done** — task finished
- **Error** — command or hook reported an error
- **Idle** — ready for the next prompt

Press `⌘⇧L` or right-click any editor selection, diff, file, or Git entry and choose **Send to Terminal** to insert `@path:L10` or `@path` into an agent terminal, with live badges on agent-edited files.

<p align="center">
  <img src="Sources/HammertimeApp/Resources/Onboarding/agent-hooks.png" width="360" alt="Terminals & Agent Hooks">
</p>

### Git & Inline Code Review

Inspect diffs, stage or revert individual hunks, stash work, switch branches, and fetch/pull/push from the Git sidebar (`⌘9`). Click any diff line to write an inline review comment and send it straight to an active agent terminal with exact file and line context.

<p align="center">
  <img src="Sources/HammertimeApp/Resources/Onboarding/git-inline-review.png" width="360" alt="Git & Inline Code Review">
</p>

### Config, Plugins & Themes

Customize global settings in `~/.config/hammertime/config.toml` or per-project overrides in `.hammertime.toml` to define custom CLI agents, formatters on save, declarative plugin actions (`~/.config/hammertime/plugins/` and `.hammertime/plugins/`), and built-in or custom themes (including `Islands Dark`, `Islands Light`, `Hammer Forge`, and live Ghostty theme sync).

> View all keyboard shortcuts anytime in-app via **Help → Keyboard Shortcuts**.

## Requirements

- macOS 15.0+ (Apple Silicon / `arm64`)
- Optional: [`rg` (ripgrep)](https://github.com/BurntSushi/ripgrep) for **Find in Files**
- Building from source: Xcode / Swift 6.0+ toolchain

## Installation

### Install an available build

Download the release archive from [GitHub Releases](../../releases) in your browser and unpack it. Install that local app with:

```bash
./Scripts/install.sh --bundle /path/to/Hammertime.app
```

The installer has no download step and requires no Homebrew. It validates the bundle, prepares a copy beside the target, and keeps the previous app for recovery. Use `--dir` for a custom installation directory. Dev bundles target `Hammertime-Dev.app` separately.

### Update without losing work

1. Quit Hammertime with `⌘Q`. It saves your windows and editor buffers while terminal shells, agents and commands continue in the bundled stock tmux runtime.
2. Install the new local bundle.
3. Open Hammertime. It reconnects the existing terminals and restores your windows, Split/Swarm layout, focus and unsaved UTF-8 editor text.

```bash
/path/to/new/Hammertime.app/Contents/MacOS/hammer update \
  --bundle /path/to/new/Hammertime.app --target /Applications/Hammertime.app
```

The command installs the closed app without launching it. Unsaved changes reopen in the editor and external file changes are reported as conflicts. Undo history is not transferred. Close a terminal tab or its window to end that session.

The first transition from an older app with direct PTYs requires finishing that work and quitting normally. An incompatible runtime, an older peer writing the shared store, or an active GUI-owned Git/formatter/plugin operation postpones the update. Missing terminal sessions remain placeholders during an update, even with automatic session restore enabled. A live or unknown owner is never replaced with an automatic `resume`.

If the compatible target is still open, `hammer update` coordinates its exit and relaunch. Its transaction, checkpoint and installer log are stored under `~/Library/Application Support/Hammertime/updates/<transaction-id>/`. After the old and new interfaces have exited, `hammer recover-update --transaction <uuid>` can restore the compatible previous bundle and reconnect the same processes.

## Building from Source

```bash
swift build
swift test
./Scripts/build-app.sh --release --no-install
./Scripts/build-app.sh --debug --dev --no-install
```

Stock tmux 3.8, libevent 2.1.13 and jemalloc 5.4.0 are built offline from the verified archives in `Vendor/terminal-runtime-sources/`, without upstream patches. SwiftPM resolves the pinned app dependencies. `--no-install` only prepares a bundle; a running app in the output directory is preserved and the new candidate path is printed. `--install` uses the coordinated updater; `--out` and `--install-dir` select custom directories. No running GUI is force-killed. Build numbers increase with the UTC build timestamp or an explicit numeric `HAMMERTIME_BUILD_NUMBER`.

Persistent shells use a matching immutable `hammer` on `PATH`. `HAMMERTIME_ROUTE_ID`, `HAMMERTIME_NAMESPACE_ID` and `HAMMERTIME_STORE_PATH` resolve the current GUI; an explicit `--socket` takes precedence. Hook events are journaled through the switch, ordered and deduplicated. `open`/`diff`/`notify` report temporary unavailability during the switch; they are not queued. Invalid routes never fall back to another app's socket.

## Configuration

Hammertime reads global settings from `~/.config/hammertime/config.toml` and optional per-project overrides from `.hammertime.toml` in the workspace root.

```toml
theme = "system" # "system", "dark", "light", "ghostty", "islands-dark", "islands-light", "hammer-forge", ...
editor_font_name = "SFMono-Regular"
editor_font_size = 13
tab_width = 4
left_sidebar_width = 250
right_terminal_width = 420
ignored_directories = [".DS_Store", ".build", ".git", ".swiftpm", "node_modules"]
large_file_threshold_bytes = 1048576

[[agents]]
name = "Claude Code"
command = "claude"

[[agents]]
name = "Codex"
command = "codex"
```

Default built-in agent presets: `Claude Code` (`claude`), `Codex` (`codex`), `Antigravity` (`agy`), and `OpenCode` (`opencode`).

## License

[MIT](LICENSE)
