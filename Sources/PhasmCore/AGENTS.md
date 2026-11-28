# PhasmCore

Pure Swift domain state, git/terminal models, and filesystem helpers for Phasm.

## File Tree Operations
- `FileTreeCopyPathStyle` defines `.absolutePath`, `.relativePath`, and `.fileName`.
- `FileTreeOperations.uniqueDestinationURL(for:in:fileManager:)` returns `directory/<lastPathComponent>` (standardized) when unused; on collision it appends `" copy"`, then `" copy 2"`, `" copy 3"`, etc. before the extension for files or at the end for directories and extensionless items until no file exists at the candidate path.
- Directory detection in `uniqueDestinationURL(for:in:fileManager:)` checks `fileManager.fileExists(atPath:isDirectory:)` on `sourceURL` first and falls back to `URLResourceValues.isDirectory` or `hasDirectoryPath`.
- `FileTreeOperations.formatCopyPath(_:style:rootURL:)` returns the standardized path for `.absolutePath`, `lastPathComponent` for `.fileName`, and for `.relativePath` resolves symlinks against `rootURL` returning `"."` for the root itself, the relative path inside `rootURL`, or the standardized absolute path when `rootURL` is `nil` or `url` lies outside `rootURL`.

## Workspace Tab Synchronization
- `WorkspaceContext.handleRenamedItem(from:to:) -> [UUID]` updates `fileURL` and `title` (`lastPathComponent` for `.file`, `"<name> (Diff)"` for `.diff`) on all open `.file` and `.diff` tabs in `mainPaneRoot` whose symlink-resolved path matches or descends from `oldURL`, remaps matching `recentFileURLs`, leaves `.projectTree` and `.terminal` tabs unchanged, and returns updated tab IDs.
- `WorkspaceContext.handleDeletedItems(at:) -> [UUID]` closes all open `.file` and `.diff` tabs in `mainPaneRoot` whose symlink-resolved path matches or descends from any URL in `deletedURLs`, removes matching entries from `recentFileURLs`, leaves `.projectTree` and `.terminal` tabs open, updates `activeGroupID` via `closeTab` if needed, and returns closed tab IDs.
