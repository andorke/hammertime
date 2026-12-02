import AppKit
import HammertimeCore

@MainActor
final class ProjectTreeViewController: NSViewController {
    var onOpenFile: ((URL) -> Void)?
    var onOpenInStage: ((URL) -> Void)?
    var onOpenInTerminal: ((URL) -> Void)?
    var onWillMutatePaths: (([URL]) -> Void)?
    var onDidRenameItem: ((URL, URL) -> Void)?
    var onDidDeleteItems: (([URL]) -> Void)?
    var openTerminalTargetsProvider: (() -> [(tabID: UUID, title: String)])?
    var onSendURLsToTerminal: (([URL], UUID) -> Void)?
    var pluginActionsProvider: ((URL?) -> [PluginAction])?
    var onRunPluginAction: ((PluginAction, URL?) -> Void)?

    private let pathBar = NSView()
    private let pathLabel = NSTextField(labelWithString: "")
    private let newFileButton = HTHoverButton(
        symbolName: "doc.badge.plus",
        lucideName: "file-plus",
        iconSize: 12.5,
        pointSize: 12,
        weight: .regular,
        cornerRadius: HTDesignTokens.Radius.s,
        toolTip: "New File"
    )
    private let newFolderButton = HTHoverButton(
        symbolName: "folder.badge.plus",
        lucideName: "folder-plus",
        iconSize: 12.5,
        pointSize: 12,
        weight: .regular,
        cornerRadius: HTDesignTokens.Radius.s,
        toolTip: "New Folder"
    )
    private let expandAllButton = HTHoverButton(
        symbolName: "arrow.up.left.and.arrow.down.right",
        iconSize: 12,
        pointSize: 11,
        weight: .regular,
        cornerRadius: HTDesignTokens.Radius.s,
        toolTip: "Expand All"
    )
    private let collapseAllButton = HTHoverButton(
        symbolName: "arrow.down.right.and.arrow.up.left",
        iconSize: 12,
        pointSize: 11,
        weight: .regular,
        cornerRadius: HTDesignTokens.Radius.s,
        toolTip: "Collapse All"
    )
    private let refreshButton = HTHoverButton(
        symbolName: "arrow.clockwise",
        lucideName: "refresh-cw",
        iconSize: 12.5,
        pointSize: 12,
        weight: .regular,
        cornerRadius: HTDesignTokens.Radius.s,
        toolTip: "Refresh Files"
    )
    private let pathActionsStack = NSStackView()
    private let pathSeparator = HTHairlineView(orientation: .horizontal)

    private let emptyLabel = NSTextField(wrappingLabelWithString: "Open a workspace folder (Cmd+O)")
    private let scrollView = NSScrollView()
    private let outlineView = ProjectOutlineView()
    private let workspacePillView = HTWorkspaceStatusPillView()

    private var currentRootURL: URL?
    private var cachedResolvedRootPath: String?
    private var rootNodes: [ProjectOutlineNode] = []
    private var isReloadingTree = false
    private var ignoredNames: Set<String> = FileTreeScanner.defaultIgnoredNames
    private var agentTouchedPaths: Set<String> = []
    private var statusByRelativePath: [String: GitStatusEntry] = [:]
    private var directoryStatusByRelativePath: [String: GitFileChangeKind] = [:]
    private var cutURLs: [URL] = []
    private var activeContextNodes: [ProjectOutlineNode] = []

    override func loadView() {
        let root = ProjectTreeBackgroundView()
        view = root

        pathBar.translatesAutoresizingMaskIntoConstraints = false

        pathLabel.font = .systemFont(ofSize: 12, weight: .regular)
        pathLabel.textColor = HTColors.textSecondary
        pathLabel.lineBreakMode = .byTruncatingMiddle
        pathLabel.translatesAutoresizingMaskIntoConstraints = false
        pathLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        newFileButton.target = self
        newFileButton.action = #selector(newFileTapped)
        newFolderButton.target = self
        newFolderButton.action = #selector(newFolderTapped)
        expandAllButton.target = self
        expandAllButton.action = #selector(expandAllTapped)
        collapseAllButton.target = self
        collapseAllButton.action = #selector(collapseAllTapped)
        refreshButton.target = self
        refreshButton.action = #selector(refreshTapped)

        pathActionsStack.orientation = .horizontal
        pathActionsStack.alignment = .centerY
        pathActionsStack.spacing = 2
        pathActionsStack.translatesAutoresizingMaskIntoConstraints = false

        for button in [newFileButton, newFolderButton, expandAllButton, collapseAllButton, refreshButton] {
            pathActionsStack.addArrangedSubview(button)
            NSLayoutConstraint.activate([
                button.widthAnchor.constraint(equalToConstant: 22),
                button.heightAnchor.constraint(equalToConstant: 22),
            ])
        }

        pathBar.addSubview(pathLabel)
        pathBar.addSubview(pathActionsStack)

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("ProjectTreeColumn"))
        column.minWidth = 80
        column.maxWidth = .greatestFiniteMagnitude
        column.resizingMask = .autoresizingMask
        outlineView.addTableColumn(column)
        outlineView.outlineTableColumn = column
        outlineView.autoresizesOutlineColumn = false
        outlineView.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        outlineView.headerView = nil
        outlineView.rowHeight = 24
        outlineView.indentationPerLevel = 14
        outlineView.backgroundColor = .clear
        outlineView.style = .plain
        outlineView.selectionHighlightStyle = .regular
        outlineView.allowsMultipleSelection = true
        outlineView.dataSource = self
        outlineView.delegate = self
        outlineView.target = self
        outlineView.doubleAction = #selector(outlineDoubleClicked)
        outlineView.setDraggingSourceOperationMask([.copy], forLocal: true)
        outlineView.setDraggingSourceOperationMask([.copy], forLocal: false)
        outlineView.onCopySelection = { [weak self] in
            self?.copySelection()
        }
        outlineView.onCutSelection = { [weak self] in
            self?.cutSelection()
        }
        outlineView.onPasteItems = { [weak self] in
            self?.pasteItems()
        }
        outlineView.onDuplicateSelection = { [weak self] in
            self?.duplicateSelection()
        }
        outlineView.onRenameSelection = { [weak self] in
            self?.renameSelection()
        }
        outlineView.onDeleteSelection = { [weak self] in
            self?.deleteSelection()
        }
        outlineView.onOpenOrToggleSelection = { [weak self] in
            self?.openOrToggleSelection()
        }
        outlineView.onCopyPath = { [weak self] style in
            self?.copySelectedPaths(style: style)
        }
        outlineView.canCopyOrCut = { [weak self] in
            !(self?.selectedFileURLs().isEmpty ?? true)
        }
        outlineView.canPaste = { [weak self] in
            self?.canPasteFileURLs() ?? false
        }

