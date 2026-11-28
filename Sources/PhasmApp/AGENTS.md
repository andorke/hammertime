# PhasmApp

AppKit desktop interface, window orchestration, and macOS system integration for Phasm.

## Project Tree Context Menu
- Right-clicking `ProjectTreeViewController`'s `ProjectOutlineView` resolves targets using macOS outline selection conventions: if `clickedRow` is in `selectedRowIndexes`, actions target all selected rows; if `clickedRow >= 0` is unselected, actions target only that row; clicking empty space produces no item targets and `targetDirectory(for:)` falls back to `currentRootURL`.
- When a workspace root is open, the context menu uses IntelliJ IDEA-style grouping: `New ▸ (File, Directory)` · `Cut / Copy / Paste / Duplicate` · `Rename...` (single target only) · `Delete...` · `Copy Path/Reference ▸ (Absolute Path, Path From Content Root, File Name)` (when targets exist) · `Open In ▸ (Finder, Terminal)` · `Expand All / Collapse All` (when a directory is targeted or no item is targeted) · `Reload from Disk`.
- `Cut`, `Copy`, and `Duplicate` are enabled only when targets exist; `Paste` is enabled only when `NSPasteboard.general` contains file URLs.
- Git actions (stage, unstage, diff) belong in the Git sidebar rather than the file tree context menu.

## Project Tree Shortcuts
- `ProjectOutlineView` uses IntelliJ-style tree bindings rather than Finder's `Enter`-to-rename: when focused, `Enter`/`Return` opens selected files or toggles selected folders, `Shift+F6` renames a single selected item, `Delete` (forward delete) or `Cmd+Backspace` deletes selected items, `Cmd+C/X/V` copy/cut/paste via `NSMenuItemValidation` responder actions, `Cmd+D` duplicates selected items, `Cmd+Shift+C` copies absolute paths, and `Cmd+Opt+Shift+C` copies paths relative to the content root.
- `ProjectOutlineView.performKeyEquivalent(with:)` guards `Cmd+D`, `Cmd+Shift+C`, `Cmd+Opt+Shift+C`, and `Cmd+Backspace` with `window?.firstResponder === self` so global shortcuts such as `Cmd+D` (`Terminal -> Split Vertically`) remain active outside the file tree.

## Project Tree File Operations
- Creation (`New File`, `New Directory`) and `Rename` prompt through `PhasmNamePrompt` rather than inline `NSOutlineView` cell editing; rename requires a single target, trims whitespace, blocks overwriting a different existing path (`CocoaError(.fileWriteFileExists)`), and allows case-only renames.
- `Copy` and `Cut` write selected file URLs to `NSPasteboard.general`, and `Cut` records `cutURLs` for move tracking. `Paste` resolves the destination directory (targeted directory, parent of targeted file, or workspace root), moves items only when `cutURLs` is non-empty and matches the pasteboard URL set (otherwise copies), skips self/descendant destinations and same-directory moves, computes collision-free targets with `FileTreeOperations.uniqueDestinationURL(for:in:fileManager:)`, and invokes `onDidRenameItem` for moved items.
- `Duplicate` copies each targeted item into its parent directory using `FileTreeOperations.uniqueDestinationURL(for:in:fileManager:)` and refreshes the tree.
- `Delete` deduplicates nested selections to top-level URLs, requires `NSAlert` confirmation ("Move ... to Trash?"), moves items with `FileManager.default.trashItem(at:resultingItemURL:)`, emits `onDidDeleteItems` for trashed URLs, and surfaces failures (such as volumes without a Trash) via `showErrorAlert`.
- `Copy Path/Reference` formats targeted URLs with `FileTreeOperations.formatCopyPath(_:style:rootURL:)`, joins multiple values with `"\n"`, and writes plain text to `NSPasteboard.general`.
- `Open In ▸ Finder` selects targeted URLs via `NSWorkspace.shared.activateFileViewerSelecting(_:)` (or opens `currentRootURL` when no item is targeted); `Open In ▸ Terminal` passes `targetDirectory(for:)` to `onOpenInTerminal`, opening a new terminal tab at that directory via `MainWindowController`.
- `Expand All` expands targeted directories (or `rootNodes` when no directory is targeted) bounded to depth `8` and `500` nodes; `Reload from Disk` reloads the tree while preserving expanded directory URLs.

