# Technical Debt & Known Limitations

## 1. Terminal `Cmd+Click` Plain-Text Link Navigation

- **Status**: Resolved
- **Location**: `PhasmTerminalSurfaceView.detectAndOpenPlainTextLink(with:)` in `Sources/PhasmApp/TerminalTabContentView.swift`
- **Resolution**: Vendored the `libghostty-spm` Swift wrapper into `Vendor/libghostty-spm` and exposed `TerminalSurface.gridMetrics()`, `TerminalSurface.viewportCellAtCursor()`, and `TerminalSurface.readViewportRow(_:)` backed directly by `ghostty_surface_read_text`. Replaced the synthetic triple-click workaround with direct viewport row reads at the clicked cell.



## 2. Keymaps and README
- No keymaps in readme
- Add ktymaps screen
- Add onbording to readme