        let contextMenu = NSMenu()
        contextMenu.delegate = self
        outlineView.menu = contextMenu

        scrollView.documentView = outlineView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.drawsBackground = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        emptyLabel.font = .systemFont(ofSize: 12.5)
        emptyLabel.textColor = HTColors.textSecondary
        emptyLabel.alignment = .center
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        workspacePillView.isHidden = true

        view.addSubview(pathBar)
        view.addSubview(pathSeparator)
        view.addSubview(scrollView)
        view.addSubview(emptyLabel)
        view.addSubview(workspacePillView)

        NSLayoutConstraint.activate([
            pathBar.topAnchor.constraint(equalTo: view.topAnchor),
            pathBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            pathBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            pathBar.heightAnchor.constraint(equalToConstant: HTDesignTokens.Metrics.pathBarHeight),

            pathLabel.leadingAnchor.constraint(equalTo: pathBar.leadingAnchor, constant: HTDesignTokens.Spacing.sm),
            pathLabel.trailingAnchor.constraint(lessThanOrEqualTo: pathActionsStack.leadingAnchor, constant: -HTDesignTokens.Spacing.s),
            pathLabel.centerYAnchor.constraint(equalTo: pathBar.centerYAnchor),

            pathActionsStack.trailingAnchor.constraint(equalTo: pathBar.trailingAnchor, constant: -HTDesignTokens.Spacing.s),
            pathActionsStack.centerYAnchor.constraint(equalTo: pathBar.centerYAnchor),

            pathSeparator.topAnchor.constraint(equalTo: pathBar.bottomAnchor),
            pathSeparator.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            pathSeparator.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            scrollView.topAnchor.constraint(equalTo: pathSeparator.bottomAnchor, constant: HTDesignTokens.Spacing.xs),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            emptyLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            emptyLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: HTDesignTokens.Spacing.m),
            emptyLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -HTDesignTokens.Spacing.m),