## Workspace Tab and Git Sync
- `MainAreaViewController` forwards `ProjectTreeViewController` callbacks (`onOpenInTerminal`, `onDidRenameItem`, `onDidDeleteItems`) through `onOpenInTerminal`, `onDidRenameFileTreeItem`, and `onDidDeleteFileTreeItems` to `MainWindowController`.
- On rename or cut-paste move (`onDidRenameFileTreeItem`), `MainWindowController` runs `WorkspaceContext.handleRenamedItem(from:to:)`, syncs UI, refreshes project trees and open diff tabs in the active workspace, and refreshes git state.
- On Trash deletion (`onDidDeleteFileTreeItems`), `MainWindowController` runs `WorkspaceContext.handleDeletedItems(at:)`, evicts closed tab IDs from `diffCache`, syncs UI, refreshes project trees and open diff tabs in the active workspace, and refreshes git state.

## Antigravity Hooks Menu
- `PhasmAppDelegate.makeMainMenu()` places `Install Antigravity Hooks` (`#selector(toggleAntigravityHooks(_:))`) in the `Terminal` menu after `Install Claude Code Hooks`.
- `PhasmAppDelegate.validateMenuItem(_:)` gates `Install / Uninstall Antigravity Hooks` and the shared hooks separator on `windowController?.isAgentControlEnabled` (`enable_agent_control` in global or workspace config), hiding and disabling the item when agent control is off and setting the title to `Uninstall Antigravity Hooks` when `AgyHooksInstaller.isInstalled()` is `true` or `Install Antigravity Hooks` otherwise.
- `MainWindowController.toggleAntigravityHooks(menuItem:)` guards on `isAgentControlEnabled` and toggles the `"phasm"` entry in `~/.gemini/config/hooks.json` via `AgyHooksInstaller.uninstall()` or `AgyHooksInstaller.install(phasmExecutablePath:)` using `resolvePhasmCLIPath()`, warning via `NSAlert` when the `phasm` CLI binary is missing next to the app executable and displaying an error alert if filesystem updates throw.
- Antigravity integration relies on global `~/.gemini/config/hooks.json` and the existing `PHASM_SOCKET` / `PHASM_SESSION_ID` terminal control environment, without injecting per-launch `--settings` flags or modifying `PhasmConfig.defaultAgents`.

## Codex Hooks Menu
- `PhasmAppDelegate.makeMainMenu()` places `Install Codex Hooks` (`#selector(toggleCodexHooks(_:))`) in the `Terminal` menu after `Install Antigravity Hooks`.
- `PhasmAppDelegate.validateMenuItem(_:)` gates `Install / Uninstall Codex Hooks` and the shared hooks separator on `windowController?.isAgentControlEnabled` (`enable_agent_control` in global or workspace config), hiding and disabling the item when agent control is off and setting the title to `Uninstall Codex Hooks` when `CodexHooksInstaller.isInstalled()` is `true` or `Install Codex Hooks` otherwise.
- `MainWindowController.toggleCodexHooks(menuItem:)` guards on `isAgentControlEnabled` and toggles Phasm hook entries in `CodexHooksInstaller.defaultHooksURL` (`$CODEX_HOME/hooks.json` or `~/.codex/hooks.json`) via `CodexHooksInstaller.uninstall(hooksURL:)` or `CodexHooksInstaller.install(hooksURL:phasmExecutablePath:)` using `resolvePhasmCLIPath()`, warning via `NSAlert` when the `phasm` CLI binary is missing next to the app executable and displaying an error alert if filesystem updates throw.
- Codex integration relies on global `$CODEX_HOME/hooks.json` (`~/.codex/hooks.json`) and the existing `PHASM_SOCKET` / `PHASM_SESSION_ID` terminal control environment, without modifying `PhasmConfig.defaultAgents` or `~/.codex/config.toml`.
