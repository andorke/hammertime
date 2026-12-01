# Hammertime Roadmap

Planned capabilities building on the core AIDE architecture (native macOS AppKit + `libghostty` + `STTextView` + Git diff), keeping the zero-LSP, low-overhead design.

---

## 1. Local Control API & Enhanced `Terminal Works`

Foundation layer for agent observability, notifications, and lightweight extensions.

- **Control Socket & CLI (`hammertime.sock` / `hammer`)**:
  - Local Unix domain socket started by Hammertime; every spawned terminal receives `HAMMERTIME_SOCKET`, `HAMMERTIME_SESSION_ID`, and `HAMMERTIME_WORKSPACE_ID` in its environment.
  - CLI entrypoint (`hammer open <path[:line]>`, `hammer diff <path>`, `hammer event`, `hammer hook <claude|agy|codex>`, `hammer install-hooks`, `hammer notify`) for scripts, hooks, and agents.
- **Agent Event Reporting**:
  - Lightweight hook/event adapters for CLI agents (Claude Code hooks, Codex, Antigravity, OpenCode) pushing structured events (`task_started`, `subagent_spawned`, `subagent_finished`, `needs_approval`, `idle`, `error`, usage/duration).
- **Rich `Terminal Works` UI**:
  - Expandable subagent tree and active task summary under each terminal row.
  - Explicit attention states (`working`, `needs input`, `done`, `error`).
- **Attention Queue**:
  - macOS notifications on `needs_approval` / completion for unfocused sessions.
  - Global shortcut (e.g. `Cmd+J`) cycling focus exclusively across terminals waiting for user action.

---

## 2. Inline Review -> Agent & Editor Context Sending

Tight feedback loop between diff/code inspection and CLI agents.

- **Inline Diff Comments**:
  - Add inline review comments on lines or hunks in `DiffView` (GitHub PR style), stored per workspace.
  - **Send Review -> Agent**: assemble all pending comments (`path:L10-L25`, code snippet, note) into a compact structured prompt and inject into the target terminal PTY via bracketed paste.
- **Send Selection from Editor**:
  - Shortcut (e.g. `Cmd+Shift+L`) sends `@relative/path:Lstart-Lend` (with optional snippet) to the active agent terminal.

---

## 3. Worktree Orchestrator (`1 Agent = 1 Git Worktree`)

Parallel, conflict-free agent execution inside the same repository.

- **One-Click Worktree Launch**:
  - `+ Add ▾` -> **New Agent in Worktree** creates an isolated worktree outside the repo tree (e.g. `~/.local/share/hammertime/worktrees/<repo>/<branch>`) and starts the chosen `AgentPreset` there.
- **Hierarchical Workspace Sidebar**:
  - Display active worktrees nested under their parent `WorkspaceContext`.
- **Worktree Lifecycle Actions**:
  - Diff against base branch, merge/squash into base, and clean up worktree + branch from the sidebar.

---

## 4. Editor Enhancements (Themes, Grammars, CLI Formatters)

- **Themes**:
  - Auto-sync color palette from `~/.config/ghostty/config` (matching terminal and editor out of the box).
  - Built-in theme presets (`islands-dark`, `islands-light`, `hammer-forge`, and classic themes) configurable via `config.toml`.
- **Syntax Coverage**:
  - Expand Tree-sitter language grammars beyond the initial bundled set in `STPluginNeon`.
- **CLI Auto-Formatters**:
  - Zero-LSP `[[formatters]]` configuration in `config.toml` / `.hammertime.toml` mapping extensions to external CLI formatters (`swift-format`, `biome`, `prettier`, `ruff`, `rustfmt`, etc.).
  - Run on save or via shortcut over stdin/stdout while respecting `AgentChangeTracker` suppression.
- **Gutter Git-Diff & Code Editing Ergonomics**:
  - Live gutter diff markers (added / modified / deleted) in `STTextView` synced with git and agent edits.
  - Lightweight code editing ergonomics: auto-close brackets/quotes, smart auto-indent, `Cmd+/` toggle line comment, `Opt+Up/Down` move lines, and matching bracket highlight.

---

## 5. Lightweight Declarative Plugins

Extensible workflow without an embedded JS/WASM runtime.

- **Plugin Manifests** (`~/.config/hammertime/plugins/<name>/plugin.toml`):
  - **Agent Adapters**: declare custom CLI agents and their hook/status integration for `Terminal Works`.
  - **Custom Actions**: context menu / command palette actions invoked with `HAMMERTIME_FILE`, `HAMMERTIME_LINE`, `HAMMERTIME_SELECTION`, `HAMMERTIME_WORKSPACE`, `HAMMERTIME_SOCKET`, and `HAMMERTIME_PLUGIN_DIR`.
  - **External Formatters & Themes**: packaged using the same config primitives.
