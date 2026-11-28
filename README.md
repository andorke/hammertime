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

## Requirements

- macOS 15.0+ (Apple Silicon / `arm64`)
- Optional: [`rg` (ripgrep)](https://github.com/BurntSushi/ripgrep) for **Find in Files**
- Building from source: Xcode / Swift 6.0+ toolchain

## Installation

1. Download `Phasm-0.2.0-arm64.zip` from [GitHub Releases](../../releases).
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

## Keyboard Shortcuts

### File & Navigation

| Shortcut | Action |
| --- | --- |
| `Cmd+N` | New File |
| `Cmd+O` | Open Workspace / File |
| `Cmd+Shift+O` | Quick Open |
| `Cmd+E` | Recent & Agent Files |
| `Cmd+S` | Save |
| `Cmd+W` | Close Tab |
| `Cmd+Q` | Quit Phasm |

### Editing & Search

| Shortcut | Action |
| --- | --- |
| `Cmd+Z` / `Cmd+Shift+Z` | Undo / Redo |
| `Cmd+F` | Find |
| `Cmd+Opt+F` | Find and Replace |
| `Cmd+G` / `Cmd+Shift+G` | Find Next / Find Previous |
| `Cmd+Shift+F` | Find in Files |
| `Cmd+Click` / `Opt+Shift+Click` | Add Cursor (Multi-cursor) |

### View & Layout

| Shortcut | Action |
| --- | --- |
| `Cmd+1` | Project Files |
| `Cmd+2` / `Opt+F12` | Toggle Terminal Works |
| `Cmd+9` | Git Sidebar |
| `Cmd+Shift+F12` | Toggle Workspace Sidebar |
| `Cmd+\` | Split Pane Right |
| `Cmd+Shift+\` | Split Pane Down |

### Git

| Shortcut | Action |
| --- | --- |
| `Cmd+K` | Commit |
| `F7` | Next Change |
| `Shift+F7` | Previous Change |

### Terminal

| Shortcut | Action |
| --- | --- |
| `Cmd+T` | New Terminal Tab |
| `Cmd+D` | Split Vertically |
| `Cmd+Shift+D` | Split Horizontally |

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
