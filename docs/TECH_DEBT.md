# Technical Debt & Known Limitations

## 1. Terminal `Cmd+Click` Plain-Text Link Navigation

- **Status**: Open (workaround in place, unreliable)
- **Location**: `PhasmTerminalSurfaceView.detectAndOpenPlainTextLink(with:)` in `Sources/PhasmApp/TerminalTabContentView.swift`
- **Issue**: `Cmd+Click` on plain-text `path:line[:col]` output in the terminal does not trigger link navigation reliably. (Explicit OSC 8 / Ghostty `openURL` callbacks are handled separately.)
- **Root Cause**: `GhosttyTerminal` (`Lakr233/libghostty-spm` pinned at `1.6.20260929` in `Package.swift`) declares `AppTerminalView.surface`, `TerminalSurface.rawValue` (`ghostty_surface_t`), and `TerminalSurface.quicklookWord()` as `internal`. Without direct access to the underlying surface or text-read helpers, the current implementation sends synthetic triple-clicks via `sendLeftClick(on:x:y:)` and reads `surface.readSelection()`, which does not reliably extract the clicked row.
- **Resolution Options**:
  1. **Direct `GhosttyKit` integration**: Build `Vendor/GhosttyKit.xcframework` (`Xcode.app` + `zig`) or import `GhosttyKit` directly so `PhasmApp` can invoke `ghostty_surface_read_text` over the clicked row's viewport `ghostty_selection_s`.
  2. **Upstream / Fork `Lakr233/libghostty-spm`**: Fork/PR `Lakr233/libghostty-spm` (or upgrade to Swift 6.2 + a newer upstream tag if exposed) to make `readLine(atPoint:)` / `quicklookWord(at:)` public.

## 2. Confirmation Dialog on Closing Terminals and Workspaces

- **Status**: Open
- **Issue**: Closing a terminal tab/pane or removing a workspace happens immediately without a confirmation dialog, risking accidental termination of active shells or running CLI agents.
- **Expected Behavior**: Prompt with a confirmation dialog before closing terminals (especially with active processes/agents) and workspaces.

