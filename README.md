<p align="center">
  <img src="Packaging/AppIcon.png" width="96" height="96" alt="Phasm Icon">
</p>

<h1 align="center">Phasm</h1>

<p align="center">
  A native macOS 15+ AppKit Agentic IDE built around CLI AI agents, combining an embedded <a href="https://ghostty.org/">Ghostty</a> terminal, <a href="https://github.com/krzyzanowskim/STTextView">STTextView</a> editor with Tree-sitter syntax highlighting, Git status/diff/hunk staging, project file tree, Quick Open, and Find in Files.
</p>

<p align="center">
  <img src="docs/assets/screenshot.png" alt="Phasm Screenshot">
</p>

## Highlights

### Workspaces & Terminals

Manage multiple repositories side by side in a single window and monitor every running terminal and AI agent task live from the sidebar, with quick jump (`⌘J`) to the next terminal needing attention.

<p align="center">
  <img src="Sources/PhasmApp/Resources/Onboarding/workspaces-terminal-works.png" width="360" alt="Workspaces & Terminals">
</p>

### Unified Tab Space

Project files, Tree-sitter code editors, Git diffs, and terminals/agents all live in one unified tab bar — with flexible splits, drag-and-drop tab movement across panes, and automatic LRU cleanup of old unmodified tabs.

<p align="center">
  <img src="Sources/PhasmApp/Resources/Onboarding/unified-tabs.png" alt="Unified Tab Space">
</p>

### Terminals & Agent Hooks

Track live agent activity across workspaces with native hook support for **Claude Code**, **Codex**, and **Antigravity**:

- **Working** — agent is actively running a task
- **Needs Input** — waiting for approval or reply (amber row; jump with `⌘J`)
- **Done** — task finished
- **Error** — command or hook reported an error
- **Idle** — ready for the next prompt

Right-click any editor selection, diff, file, or Git entry and choose **Send to Terminal** to insert `@path:L10` or `@path`, with live badges on agent-edited files.

<p align="center">
  <img src="Sources/PhasmApp/Resources/Onboarding/agent-hooks.png" width="360" alt="Terminals & Agent Hooks">
</p>

### Git & Inline Code Review

Inspect diffs, stage or revert individual hunks, stash work, switch branches, and fetch/pull/push from the Git sidebar. Click any diff line to write an inline review comment and send it straight to an active agent terminal with exact file and line context.

<p align="center">
  <img src="Sources/PhasmApp/Resources/Onboarding/git-inline-review.png" alt="Git & Inline Code Review">
</p>

### Config, Plugins & Themes

Customize global settings in `~/.config/phasm/config.toml` or per-project overrides in `.phasm.toml` to define custom CLI agents, formatters on save, declarative plugin actions, and built-in or custom themes (including live Ghostty theme sync).

> View all keyboard shortcuts anytime in-app via **Help → Keyboard Shortcuts**.

## Requirements

- macOS 15.0+ (Apple Silicon / `arm64`)
- Optional: [`rg` (ripgrep)](https://github.com/BurntSushi/ripgrep) for **Find in Files**
- Building from source: Xcode / Swift 6.0+ toolchain

## Installation

1. Download `Phasm-0.3.1-arm64.zip` from [GitHub Releases](../../releases).
2. Unzip and drag `Phasm.app` into `/Applications`.
3. Release builds are ad-hoc signed. If macOS Gatekeeper blocks the app on first launch, remove the quarantine attribute:

```bash
xattr -cr /Applications/Phasm.app
```

## Building from Source

```bash
swift test
./Scripts/build-app.sh --release --no-install
```

Pass `--install` instead of `--no-install` (or omit the flag) to copy the built `dist/Phasm.app` directly to `/Applications/Phasm.app`.

## Configuration

Phasm reads global settings from `~/.config/phasm/config.toml` and optional per-project overrides from `.phasm.toml` in the workspace root.

```toml
theme = "system" # "system", "dark", or "light"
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

Default built-in agent presets: `Claude Code` (`claude`), `Codex` (`codex`), `Gemini CLI` (`gemini`), and `OpenCode` (`opencode`).

## License

[MIT](LICENSE)