            workspacePillView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            workspacePillView.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -10),
        ])
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        let contentWidth = scrollView.contentSize.width
        guard contentWidth > 0, let column = outlineView.outlineTableColumn else { return }
        let targetWidth = max(column.minWidth, contentWidth - outlineView.intercellSpacing.width)
        if abs(column.width - targetWidth) > 0.5 || abs(outlineView.frame.width - max(column.minWidth + outlineView.intercellSpacing.width, contentWidth)) > 0.5 {
            outlineView.sizeLastColumnToFit()
        }
    }

    func update(
        rootURL: URL?,
        gitStatus: GitRepositoryStatus?,
        agentTouchedURLs: [URL],
        ignoredNames: Set<String> = FileTreeScanner.defaultIgnoredNames,
        forceTreeReload: Bool = false,
        workspaceName: String? = nil,
        branchName: String? = nil,
        showWorkspacePill: Bool = false
    ) {
        loadViewIfNeeded()

        let normalizedRoot = rootURL?.standardizedFileURL
        let rootChanged = currentRootURL != normalizedRoot
        let ignoredChanged = self.ignoredNames != ignoredNames
        currentRootURL = normalizedRoot
        if rootChanged {
            cachedResolvedRootPath = normalizedRoot?.resolvingSymlinksInPath().path
        }
        self.ignoredNames = ignoredNames

        pathLabel.stringValue = normalizedRoot?.path ?? ""
        let hasRoot = normalizedRoot != nil
        newFileButton.isEnabled = hasRoot
        newFolderButton.isEnabled = hasRoot
        expandAllButton.isEnabled = hasRoot
        collapseAllButton.isEnabled = hasRoot
        refreshButton.isEnabled = hasRoot

        let newAgentTouchedPaths = Set(agentTouchedURLs.map { $0.standardizedFileURL.resolvingSymlinksInPath().path })
        let entries = gitStatus?.entries ?? []
        let newStatusByRelativePath = Dictionary(
            entries.map { ($0.path, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let newDirectoryStatusByRelativePath = computeDirectoryStatuses(from: entries)
        let metadataChanged = agentTouchedPaths != newAgentTouchedPaths
            || statusByRelativePath != newStatusByRelativePath
            || directoryStatusByRelativePath != newDirectoryStatusByRelativePath
        agentTouchedPaths = newAgentTouchedPaths
        statusByRelativePath = newStatusByRelativePath
        directoryStatusByRelativePath = newDirectoryStatusByRelativePath

        if rootChanged || ignoredChanged || forceTreeReload {
            reloadProjectTree(preserveExpansion: !rootChanged)
        } else if metadataChanged {
            outlineView.reloadData()
        }

        emptyLabel.isHidden = normalizedRoot != nil
        scrollView.isHidden = normalizedRoot == nil

        let hasWorkspace = !(workspaceName?.isEmpty ?? true)
        workspacePillView.update(workspaceName: workspaceName, branchName: branchName)
        workspacePillView.isHidden = !showWorkspacePill || !hasWorkspace
    }

    func refreshTree() {
        guard isViewLoaded else { return }
        reloadProjectTree(preserveExpansion: true)
    }

    func revealFile(at url: URL) {
        loadViewIfNeeded()
        guard currentRootURL != nil else { return }
        if rootNodes.isEmpty {
            reloadProjectTree(preserveExpansion: false)
        }

        let targetResolved = url.standardizedFileURL.resolvingSymlinksInPath().path
        guard let rootResolved = resolvedRootPath() else { return }
        let prefix = rootResolved.hasSuffix("/") ? rootResolved : rootResolved + "/"
        guard targetResolved.hasPrefix(prefix) else { return }

        let relPath = String(targetResolved.dropFirst(prefix.count))
        let components = relPath.split(separator: "/").map(String.init)
        guard !components.isEmpty else { return }

        var candidates = rootNodes
        var matchedNode: ProjectOutlineNode?

        for (index, component) in components.enumerated() {
            let isLast = index == components.count - 1
            guard let node = candidates.first(where: { $0.node.name == component }) else {
                return
            }
            if isLast {
                matchedNode = node
            } else {
                guard node.node.isDirectory else { return }
                node.loadChildrenIfNeeded(ignoredNames: ignoredNames)
                outlineView.expandItem(node)
                candidates = node.children ?? []
            }
        }

        guard let targetNode = matchedNode else { return }
        let row = outlineView.row(forItem: targetNode)
        guard row >= 0 else { return }
        outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        outlineView.scrollRowToVisible(row)
        view.window?.makeFirstResponder(outlineView)
    }

    @objc private func newFileTapped() {
        guard let targetDir = resolvedPasteDestinationDirectory() else { return }
        createNewFile(in: targetDir)
    }

    @objc private func newFolderTapped() {
        guard let targetDir = resolvedPasteDestinationDirectory() else { return }
        createNewFolder(in: targetDir)
    }

    private func createNewFile(in targetDir: URL) {
        guard let rawPath = promptForName(
            title: "New File",
            subtitle: "In \(displayDirectoryName(for: targetDir))",
            placeholder: "filename.swift"
        ) else { return }

        guard let relativePath = validatedRelativeSubpath(rawPath) else {
            showErrorAlert(invalidPathError("File path cannot be absolute or contain '..'."))
            return
        }

        let fileURL = targetDir.appendingPathComponent(relativePath).standardizedFileURL
        guard isStrictlyContainedInRoot(fileURL) else {
            showErrorAlert(invalidPathError("File path must stay inside the workspace root."))
            return
        }

        let parentDir = fileURL.deletingLastPathComponent()
        do {
            onWillMutatePaths?([fileURL])
            try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: fileURL.path) {
                try Data().write(to: fileURL)
            }
            reloadProjectTree(preserveExpansion: true, additionalExpandedURLs: ancestorDirectories(of: parentDir))
            onOpenFile?(fileURL)
        } catch {
            showErrorAlert(error)
        }
    }

    private func createNewFolder(in targetDir: URL) {
        guard let rawPath = promptForName(
            title: "New Directory",
            subtitle: "In \(displayDirectoryName(for: targetDir))",
            placeholder: "folder-name"
        ) else { return }

        guard let relativePath = validatedRelativeSubpath(rawPath) else {
            showErrorAlert(invalidPathError("Directory path cannot be absolute or contain '..'."))
            return
        }

        let folderURL = targetDir.appendingPathComponent(relativePath).standardizedFileURL
        guard isStrictlyContainedInRoot(folderURL) else {
            showErrorAlert(invalidPathError("Directory path must stay inside the workspace root."))
            return
        }

        do {
            try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
            reloadProjectTree(
                preserveExpansion: true,
                additionalExpandedURLs: ancestorDirectories(of: folderURL.deletingLastPathComponent())
            )
        } catch {
            showErrorAlert(error)
        }
    }

    @objc private func expandAllTapped() {
        expandSubtree(rootNodes)
    }

    @objc private func collapseAllTapped() {
        outlineView.collapseItem(nil, collapseChildren: true)
    }

    @objc private func refreshTapped() {
        refreshTree()
    }

    private func expandSubtree(_ nodes: [ProjectOutlineNode]) {
        var expandedCount = 0
        expandNodesRecursively(nodes, depth: 0, maxDepth: 8, maxExpanded: 500, expandedCount: &expandedCount)
    }

    private func promptForName(
        title: String,
        subtitle: String,
        placeholder: String,
        confirmTitle: String = "Create",
        initialValue: String = ""
    ) -> String? {
        guard let rawName = HammertimeNamePrompt.run(
            title: title,
            subtitle: subtitle,
            placeholder: placeholder,
            confirmTitle: confirmTitle,
            initialValue: initialValue,
            relativeTo: view.window
        ) else { return nil }
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func validatedRelativeSubpath(_ input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("/") else { return nil }
        let cleaned = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !cleaned.isEmpty else { return nil }
        let components = cleaned.split(separator: "/", omittingEmptySubsequences: false)
        guard !components.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else {
            return nil
        }
        return cleaned
    }

    private func resolvedRootPath() -> String? {
        if let cachedResolvedRootPath {
            return cachedResolvedRootPath
        }
        guard let currentRootURL else { return nil }
        let resolved = currentRootURL.resolvingSymlinksInPath().path
        cachedResolvedRootPath = resolved
        return resolved
    }

    private func resolvedPathForContainment(_ url: URL) -> String {
        let standardized = url.standardizedFileURL
        let fileManager = FileManager.default
        var existing = standardized
        var trailing: [String] = []
        while !fileManager.fileExists(atPath: existing.path) {
            let parent = existing.deletingLastPathComponent().standardizedFileURL
            if parent == existing { break }
            trailing.append(existing.lastPathComponent)
            existing = parent
        }
        var resolved = existing.resolvingSymlinksInPath().standardizedFileURL
        for component in trailing.reversed() {
            resolved.appendPathComponent(component)
        }
        return resolved.standardizedFileURL.path
    }

    private func isStrictlyContainedInRoot(_ url: URL) -> Bool {
        guard let rootPath = resolvedRootPath() else { return false }
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        return resolvedPathForContainment(url).hasPrefix(prefix)
    }

    private func invalidPathError(_ message: String) -> NSError {
        NSError(
            domain: NSCocoaErrorDomain,
            code: NSFileWriteInvalidFileNameError,
            userInfo: [NSLocalizedDescriptionKey: message]
        )
    }

    private func displayDirectoryName(for directory: URL) -> String {
        if let rel = relativePath(for: directory), !rel.isEmpty {
            return rel
        }
        return directory.lastPathComponent
    }

    private func ancestorDirectories(of directory: URL) -> Set<URL> {
        guard let root = currentRootURL?.standardizedFileURL else { return [] }
        var result: Set<URL> = []
        var cursor = directory.standardizedFileURL
        while cursor != root && cursor.path.hasPrefix(root.path + "/") {
            result.insert(cursor)
            let parent = cursor.deletingLastPathComponent().standardizedFileURL
            if parent == cursor { break }
            cursor = parent
        }
        return result
    }

    private func expandNodesRecursively(
        _ nodes: [ProjectOutlineNode],
        depth: Int,
        maxDepth: Int,
        maxExpanded: Int,
        expandedCount: inout Int
    ) {
        guard depth < maxDepth else { return }
        for node in nodes where node.node.isDirectory {
            guard expandedCount < maxExpanded else { return }
            node.loadChildrenIfNeeded(ignoredNames: ignoredNames)
            outlineView.expandItem(node)
            expandedCount += 1
            if let children = node.children {
                expandNodesRecursively(
                    children,
                    depth: depth + 1,
                    maxDepth: maxDepth,
                    maxExpanded: maxExpanded,
                    expandedCount: &expandedCount
                )
            }
        }
    }

    private func showErrorAlert(_ error: Error) {
        let alert = NSAlert(error: error)
        alert.hideAppIcon()
        if let window = view.window {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    @objc private func outlineDoubleClicked() {
        let row = outlineView.clickedRow
        guard row >= 0, let node = outlineView.item(atRow: row) as? ProjectOutlineNode else { return }
        if node.node.isDirectory {
            if outlineView.isItemExpanded(node) {
                outlineView.collapseItem(node)
            } else {
                node.loadChildrenIfNeeded(ignoredNames: ignoredNames)
                outlineView.expandItem(node)
            }
        } else {
            onOpenFile?(node.node.url)
        }
    }

    private func selectedNodes() -> [ProjectOutlineNode] {
        outlineView.selectedRowIndexes.compactMap { row in
            outlineView.item(atRow: row) as? ProjectOutlineNode
        }
    }

    private func selectedFileURLs() -> [URL] {
        selectedNodes().map { $0.node.url.standardizedFileURL }
    }

    private func contextTargetNodes() -> [ProjectOutlineNode] {
        let clicked = outlineView.clickedRow
        guard clicked >= 0 else { return [] }
        if outlineView.selectedRowIndexes.contains(clicked) {
            return selectedNodes()
        }
        if let node = outlineView.item(atRow: clicked) as? ProjectOutlineNode {
            return [node]
        }
        return []
    }

    private func canPasteFileURLs() -> Bool {
        guard currentRootURL != nil else { return false }
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        return NSPasteboard.general.canReadObject(forClasses: [NSURL.self], options: options)
    }

    private func targetDirectory(for nodes: [ProjectOutlineNode]) -> URL? {
        if let first = nodes.first {
            let dir = first.node.isDirectory ? first.node.url : first.node.url.deletingLastPathComponent()
            return dir.standardizedFileURL
        }
        return currentRootURL?.standardizedFileURL
    }

    private func resolvedPasteDestinationDirectory() -> URL? {
        targetDirectory(for: selectedNodes())
    }

    private func openOrToggleSelection() {
        let nodes = selectedNodes()
        guard !nodes.isEmpty else { return }
        for node in nodes {
            if node.node.isDirectory {
                if outlineView.isItemExpanded(node) {
                    outlineView.collapseItem(node)
                } else {
                    node.loadChildrenIfNeeded(ignoredNames: ignoredNames)
                    outlineView.expandItem(node)
                }
            } else {
                onOpenFile?(node.node.url)
            }
        }
    }

    private func copySelection() {
        copyItems(selectedFileURLs())
    }

    private func cutSelection() {
        cutItems(selectedFileURLs())
    }

    private func pasteItems() {
        guard let destinationDir = resolvedPasteDestinationDirectory() else { return }
        pasteItems(into: destinationDir)
    }

    private func duplicateSelection() {
        duplicateItems(selectedFileURLs())
    }

    private func renameSelection() {
        let nodes = selectedNodes()
        guard nodes.count == 1, let node = nodes.first else { return }
        renameNode(node)
    }

    private func deleteSelection() {
        deleteNodes(selectedNodes())
    }

    private func copySelectedPaths(style: FileTreeCopyPathStyle) {
        copyPaths(selectedFileURLs(), style: style)
    }

    private func copyItems(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects(urls as [NSURL])
        cutURLs.removeAll()
    }

    private func cutItems(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects(urls as [NSURL])
        cutURLs = urls
    }

    private func pasteItems(into destinationDir: URL) {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        let sourceURLs = ((NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: options) as? [URL]) ?? [])
            .map(\.standardizedFileURL)
        guard !sourceURLs.isEmpty else { return }

        let normalizedCut = Set(cutURLs.map(\.standardizedFileURL))
        let isMove = !normalizedCut.isEmpty && normalizedCut == Set(sourceURLs)
        let fileManager = FileManager.default
        let destResolvedPath = destinationDir.resolvingSymlinksInPath().path
        var movedPairs: [(URL, URL)] = []
        var movedSources: Set<URL> = []
        var didMutate = false
        var firstError: Error?

        for sourceURL in sourceURLs {
            let sourceResolvedPath = sourceURL.resolvingSymlinksInPath().path
            if sourceResolvedPath == destResolvedPath || destResolvedPath.hasPrefix(sourceResolvedPath + "/") {
                continue
            }
            if isMove && sourceURL.deletingLastPathComponent().standardizedFileURL == destinationDir.standardizedFileURL {
                continue
            }

            let targetURL = FileTreeOperations.uniqueDestinationURL(for: sourceURL, in: destinationDir)
            do {
                if isMove {
                    onWillMutatePaths?([sourceURL, targetURL])
                    try fileManager.moveItem(at: sourceURL, to: targetURL)
                    movedPairs.append((sourceURL, targetURL))
                    movedSources.insert(sourceURL.standardizedFileURL)
                } else {
                    onWillMutatePaths?([targetURL])
                    try fileManager.copyItem(at: sourceURL, to: targetURL)
                }
                didMutate = true
            } catch {
                if firstError == nil {
                    firstError = error
                }
            }
        }

        if isMove {
            if firstError == nil {
                cutURLs.removeAll()
            } else if !movedSources.isEmpty {
                cutURLs.removeAll { movedSources.contains($0.standardizedFileURL) }
            }
        }

        if didMutate {
            reloadProjectTree(preserveExpansion: true, additionalExpandedURLs: ancestorDirectories(of: destinationDir))
            for (oldURL, newURL) in movedPairs {
                onDidRenameItem?(oldURL, newURL)
            }
        }

        if let firstError {
            showErrorAlert(firstError)
        }
    }

    private func duplicateItems(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let fileManager = FileManager.default
        var didMutate = false
        var firstError: Error?

        for sourceURL in urls {
            let parentDir = sourceURL.deletingLastPathComponent().standardizedFileURL
            let destinationURL = FileTreeOperations.uniqueDestinationURL(for: sourceURL, in: parentDir)
            do {
                onWillMutatePaths?([destinationURL])
                try fileManager.copyItem(at: sourceURL, to: destinationURL)
                didMutate = true
            } catch {
                if firstError == nil {
                    firstError = error
                }
            }
        }

        if didMutate {
            refreshTree()
        }
        if let firstError {
            showErrorAlert(firstError)
        }
    }

    private func renameNode(_ node: ProjectOutlineNode) {
        let oldURL = node.node.url.standardizedFileURL
        let parentDir = oldURL.deletingLastPathComponent().standardizedFileURL
        guard let rawNewName = promptForName(
            title: "Rename",
            subtitle: "In \(displayDirectoryName(for: parentDir))",
            placeholder: oldURL.lastPathComponent,
            confirmTitle: "Rename",
            initialValue: oldURL.lastPathComponent
        ) else { return }

        let newName = rawNewName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !newName.isEmpty, newName != oldURL.lastPathComponent else { return }

        guard !newName.contains("/"), newName != ".", newName != ".." else {
            showErrorAlert(invalidPathError("Name cannot contain '/' or be '.' or '..'."))
            return
        }

        let newURL = parentDir.appendingPathComponent(newName).standardizedFileURL
        guard isStrictlyContainedInRoot(newURL) else {
            showErrorAlert(invalidPathError("Renamed item must stay inside the workspace root."))
            return
        }
        let fileManager = FileManager.default
        if oldURL.path.lowercased() != newURL.path.lowercased(),
           fileManager.fileExists(atPath: newURL.path) {
            showErrorAlert(CocoaError(.fileWriteFileExists))
            return
        }

        do {
            onWillMutatePaths?([oldURL, newURL])
            try fileManager.moveItem(at: oldURL, to: newURL)
            reloadProjectTree(preserveExpansion: true)
            onDidRenameItem?(oldURL, newURL)
        } catch {
            showErrorAlert(error)
        }
    }

    private func deleteNodes(_ nodes: [ProjectOutlineNode]) {
        guard !nodes.isEmpty else { return }
        let rawURLs = nodes.map { $0.node.url.standardizedFileURL }
        let urls = deduplicatedTopLevelURLs(rawURLs)
        guard !urls.isEmpty else { return }

        let alert = NSAlert()
        alert.alertStyle = .warning
        if urls.count == 1 {
            alert.messageText = "Move \"\(urls[0].lastPathComponent)\" to Trash?"
        } else {
            alert.messageText = "Move \(urls.count) items to Trash?"
        }
        alert.informativeText = "You can restore deleted items from the Trash."
        alert.addButton(withTitle: "Move to Trash")
        alert.addButton(withTitle: "Cancel")
        alert.hideAppIcon()

        guard alert.runModal() == .alertFirstButtonReturn else { return }

        var trashedURLs: [URL] = []
        var firstError: Error?
        for url in urls {
            do {
                onWillMutatePaths?([url])
                try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                trashedURLs.append(url)
            } catch {
                if firstError == nil {
                    firstError = error
                }
            }
        }

        if !trashedURLs.isEmpty {
            refreshTree()
            onDidDeleteItems?(trashedURLs)
        }
        if let firstError {
            showErrorAlert(firstError)
        }
    }

    private func deduplicatedTopLevelURLs(_ urls: [URL]) -> [URL] {
        let sorted = urls.sorted { $0.path.count < $1.path.count }
        var result: [URL] = []
        for url in sorted {
            let resolved = url.resolvingSymlinksInPath().path
            let isCovered = result.contains { parent in
                let parentResolved = parent.resolvingSymlinksInPath().path
                let prefix = parentResolved.hasSuffix("/") ? parentResolved : parentResolved + "/"
                return resolved == parentResolved || resolved.hasPrefix(prefix)
            }
            if !isCovered {
                result.append(url)
            }
        }
        return result
    }

    private func copyPaths(_ urls: [URL], style: FileTreeCopyPathStyle) {
        guard !urls.isEmpty else { return }
        let formatted = urls.map {
            FileTreeOperations.formatCopyPath($0, style: style, rootURL: currentRootURL)
        }
        let text = formatted.joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func openInFinder(nodes: [ProjectOutlineNode]) {
        let urls = nodes.map { $0.node.url.standardizedFileURL }
        if !urls.isEmpty {
            NSWorkspace.shared.activateFileViewerSelecting(urls)
        } else if let root = currentRootURL {
            NSWorkspace.shared.open(root)
        }
    }

    private func openInTerminal(nodes: [ProjectOutlineNode]) {
        guard let dir = targetDirectory(for: nodes) else { return }
        onOpenInTerminal?(dir)
    }

    // MARK: - Context Menu Actions

    @objc private func contextNewFile() {
        guard let dir = targetDirectory(for: activeContextNodes) else { return }
        createNewFile(in: dir)
    }

    @objc private func contextNewDirectory() {
        guard let dir = targetDirectory(for: activeContextNodes) else { return }
        createNewFolder(in: dir)
    }

    @objc private func contextCut() {
        cutItems(activeContextNodes.map { $0.node.url.standardizedFileURL })
    }

    @objc private func contextCopy() {
        copyItems(activeContextNodes.map { $0.node.url.standardizedFileURL })
    }

    @objc private func contextPaste() {
        guard let dir = targetDirectory(for: activeContextNodes) else { return }
        pasteItems(into: dir)
    }

    @objc private func contextDuplicate() {
        duplicateItems(activeContextNodes.map { $0.node.url.standardizedFileURL })
    }

    @objc private func contextRename() {
        guard activeContextNodes.count == 1, let node = activeContextNodes.first else { return }
        renameNode(node)
    }

    @objc private func contextDelete() {
        deleteNodes(activeContextNodes)
    }

    @objc private func contextCopyAbsolutePath() {
        copyPaths(activeContextNodes.map { $0.node.url.standardizedFileURL }, style: .absolutePath)
    }

    @objc private func contextCopyRelativePath() {
        copyPaths(activeContextNodes.map { $0.node.url.standardizedFileURL }, style: .relativePath)
    }

    @objc private func contextCopyFileName() {
        copyPaths(activeContextNodes.map { $0.node.url.standardizedFileURL }, style: .fileName)
    }

    @objc private func contextOpenInFinder() {
        openInFinder(nodes: activeContextNodes)
    }

    @objc private func contextOpenInTerminal() {
        openInTerminal(nodes: activeContextNodes)
    }

    @objc private func contextExpandAll() {
        let dirNodes = activeContextNodes.filter(\.node.isDirectory)
        if !dirNodes.isEmpty {
            expandSubtree(dirNodes)
        } else {
            expandSubtree(rootNodes)
        }
    }

    @objc private func contextCollapseAll() {
        let dirNodes = activeContextNodes.filter(\.node.isDirectory)
        if !dirNodes.isEmpty {
            for node in dirNodes {
                outlineView.collapseItem(node, collapseChildren: true)
            }
        } else {
            outlineView.collapseItem(nil, collapseChildren: true)
        }
    }

    @objc private func contextReloadFromDisk() {
        refreshTree()
    }

    private func reloadProjectTree(preserveExpansion: Bool, additionalExpandedURLs: Set<URL> = []) {
        isReloadingTree = true
        defer { isReloadingTree = false }

        guard let currentRootURL else {
            rootNodes = []
            outlineView.reloadData()
            return
        }

        var expandedURLs = preserveExpansion ? collectExpandedURLs() : []
        expandedURLs.formUnion(additionalExpandedURLs)
        rootNodes = FileTreeScanner.scanDirectory(at: currentRootURL, ignoredNames: ignoredNames)
            .map(ProjectOutlineNode.init)
        outlineView.reloadData()

        if !expandedURLs.isEmpty {
            restoreExpansion(for: rootNodes, expandedURLs: expandedURLs)
        }
    }

    private func collectExpandedURLs() -> Set<URL> {
        var expanded: Set<URL> = []
        for row in 0..<outlineView.numberOfRows {
            if let item = outlineView.item(atRow: row) as? ProjectOutlineNode,
               outlineView.isItemExpanded(item) {
                expanded.insert(item.node.url)
            }
        }
        return expanded
    }

    private func restoreExpansion(for nodes: [ProjectOutlineNode], expandedURLs: Set<URL>) {
        for node in nodes where node.node.isDirectory && expandedURLs.contains(node.node.url) {
            node.loadChildrenIfNeeded(ignoredNames: ignoredNames)
            outlineView.expandItem(node)
            if let children = node.children {
                restoreExpansion(for: children, expandedURLs: expandedURLs)
            }
        }
    }

    private func relativePath(for url: URL) -> String? {
        relativePath(forResolvedPath: url.resolvingSymlinksInPath().path)
    }

    private func relativePath(forResolvedPath itemPath: String) -> String? {
        guard let rootPath = resolvedRootPath() else { return nil }
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        guard itemPath.hasPrefix(prefix) else { return nil }
        return String(itemPath.dropFirst(prefix.count))
    }

    private func computeDirectoryStatuses(from entries: [GitStatusEntry]) -> [String: GitFileChangeKind] {
        var result: [String: GitFileChangeKind] = [:]
        for entry in entries {
            guard let kind = entry.unstagedStatus ?? entry.stagedStatus else { continue }
            let parts = entry.path.split(separator: "/", omittingEmptySubsequences: true)
            guard parts.count > 1 else { continue }
            var current = ""
            for part in parts.dropLast() {
                current = current.isEmpty ? String(part) : "\(current)/\(part)"
                if let existing = result[current] {
                    if statusPriority(kind) > statusPriority(existing) {
                        result[current] = kind
                    }
                } else {
                    result[current] = kind
                }
            }
        }
        return result
    }

    private func statusPriority(_ kind: GitFileChangeKind) -> Int {
        switch kind {
        case .unmerged: return 5
        case .modified, .typeChanged: return 4
        case .deleted: return 3
        case .renamed, .copied: return 2
        case .added, .untracked: return 1
        }
    }

    private func gitStatusColor(for kind: GitFileChangeKind) -> NSColor {
        switch kind {
        case .modified, .typeChanged: return HTColors.gitModified
        case .added, .untracked: return HTColors.gitAdded
        case .deleted, .unmerged: return HTColors.gitDeleted
        case .renamed, .copied: return HTColors.accentBlue
        }
    }

    private func gitBadge(for node: ProjectOutlineNode) -> (text: String, color: NSColor)? {
        guard let relPath = relativePath(forResolvedPath: node.resolvedPath) else {
            return nil
        }

        if node.node.isDirectory {
            guard let kind = directoryStatusByRelativePath[relPath] else {
                return nil
            }
            return ("•", gitStatusColor(for: kind))
        }

        guard let entry = statusByRelativePath[relPath],
              let kind = entry.unstagedStatus ?? entry.stagedStatus
        else {
            return nil
        }

        let letter: String
        switch kind {
        case .modified: letter = "M"
        case .added: letter = "A"
        case .deleted: letter = "D"
        case .renamed: letter = "R"
        case .copied: letter = "C"
        case .typeChanged: letter = "T"
        case .unmerged: letter = "U"
        case .untracked: letter = "?"
        }
        return (letter, gitStatusColor(for: kind))
    }
}

extension ProjectTreeViewController: NSOutlineViewDataSource, NSOutlineViewDelegate {
    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        if let node = item as? ProjectOutlineNode {
            node.loadChildrenIfNeeded(ignoredNames: ignoredNames)
            return node.children?.count ?? 0
        }
        return rootNodes.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        if let node = item as? ProjectOutlineNode {
            node.loadChildrenIfNeeded(ignoredNames: ignoredNames)
            return node.children![index]
        }
        return rootNodes[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? ProjectOutlineNode)?.node.isDirectory ?? false
    }

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> (any NSPasteboardWriting)? {
        guard let node = item as? ProjectOutlineNode else { return nil }
        return node.node.url.standardizedFileURL as NSURL
    }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        HTRoundedSelectionRowView()
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? ProjectOutlineNode else { return nil }
        let identifier = NSUserInterfaceItemIdentifier("ProjectTreeCell")
        let cell = (outlineView.makeView(withIdentifier: identifier, owner: self) as? ProjectTreeCellView)
            ?? ProjectTreeCellView(identifier: identifier)

        let isAgentTouched = !node.node.isDirectory && agentTouchedPaths.contains(node.resolvedPath)
        let badge = gitBadge(for: node)
        cell.configure(
            url: node.node.url,
            name: node.node.name,
            isDirectory: node.node.isDirectory,
            isExpanded: outlineView.isItemExpanded(node),
            isAgentTouched: isAgentTouched,
            gitBadge: badge
        )
        return cell
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        updateFolderIcon(from: notification)
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        updateFolderIcon(from: notification)
    }

    private func updateFolderIcon(from notification: Notification) {
        guard let node = notification.userInfo?["NSObject"] as? ProjectOutlineNode else { return }
        let row = outlineView.row(forItem: node)
        guard row >= 0,
              let cell = outlineView.view(atColumn: 0, row: row, makeIfNecessary: false) as? ProjectTreeCellView
        else {
            return
        }
        cell.updateExpanded(outlineView.isItemExpanded(node))
    }
}

extension ProjectTreeViewController: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.autoenablesItems = false

        guard currentRootURL != nil else { return }

        let targets = contextTargetNodes()
        activeContextNodes = targets
        let hasTargets = !targets.isEmpty
        let isSingleTarget = targets.count == 1
        let hasDirectoryTarget = targets.contains(where: \.node.isDirectory)

        // New ▸
        let newMenuItem = NSMenuItem(title: "New", action: nil, keyEquivalent: "")
        let newSubmenu = NSMenu(title: "New")
        newSubmenu.autoenablesItems = false
        let newFileItem = NSMenuItem(title: "File", action: #selector(contextNewFile), keyEquivalent: "")
        newFileItem.target = self
        let newDirItem = NSMenuItem(title: "Directory", action: #selector(contextNewDirectory), keyEquivalent: "")
        newDirItem.target = self
        newSubmenu.addItem(newFileItem)
        newSubmenu.addItem(newDirItem)
        newMenuItem.submenu = newSubmenu
        menu.addItem(newMenuItem)

        menu.addItem(.separator())

        // Cut / Copy / Paste / Duplicate
        let cutItem = NSMenuItem(title: "Cut", action: #selector(contextCut), keyEquivalent: "x")
        cutItem.keyEquivalentModifierMask = [.command]
        cutItem.target = self
        cutItem.isEnabled = hasTargets
        menu.addItem(cutItem)

        let copyItem = NSMenuItem(title: "Copy", action: #selector(contextCopy), keyEquivalent: "c")
        copyItem.keyEquivalentModifierMask = [.command]
        copyItem.target = self
        copyItem.isEnabled = hasTargets
        menu.addItem(copyItem)

        let pasteItem = NSMenuItem(title: "Paste", action: #selector(contextPaste), keyEquivalent: "v")
        pasteItem.keyEquivalentModifierMask = [.command]
        pasteItem.target = self
        pasteItem.isEnabled = canPasteFileURLs()
        menu.addItem(pasteItem)

        let duplicateItem = NSMenuItem(title: "Duplicate", action: #selector(contextDuplicate), keyEquivalent: "d")
        duplicateItem.keyEquivalentModifierMask = [.command]
        duplicateItem.target = self
        duplicateItem.isEnabled = hasTargets
        menu.addItem(duplicateItem)

        if hasTargets {
            menu.addItem(.separator())

            if isSingleTarget {
                let f6Key = String(UnicodeScalar(NSF6FunctionKey)!)
                let renameItem = NSMenuItem(title: "Rename...", action: #selector(contextRename), keyEquivalent: f6Key)
                renameItem.keyEquivalentModifierMask = [.shift]
                renameItem.target = self
                menu.addItem(renameItem)
            }

            let deleteItem = NSMenuItem(title: "Delete...", action: #selector(contextDelete), keyEquivalent: "\u{08}")
            deleteItem.keyEquivalentModifierMask = [.command]
            deleteItem.target = self
            menu.addItem(deleteItem)

            menu.addItem(.separator())

            // Copy Path/Reference ▸
            let copyPathItem = NSMenuItem(title: "Copy Path/Reference", action: nil, keyEquivalent: "")
            let copyPathSubmenu = NSMenu(title: "Copy Path/Reference")
            copyPathSubmenu.autoenablesItems = false

            let absPathItem = NSMenuItem(title: "Absolute Path", action: #selector(contextCopyAbsolutePath), keyEquivalent: "c")
            absPathItem.keyEquivalentModifierMask = [.command, .shift]
            absPathItem.target = self
            copyPathSubmenu.addItem(absPathItem)

            let relPathItem = NSMenuItem(title: "Path From Content Root", action: #selector(contextCopyRelativePath), keyEquivalent: "c")
            relPathItem.keyEquivalentModifierMask = [.command, .option, .shift]
            relPathItem.target = self
            copyPathSubmenu.addItem(relPathItem)

            let fileNameItem = NSMenuItem(title: "File Name", action: #selector(contextCopyFileName), keyEquivalent: "")
            fileNameItem.target = self
            copyPathSubmenu.addItem(fileNameItem)

            copyPathItem.submenu = copyPathSubmenu
            menu.addItem(copyPathItem)

            menu.addItem(makeSendToTerminalMenuItem())
        }

        menu.addItem(.separator())

        // Open In ▸
        let openInItem = NSMenuItem(title: "Open In", action: nil, keyEquivalent: "")
        let openInSubmenu = NSMenu(title: "Open In")
        openInSubmenu.autoenablesItems = false

        let finderItem = NSMenuItem(title: "Finder", action: #selector(contextOpenInFinder), keyEquivalent: "")
        finderItem.target = self
        openInSubmenu.addItem(finderItem)

        let terminalItem = NSMenuItem(title: "Terminal", action: #selector(contextOpenInTerminal), keyEquivalent: "")
        terminalItem.target = self
        openInSubmenu.addItem(terminalItem)

        if isSingleTarget, let single = targets.first, !single.node.isDirectory {
            let stageItem = NSMenuItem(title: "Right Stage", action: #selector(contextOpenInStage), keyEquivalent: "")
            stageItem.target = self
            openInSubmenu.addItem(stageItem)
        }

        openInItem.submenu = openInSubmenu
        menu.addItem(openInItem)

        let primaryTargetURL = targets.first?.node.url ?? currentRootURL
        let pluginActions = pluginActionsProvider?(primaryTargetURL) ?? []
        if !pluginActions.isEmpty {
            let pluginItem = NSMenuItem(title: "Plugin Actions", action: nil, keyEquivalent: "")
            let pluginSubmenu = NSMenu(title: "Plugin Actions")
            pluginSubmenu.autoenablesItems = false
            for action in pluginActions {
                let item = NSMenuItem(
                    title: action.name,
                    action: #selector(contextRunPluginAction(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.representedObject = action
                pluginSubmenu.addItem(item)
            }
            pluginItem.submenu = pluginSubmenu
            menu.addItem(pluginItem)
        }

        menu.addItem(.separator())

        if hasDirectoryTarget || !hasTargets {
            let expandAllItem = NSMenuItem(title: "Expand All", action: #selector(contextExpandAll), keyEquivalent: "")
            expandAllItem.target = self
            menu.addItem(expandAllItem)

            let collapseAllItem = NSMenuItem(title: "Collapse All", action: #selector(contextCollapseAll), keyEquivalent: "")
            collapseAllItem.target = self
            menu.addItem(collapseAllItem)

            menu.addItem(.separator())
        }

        let reloadItem = NSMenuItem(title: "Reload from Disk", action: #selector(contextReloadFromDisk), keyEquivalent: "")
        reloadItem.target = self
        menu.addItem(reloadItem)
    }

    private func makeSendToTerminalMenuItem() -> NSMenuItem {
        let sendItem = NSMenuItem(title: "Send to Terminal", action: nil, keyEquivalent: "")
        let submenu = NSMenu(title: "Send to Terminal")
        submenu.autoenablesItems = false

        let targets = openTerminalTargetsProvider?() ?? []
        if targets.isEmpty {
            let emptyItem = NSMenuItem(title: "No Open Terminals", action: nil, keyEquivalent: "")
            emptyItem.isEnabled = false
            submenu.addItem(emptyItem)
        } else {
            for target in targets {
                let item = NSMenuItem(
                    title: target.title,
                    action: #selector(contextSendToTerminal(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.representedObject = target.tabID
                submenu.addItem(item)
            }
        }

        sendItem.submenu = submenu
        return sendItem
    }

    @objc private func contextSendToTerminal(_ sender: NSMenuItem) {
        guard let targetTerminalTabID = sender.representedObject as? UUID else { return }
        let urls = activeContextNodes.map(\.node.url)
        guard !urls.isEmpty else { return }
        onSendURLsToTerminal?(urls, targetTerminalTabID)
    }

    @objc private func contextOpenInStage() {
        guard let target = activeContextNodes.first, !target.node.isDirectory else { return }
        onOpenInStage?(target.node.url)
    }

    @objc private func contextRunPluginAction(_ sender: NSMenuItem) {
        guard let action = sender.representedObject as? PluginAction else { return }
        let targetURL = activeContextNodes.first?.node.url ?? currentRootURL
        onRunPluginAction?(action, targetURL)
    }
}

@MainActor
private final class ProjectOutlineView: NSOutlineView, NSMenuItemValidation {
    var onCopySelection: (() -> Void)?
    var onCutSelection: (() -> Void)?
    var onPasteItems: (() -> Void)?
    var onDuplicateSelection: (() -> Void)?
    var onRenameSelection: (() -> Void)?
    var onDeleteSelection: (() -> Void)?
    var onOpenOrToggleSelection: (() -> Void)?
    var onCopyPath: ((FileTreeCopyPathStyle) -> Void)?
    var canCopyOrCut: (() -> Bool)?
    var canPaste: (() -> Bool)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self else {
            return super.performKeyEquivalent(with: event)
        }

        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""

        if modifiers == .command && chars == "d" {
            onDuplicateSelection?()
            return true
        }
        if modifiers == [.command, .shift] && chars == "c" {
            onCopyPath?(.absolutePath)
            return true
        }
        if modifiers == [.command, .option, .shift] && chars == "c" {
            onCopyPath?(.relativePath)
            return true
        }
        if modifiers == .command && event.keyCode == 51 {
            onDeleteSelection?()
            return true
        }

        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let cleanModifiers = modifiers.subtracting([.function, .numericPad])

        if (event.keyCode == 36 || event.keyCode == 76) && cleanModifiers.isEmpty {
            onOpenOrToggleSelection?()
            return
        }

        if let f6Scalar = UnicodeScalar(NSF6FunctionKey),
           event.charactersIgnoringModifiers == String(f6Scalar),
           cleanModifiers == .shift {
            onRenameSelection?()
            return
        }

        if (event.keyCode == 117
            || event.charactersIgnoringModifiers == String(UnicodeScalar(NSDeleteFunctionKey)!))
            && cleanModifiers.isEmpty {
            onDeleteSelection?()
            return
        }

        if modifiers == .command && event.keyCode == 51 {
            onDeleteSelection?()
            return
        }

        super.keyDown(with: event)
    }

    @objc func copy(_ sender: Any?) {
        onCopySelection?()
    }

    @objc func cut(_ sender: Any?) {
        onCutSelection?()
    }

    @objc func paste(_ sender: Any?) {
        onPasteItems?()
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(copy(_:)), #selector(cut(_:)):
            return canCopyOrCut?() ?? false
        case #selector(paste(_:)):
            return canPaste?() ?? false
        default:
            return true
        }
    }
}

@MainActor
private final class ProjectTreeBackgroundView: NSView, HTThemeRefreshable {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        applyAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    func refreshTheme() {
        applyAppearance()
    }

    private func applyAppearance() {
        layer?.backgroundColor = HTColors.mainBackground.resolvedCGColor(in: self)
    }
}

@MainActor
private final class ProjectOutlineNode {
    var node: FileTreeNode
    var children: [ProjectOutlineNode]?
    private var cachedResolvedPath: String?

    var resolvedPath: String {
        if let cachedResolvedPath {
            return cachedResolvedPath
        }
        let path = node.url.standardizedFileURL.resolvingSymlinksInPath().path
        cachedResolvedPath = path
        return path
    }

    init(node: FileTreeNode) {
        self.node = node
        self.children = node.children?.map(ProjectOutlineNode.init)
    }

    func loadChildrenIfNeeded(ignoredNames: Set<String>) {
        guard node.isDirectory, children == nil else { return }
        FileTreeScanner.loadChildren(for: &node, ignoredNames: ignoredNames)
        children = (node.children ?? []).map(ProjectOutlineNode.init)
    }
}

@MainActor
private final class ProjectTreeCellView: NSView {
    private let iconView = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let agentDot = NSView()
    private let statusLabel = NSTextField(labelWithString: "")
    private var currentURL: URL?
    private var currentIsDirectory = false
    private var currentIsExpanded = false

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyDown

        nameLabel.font = .systemFont(ofSize: 13, weight: .regular)
        nameLabel.textColor = HTColors.textPrimary
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        agentDot.wantsLayer = true
        agentDot.layer?.cornerRadius = 3
        agentDot.translatesAutoresizingMaskIntoConstraints = false
        agentDot.toolTip = "Edited by Agent"

        statusLabel.font = .monospacedSystemFont(ofSize: 11, weight: .semibold)
        statusLabel.alignment = .right
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.setContentHuggingPriority(.required, for: .horizontal)
        statusLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        addSubview(iconView)
        addSubview(nameLabel)
        addSubview(agentDot)
        addSubview(statusLabel)

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 16),
            iconView.heightAnchor.constraint(equalToConstant: 16),

            nameLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 6),
            nameLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            agentDot.leadingAnchor.constraint(greaterThanOrEqualTo: nameLabel.trailingAnchor, constant: 6),
            agentDot.centerYAnchor.constraint(equalTo: centerYAnchor),
            agentDot.widthAnchor.constraint(equalToConstant: 6),
            agentDot.heightAnchor.constraint(equalToConstant: 6),

            statusLabel.leadingAnchor.constraint(equalTo: agentDot.trailingAnchor, constant: 6),
            statusLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            statusLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshIcon()
    }

    func configure(
        url: URL,
        name: String,
        isDirectory: Bool,
        isExpanded: Bool,
        isAgentTouched: Bool,
        gitBadge: (text: String, color: NSColor)?
    ) {
        currentURL = url
        currentIsDirectory = isDirectory
        currentIsExpanded = isExpanded
        refreshIcon()

        nameLabel.stringValue = name
        nameLabel.textColor = isDirectory ? HTColors.textPrimary : (gitBadge?.color ?? HTColors.textPrimary)
        agentDot.isHidden = !isAgentTouched
        agentDot.layer?.backgroundColor = HTColors.accentBlue.resolvedCGColor(in: self)

        if let gitBadge {
            statusLabel.stringValue = gitBadge.text
            statusLabel.textColor = gitBadge.color
            statusLabel.isHidden = false
        } else {
            statusLabel.stringValue = ""
            statusLabel.isHidden = true
        }
    }

    func updateExpanded(_ isExpanded: Bool) {
        guard currentIsDirectory, currentIsExpanded != isExpanded else { return }
        currentIsExpanded = isExpanded
        refreshIcon()
    }

    private func refreshIcon() {
        guard let currentURL else { return }
        iconView.image = HammertimeIcons.fileIcon(
            for: currentURL,
            isDirectory: currentIsDirectory,
            isExpanded: currentIsExpanded,
            isDark: HammertimeIcons.isDark(for: self),
            size: 16
        )
        iconView.contentTintColor = nil
    }
}
