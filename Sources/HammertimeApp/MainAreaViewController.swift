import AppKit
import GhosttyTerminal
import HammertimeCore

@MainActor
final class MainAreaViewController: NSViewController {
    private let persistentTerminals: PersistentTerminalController

    init(persistentTerminals: PersistentTerminalController = .shared) {
        self.persistentTerminals = persistentTerminals
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    var onActivateGroup: ((UUID) -> Void)?
    var onSelectTab: ((UUID, UUID) -> Void)?
    var onCloseTab: ((UUID, UUID) -> Void)?
    var onCloseOtherTabs: ((UUID, UUID) -> Void)?
    var onMoveTab: ((UUID, UUID, UUID, Int?) -> Void)?
    var onSplitGroup: ((UUID, TerminalSplitAxis) -> Void)?
    var onSplitTab: ((UUID, UUID, TerminalSplitAxis) -> Void)?
    var onCloseGroup: ((UUID) -> Void)?
    var onOpenTabInStage: ((UUID, UUID) -> Void)?
    var onNewFile: (() -> Void)?
    var onNewTerminal: (() -> Void)?
    var onOpenProjectTree: ((UUID) -> Void)?
    var onOpenDiff: ((UUID, URL, Bool) -> Void)?
    var onLaunchAgent: ((AgentPreset) -> Void)?
    var onOpenWorkspaceFolder: (() -> Void)?
    var onQuickOpen: (() -> Void)?
    var onBifrostTapped: (() -> Void)?

    var onOpenFile: ((URL) -> Void)?
    var onOpenFileInStage: ((URL) -> Void)?
    var onOpenInTerminal: ((URL) -> Void)?
    var onWillMutateFileTreePaths: (([URL]) -> Void)?
    var onDidRenameFileTreeItem: ((URL, URL) -> Void)?
    var onDidDeleteFileTreeItems: (([URL]) -> Void)?
    var onMarkDirty: ((UUID, Bool) -> Void)?
    var onSaveTab: ((UUID, String) -> Void)?
    var onReloadExternalChange: ((UUID) -> Void)?
    var onKeepLocalChanges: ((UUID) -> Void)?
    var onEditorTabCreated: ((UUID) -> Void)?
    var terminalTargetsProvider: ((UUID) -> [(tabID: UUID, title: String)])?
    var onSendEditorSelectionToTerminal: ((UUID, UUID) -> Void)?
    var onSendFileTreeURLsToTerminal: ((UUID, [URL], UUID) -> Void)?
    var onRevealFileInProjectTree: ((UUID, URL) -> Void)?
    var editorPluginActionsProvider: ((UUID, URL?) -> [PluginAction])?
    var onRunEditorPluginAction: ((UUID, PluginAction) -> Void)?
    var fileTreePluginActionsProvider: ((URL?) -> [PluginAction])?
    var onRunFileTreePluginAction: ((PluginAction, URL?) -> Void)?

    var onStageHunk: ((GitFileDiff, Int) -> Void)?
    var onUnstageHunk: ((GitFileDiff, Int) -> Void)?
    var onRevertHunk: ((GitFileDiff, Int) -> Void)?
    var onOpenFileAtLine: ((URL, Int) -> Void)?
    var onAddReviewComment: ((InlineReviewComment) -> Void)?
    var onUpdateReviewComment: ((UUID, String) -> Void)?
    var onDeleteReviewComment: ((UUID) -> Void)?
    var onClearReviewComments: (() -> Void)?
    var onSendReviewToTerminal: ((UUID?) -> Void)?
    var onSendReferenceToTerminal: ((String, UUID) -> Void)?

    var onTerminalTitleChanged: ((UUID, String) -> Void)?
    var onTerminalDirectoryChanged: ((UUID, URL) -> Void)?
    var onTerminalBell: ((UUID) -> Void)?
    var onTerminalCommandFinished: ((UUID, Int?, UInt64) -> Void)?
    var onTerminalProgressChanged: ((UUID, TerminalActivityState) -> Void)?
    var onTerminalLeafFocused: ((UUID, UUID) -> Void)?
    var onTerminalLeafSnapshotChanged: ((UUID, UUID, TerminalLeafSnapshot) -> Void)?
    var onTerminalLeafConnected: ((UUID, UUID) -> Void)?
    var onTerminalSplitRootChanged: ((UUID, TerminalSplitNode) -> Void)?
    var onTerminalCloseLeaf: ((UUID, UUID, Bool) -> Void)?
    var onTerminalOpenFileLink: ((URL, Int?, Int?) -> Void)?
    var onPromoteTerminalToWorktree: ((UUID) -> Void)?
    var onMergeTerminalWorktree: ((UUID) -> Void)?
    var onResumePendingTerminal: ((UUID) -> Void)?
    var onOpenPendingShellOnly: ((UUID) -> Void)?

    private let emptyStateContainer = NSView()
    private let emptyHeaderBar = HTTitlebarDragView()
    private let emptyHeaderSeparator = HTHairlineView(orientation: .horizontal)
    private let emptyStateView = MainEmptyStateView()

    private var groupControllers: [UUID: MainTabGroupViewController] = [:]
    private var editorControllers: [UUID: EditorDocumentViewController] = [:]
    private var pendingEditorBuffers: [UUID: EditorBufferCheckpoint] = [:]
    private var updatePlaceholderLeafIDs: Set<UUID> = []
    var onRestoredEditorConflict: ((UUID, Bool) -> Void)?

    func prepareRestoredEditors(_ buffers: [EditorBufferCheckpoint], placeholderLeafIDs: Set<UUID>) {
        pendingEditorBuffers = Dictionary(uniqueKeysWithValues: buffers.map { ($0.tabID, $0) })
        updatePlaceholderLeafIDs = placeholderLeafIDs
    }

    func captureUpdateEditors(dirtyTabIDs: Set<UUID>) throws -> [EditorBufferCheckpoint] {
        var result = pendingEditorBuffers
        for (id, editor) in editorControllers {
            if let snapshot = editor.captureUpdateBuffer(isDirty: dirtyTabIDs.contains(id)) { result[id] = snapshot }
        }
        guard dirtyTabIDs.allSatisfy({ result[$0]?.dirtyText != nil }) else {
            throw PersistentTerminalError.unavailable("Не удалось прочитать все несохранённые документы.")
        }
        return result.values.sorted { $0.tabID.uuidString < $1.tabID.uuidString }
    }
    private var diffViews: [UUID: DiffContentView] = [:]
    private var projectTreeControllers: [UUID: ProjectTreeViewController] = [:]
    private var terminalViews: [UUID: TerminalTabContentView] = [:]
    private var borrowedTerminalIDs: Set<UUID> = []

    var mountedTerminalReferences: [PersistentTerminalReference] { terminalViews.values.flatMap(\.requestedPersistentReferences) }
    #if DEBUG
    var attachmentDiagnostics: String { terminalViews.values.map(\.attachmentDiagnostics).joined(separator: "\n") }
    #endif
    var hasUnprotectedTerminal: Bool { terminalViews.values.contains(where: \.hasUnprotectedTerminal) }

    private var renderedWorkspaceID: UUID?
    private var renderedPaneStructure: PaneStructure?
    private var currentRootView: NSView?

    private indirect enum PaneStructure: Equatable {
        case tabs(UUID)
        case split(axis: TerminalSplitAxis, first: PaneStructure, second: PaneStructure)

        init(_ node: MainPaneNode) {
            switch node {
            case .tabs(let group):
                self = .tabs(group.id)
            case .split(let axis, _, let first, let second):
                self = .split(axis: axis, first: PaneStructure(first), second: PaneStructure(second))
            }
        }
    }

    override func loadView() {
        let root = MainBackgroundView()
        view = root

        emptyStateContainer.translatesAutoresizingMaskIntoConstraints = false
        emptyHeaderBar.translatesAutoresizingMaskIntoConstraints = false

        emptyStateView.onOpenFolder = { [weak self] in self?.onOpenWorkspaceFolder?() }
        emptyStateView.onNewTerminal = { [weak self] in self?.onNewTerminal?() }
        emptyStateView.onQuickOpen = { [weak self] in self?.onQuickOpen?() }
        emptyStateView.onBifrostTapped = { [weak self] in self?.onBifrostTapped?() }

        emptyStateContainer.addSubview(emptyHeaderBar)
        emptyStateContainer.addSubview(emptyHeaderSeparator)
        emptyStateContainer.addSubview(emptyStateView)

        view.addSubview(emptyStateContainer)
        NSLayoutConstraint.activate([
            emptyStateContainer.topAnchor.constraint(equalTo: view.topAnchor),
            emptyStateContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            emptyStateContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            emptyStateContainer.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            emptyHeaderBar.topAnchor.constraint(equalTo: emptyStateContainer.topAnchor),
            emptyHeaderBar.leadingAnchor.constraint(equalTo: emptyStateContainer.leadingAnchor),
            emptyHeaderBar.trailingAnchor.constraint(equalTo: emptyStateContainer.trailingAnchor),
            emptyHeaderBar.heightAnchor.constraint(equalToConstant: HTDesignTokens.Metrics.titlebarHeight),

            emptyHeaderSeparator.topAnchor.constraint(equalTo: emptyHeaderBar.bottomAnchor),
            emptyHeaderSeparator.leadingAnchor.constraint(equalTo: emptyStateContainer.leadingAnchor),
            emptyHeaderSeparator.trailingAnchor.constraint(equalTo: emptyStateContainer.trailingAnchor),

            emptyStateView.centerXAnchor.constraint(equalTo: emptyStateContainer.centerXAnchor),
            emptyStateView.centerYAnchor.constraint(equalTo: emptyStateContainer.centerYAnchor),
        ])
    }

    var isTerminalFirstResponder: Bool {
        guard isViewLoaded, let responder = view.window?.firstResponder as? NSView else {
            return false
        }
        return terminalViews.values.contains { responder.isDescendant(of: $0) }
    }

    func playMolotilkaEmptyState() {
        if !emptyStateContainer.isHidden {
            emptyStateView.playMolotilkaSplitFlap()
        }
        for group in groupControllers.values {
            group.playMolotilkaEmptyStateIfVisible()
        }
    }

    func refreshTheme(theme: HammertimeTheme, palette: HammertimeColorPalette?) {
        for editor in editorControllers.values {
            editor.refreshTheme(theme: theme, palette: palette)
        }
        if isViewLoaded {
            refreshHTThemeHierarchy(in: view)
        }
    }

    func tearDownAll() {
        for (_, terminalView) in terminalViews {
            terminalView.tearDown()
            terminalView.removeFromSuperview()
        }
        terminalViews.removeAll()

        for (_, controller) in groupControllers {
            controller.view.removeFromSuperview()
            controller.removeFromParent()
        }
        groupControllers.removeAll()

        for (_, editor) in editorControllers {
            editor.view.removeFromSuperview()
            editor.removeFromParent()
        }
        editorControllers.removeAll()
        pendingEditorBuffers.removeAll()
        updatePlaceholderLeafIDs.removeAll()

        for (_, diffView) in diffViews {
            diffView.removeFromSuperview()
        }
        diffViews.removeAll()

        for (_, tree) in projectTreeControllers {
            tree.view.removeFromSuperview()
            tree.removeFromParent()
        }
        projectTreeControllers.removeAll()

        currentRootView?.removeFromSuperview()
        currentRootView = nil
        renderedWorkspaceID = nil
        renderedPaneStructure = nil
    }

    func update(
        appState: AppWorkspaceState,
        configs: [UUID: HammertimeConfig],
        agents: [AgentPreset],
        gitStatuses: [UUID: GitRepositoryStatus],
        diffCache: [UUID: (diff: GitFileDiff?, isUntracked: Bool)],
        terminalEnvProvider: ((WorkspaceContext, TerminalSession) -> [String: String])? = nil,
        fileContentProvider: (WorkspaceContext, MainTabItem) -> String?
    ) {
        loadViewIfNeeded()

        let validGroupIDs = Set(appState.workspaces.flatMap { $0.mainPaneRoot.allTabGroups.map(\.id) })
        let validTabIDs = Set(appState.workspaces.flatMap { $0.mainPaneRoot.allTabGroups.flatMap { $0.tabs.map(\.id) } })
        pendingEditorBuffers = pendingEditorBuffers.filter { validTabIDs.contains($0.key) }

        for (groupID, controller) in groupControllers where !validGroupIDs.contains(groupID) {
            controller.view.removeFromSuperview()
            controller.removeFromParent()
            groupControllers.removeValue(forKey: groupID)
        }
        for (tabID, editor) in editorControllers where !validTabIDs.contains(tabID) {
            editor.view.removeFromSuperview()
            editor.removeFromParent()
            editorControllers.removeValue(forKey: tabID)
        }
        for (tabID, diffView) in diffViews where !validTabIDs.contains(tabID) {
            diffView.removeFromSuperview()
            diffViews.removeValue(forKey: tabID)
        }
        for (tabID, tree) in projectTreeControllers where !validTabIDs.contains(tabID) {
            tree.view.removeFromSuperview()
            tree.removeFromParent()
            projectTreeControllers.removeValue(forKey: tabID)
        }
        for (tabID, terminalView) in terminalViews where !validTabIDs.contains(tabID) {
            terminalView.tearDown()
            terminalView.removeFromSuperview()
            terminalViews.removeValue(forKey: tabID)
        }

        guard let workspace = appState.activeWorkspace else {
            currentRootView?.removeFromSuperview()
            currentRootView = nil
            renderedWorkspaceID = nil
            renderedPaneStructure = nil
            for terminalView in terminalViews.values {
                terminalView.setSurfaceActive(false)
            }
            emptyStateContainer.isHidden = false
            return
        }

        emptyStateContainer.isHidden = true

        let visibleActiveTerminalIDs: Set<UUID> = Set(
            workspace.mainPaneRoot.allTabGroups.compactMap { group in
                guard let tab = group.activeTab, case .terminal = tab.kind else { return nil }
                return tab.id
            }
        ).union(borrowedTerminalIDs)
        for (tabID, terminalView) in terminalViews where !visibleActiveTerminalIDs.contains(tabID) {
            terminalView.setSurfaceActive(false)
        }

        let config = configs[workspace.id] ?? HammertimeConfig()
        let gitStatus = gitStatuses[workspace.id]
        let groups = workspace.mainPaneRoot.allTabGroups
        let totalGroups = groups.count
        let topLeftGroupID = groups.first?.id
        let touchedSet: Set<String> = workspace.agentTracker.agentTouchedURLs.isEmpty
            ? []
            : Set(workspace.agentTracker.agentTouchedURLs.map { $0.standardizedFileURL.resolvingSymlinksInPath().path })

        for group in groups {
            let groupController = ensureGroupController(for: group.id)
            var contentViewsByTabID: [UUID: NSView] = [:]

            for tab in group.tabs {
                let isTabActiveInGroup = (tab.id == group.activeTabID)
                switch tab.kind {
                case .projectTree:
                    if isTabActiveInGroup {
                        let treeController = ensureProjectTreeController(for: tab.id)
                        treeController.update(
                            rootURL: workspace.rootURL,
                            gitStatus: gitStatus,
                            agentTouchedURLs: workspace.agentTracker.agentTouchedURLs,
                            ignoredNames: Set(config.ignoredDirectories),
                            workspaceName: workspace.name,
                            branchName: gitStatus?.branch.head,
                            showWorkspacePill: !appState.isSidebarVisible
                        )
                        contentViewsByTabID[tab.id] = treeController.view
                    } else if let existing = projectTreeControllers[tab.id] {
                        contentViewsByTabID[tab.id] = existing.view
                    }

                case .file:
                    if isTabActiveInGroup {
                        let editorController = ensureEditorController(for: tab, config: config)
                        editorController.applyConfig(config)
                        editorController.configure(
                            tab: tab,
                            workspaceName: workspace.name,
                            branchName: gitStatus?.branch.head,
                            showWorkspacePill: !appState.isSidebarVisible
                        ) {
                            fileContentProvider(workspace, tab)
                        }
                        if let buffer = pendingEditorBuffers.removeValue(forKey: tab.id) {
                            let conflict = editorController.restoreUpdateBuffer(buffer, diskText: fileContentProvider(workspace, tab))
                            onRestoredEditorConflict?(tab.id, conflict)
                        }
                        contentViewsByTabID[tab.id] = editorController.view
                    } else if let existing = editorControllers[tab.id] {
                        contentViewsByTabID[tab.id] = existing.view
                    }

                case .diff(let staged):
                    if isTabActiveInGroup {
                        let diffView = ensureDiffView(for: tab.id)
                        let cached = diffCache[tab.id]
                        let fileURL = tab.fileURL ?? workspace.rootURL
                        let terminalTargets = workspace.terminalTabs().map {
                            DiffTerminalTarget(tabID: $0.id, title: $0.title)
                        }
                        diffView.update(
                            tabID: tab.id,
                            workspaceRootURL: workspace.rootURL,
                            fileURL: fileURL,
                            fileName: fileURL.lastPathComponent,
                            diff: cached?.diff,
                            staged: staged,
                            isUntracked: cached?.isUntracked ?? false,
                            fileReviewComments: workspace.reviewComments(for: fileURL),
                            totalWorkspaceReviewCommentCount: workspace.reviewComments.count,
                            availableTerminals: terminalTargets,
                            preferredTerminalTabID: workspace.preferredTerminalTabID()
                        )
                        contentViewsByTabID[tab.id] = diffView
                    } else if let existing = diffViews[tab.id] {
                        contentViewsByTabID[tab.id] = existing
                    }

                case .terminal(let session):
                    let isBorrowed = borrowedTerminalIDs.contains(tab.id)
                    let isVisibleTerminal = isBorrowed || isTabActiveInGroup
                    let needsBackgroundSpawn = session.pendingRestore == nil && session.initialCommand != nil
                    if isVisibleTerminal || terminalViews[tab.id] != nil || needsBackgroundSpawn {
                        let terminalView = ensureTerminalView(for: tab.id)
                        terminalView.setIsolationHeaderVisible(!isBorrowed)
                        let shouldMountForInitialSpawn = !isBorrowed && needsBackgroundSpawn && !terminalView.hasSurfacesForAllLeaves
                        if isVisibleTerminal || shouldMountForInitialSpawn {
                            let envVars = terminalEnvProvider?(workspace, session) ?? [:]
                            terminalView.update(
                                session: session,
                                workspaceID: workspace.id,
                                repositoryRoot: workspace.rootURL,
                                isActive: isVisibleTerminal,
                                envVars: envVars,
                                restoreMode: config.sessionRestoreMode,
                                preservePlaceholders: updatePlaceholderLeafIDs,
                                isGitRepository: gitStatus != nil
                            )
                        } else {
                            terminalView.setSurfaceActive(false)
                        }
                        if !isBorrowed && (isTabActiveInGroup || shouldMountForInitialSpawn) {
                            contentViewsByTabID[tab.id] = terminalView
                        }
                    }
                }
            }

            groupController.update(
                group: group,
                isActiveGroup: group.id == workspace.activeGroupID,
                showActiveGroupBorder: totalGroups > 1,
                needsTrafficLightsClearance: !appState.isSidebarVisible && group.id == topLeftGroupID,
                agentTouchedPaths: touchedSet,
                agents: agents,
                workspaceRootURL: workspace.rootURL,
                workspaceName: workspace.name,
                gitStatus: gitStatus,
                contentViewsByTabID: contentViewsByTabID
            )
        }

        let targetStructure = PaneStructure(workspace.mainPaneRoot)
        if renderedWorkspaceID != workspace.id || renderedPaneStructure != targetStructure {
            rebuildPaneHierarchy(for: workspace.mainPaneRoot)
            renderedWorkspaceID = workspace.id
            renderedPaneStructure = targetStructure
        }
    }

    func refreshProjectTrees(in workspace: WorkspaceContext) {
        for group in workspace.mainPaneRoot.allTabGroups {
            for tab in group.tabs {
                if case .projectTree = tab.kind {
                    projectTreeControllers[tab.id]?.refreshTree()
                }
            }
        }
    }

    func revealFile(at url: URL, inProjectTreeTab tabID: UUID) {
        projectTreeControllers[tabID]?.revealFile(at: url)
    }

    func applyConfig(_ config: HammertimeConfig, to workspace: WorkspaceContext) {
        for group in workspace.mainPaneRoot.allTabGroups {
            for tab in group.tabs {
                if case .file = tab.kind {
                    editorControllers[tab.id]?.applyConfig(config)
                }
            }
        }
    }

    func reloadBuffer(for tabID: UUID, content: String?) {
        pendingEditorBuffers.removeValue(forKey: tabID)
        editorControllers[tabID]?.reloadContent(content)
    }

    func replaceBufferTextPreservingCursor(for tabID: UUID, text: String, markDirty: Bool) {
        if pendingEditorBuffers[tabID] != nil {
            pendingEditorBuffers[tabID]?.dirtyText = markDirty ? text : nil
            if !markDirty { pendingEditorBuffers[tabID]?.baseFingerprint = EditorContentFingerprint(text: text) }
        }
        editorControllers[tabID]?.replaceTextPreservingCursor(text, markDirty: markDirty)
    }

    func didSaveBuffer(for tabID: UUID, text: String) {
        pendingEditorBuffers[tabID]?.dirtyText = nil
        pendingEditorBuffers[tabID]?.baseFingerprint = EditorContentFingerprint(text: text)
    }

    func currentText(for tabID: UUID) -> String? {
        if let text = pendingEditorBuffers[tabID]?.dirtyText { return text }
        guard let editor = editorControllers[tabID], editor.isEditableTextDocument else { return nil }
        return editor.currentText()
    }

    func saveActiveDocument(in workspace: WorkspaceContext) {
        guard let activeTab = workspace.activeTab,
              case .file = activeTab.kind,
              let editor = editorControllers[activeTab.id],
              editor.isEditableTextDocument
        else { return }
        editor.saveDocument()
    }

    func focusEditor(for tabID: UUID) {
        editorControllers[tabID]?.focusEditor()
    }

    func activeEditorTabID(in workspace: WorkspaceContext) -> UUID? {
        if isViewLoaded, let responder = view.window?.firstResponder as? NSView {
            for (tabID, editor) in editorControllers where responder.isDescendant(of: editor.view) {
                if let tab = workspace.mainPaneRoot.tab(withID: tabID), case .file = tab.kind {
                    return tabID
                }
            }
        }
        guard let activeTab = workspace.activeTab, case .file = activeTab.kind else {
            return nil
        }
        return activeTab.id
    }

    func canFormatActiveDocument(in workspace: WorkspaceContext) -> Bool {
        guard let tabID = activeEditorTabID(in: workspace) else { return false }
        return editorControllers[tabID]?.isEditableTextDocument == true
    }

    func setGitGutterMarkers(_ markers: [Int: GitGutterLineKind], for tabID: UUID) {
        editorControllers[tabID]?.setGitGutterMarkers(markers)
    }

    func toggleLineComment(in workspace: WorkspaceContext) {
        guard let tabID = activeEditorTabID(in: workspace) else { return }
        editorControllers[tabID]?.toggleLineComment()
    }

    func moveLines(_ direction: LineMoveDirection, in workspace: WorkspaceContext) {
        guard let tabID = activeEditorTabID(in: workspace) else { return }
        editorControllers[tabID]?.moveLines(direction)
    }

    func activeEditorSelectionReference(in workspace: WorkspaceContext) -> String? {
        if isViewLoaded, let responder = view.window?.firstResponder as? NSView {
            for (tabID, editor) in editorControllers where responder.isDescendant(of: editor.view) {
                if workspace.mainPaneRoot.tab(withID: tabID) != nil {
                    return editor.currentSelectionReference(workspaceRoot: workspace.rootURL)
                }
            }
        }
        guard let activeTab = workspace.activeTab, case .file = activeTab.kind else {
            return nil
        }
        return editorControllers[activeTab.id]?.currentSelectionReference(workspaceRoot: workspace.rootURL)
    }

    func editorSelectionReference(for tabID: UUID, in workspace: WorkspaceContext) -> String? {
        guard workspace.mainPaneRoot.tab(withID: tabID) != nil else { return nil }
        return editorControllers[tabID]?.currentSelectionReference(workspaceRoot: workspace.rootURL)
    }

    func activeEditorActionContext(in workspace: WorkspaceContext, socketPath: String?) -> PluginActionContextData? {
        if isViewLoaded, let responder = view.window?.firstResponder as? NSView {
            for (tabID, editor) in editorControllers where responder.isDescendant(of: editor.view) {
                if workspace.mainPaneRoot.tab(withID: tabID) != nil {
                    return editor.currentActionContext(workspaceRoot: workspace.rootURL, socketPath: socketPath)
                }
            }
        }
        guard let activeTab = workspace.activeTab, case .file = activeTab.kind else {
            return nil
        }
        return editorControllers[activeTab.id]?.currentActionContext(
            workspaceRoot: workspace.rootURL,
            socketPath: socketPath
        )
    }

    func editorActionContext(for tabID: UUID, in workspace: WorkspaceContext, socketPath: String?) -> PluginActionContextData? {
        guard workspace.mainPaneRoot.tab(withID: tabID) != nil else { return nil }
        return editorControllers[tabID]?.currentActionContext(
            workspaceRoot: workspace.rootURL,
            socketPath: socketPath
        )
    }

    func canSendEditorSelection(in workspace: WorkspaceContext) -> Bool {
        activeEditorSelectionReference(in: workspace) != nil
    }

    @discardableResult
    func pasteText(_ text: String, intoTerminalTab tabID: UUID) -> Bool {
        terminalViews[tabID]?.pasteText(text) ?? false
    }

    func isShowingDiff(in workspace: WorkspaceContext) -> Bool {
        guard let activeTab = workspace.activeTab, case .diff = activeTab.kind else { return false }
        return true
    }

    func selectNextDiffHunk(in workspace: WorkspaceContext) {
        guard let activeTab = workspace.activeTab, case .diff = activeTab.kind else { return }
        diffViews[activeTab.id]?.selectNextHunk()
    }

    func selectPreviousDiffHunk(in workspace: WorkspaceContext) {
        guard let activeTab = workspace.activeTab, case .diff = activeTab.kind else { return }
        diffViews[activeTab.id]?.selectPreviousHunk()
    }

    func activeTerminalTabAndLeaf(in workspace: WorkspaceContext) -> (tabID: UUID, leafID: UUID)? {
        if let responder = view.window?.firstResponder as? NSView {
            for (tabID, terminalView) in terminalViews where responder.isDescendant(of: terminalView) {
                if workspace.mainPaneRoot.tab(withID: tabID) != nil,
                   let leafID = terminalView.activeLeafID {
                    return (tabID, leafID)
                }
            }
        }
        guard let activeTab = workspace.activeTab,
              case .terminal(let session) = activeTab.kind
        else {
            return nil
        }
        let leafID = terminalViews[activeTab.id]?.activeLeafID ?? session.splitRoot.leafSessionIDs.first ?? session.id
        return (activeTab.id, leafID)
    }

    func workingDirectory(forTab tabID: UUID, leafID: UUID) -> URL? {
        terminalViews[tabID]?.workingDirectory(forLeaf: leafID)
    }

    func activeWorkingDirectory(forTab tabID: UUID) -> URL? {
        guard let terminalView = terminalViews[tabID],
              let leafID = terminalView.activeLeafID else {
            return nil
        }
        return terminalView.workingDirectory(forLeaf: leafID)
    }

    func setInitialWorkingDirectory(_ url: URL, forTab tabID: UUID, leafID: UUID) {
        ensureTerminalView(for: tabID).setInitialWorkingDirectory(url, forLeaf: leafID)
    }

    func requestTerminalFocus(tabID: UUID, leafID: UUID) {
        ensureTerminalView(for: tabID).requestFocus(leafID: leafID)
    }

    func focusActiveTerminal(in workspace: WorkspaceContext) {
        guard let pair = activeTerminalTabAndLeaf(in: workspace) else { return }
        requestTerminalFocus(tabID: pair.tabID, leafID: pair.leafID)
    }

    func clearActiveTerminal(in workspace: WorkspaceContext) {
        guard let pair = activeTerminalTabAndLeaf(in: workspace) else { return }
        terminalViews[pair.tabID]?.clearActiveTerminal()
    }

    private func rebuildPaneHierarchy(for rootNode: MainPaneNode) {
        currentRootView?.removeFromSuperview()

        let built = buildPaneView(from: rootNode)
        built.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(built)
        NSLayoutConstraint.activate([
            built.topAnchor.constraint(equalTo: view.topAnchor),
            built.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            built.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            built.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        currentRootView = built
    }

    private func buildPaneView(from node: MainPaneNode) -> NSView {
        switch node {
        case .tabs(let group):
            let controller = ensureGroupController(for: group.id)
            return controller.view

        case .split(let axis, let ratio, let first, let second):
            let splitView = MainPaneSplitView(axis: axis, initialRatio: ratio)
            splitView.addArrangedSubview(buildPaneView(from: first))
            splitView.addArrangedSubview(buildPaneView(from: second))
            return splitView
        }
    }

    private func ensureGroupController(for groupID: UUID) -> MainTabGroupViewController {
        if let existing = groupControllers[groupID] {
            return existing
        }
        let controller = MainTabGroupViewController(groupID: groupID)
        controller.onActivateGroup = { [weak self] id in
            self?.onActivateGroup?(id)
        }
        controller.onSelectTab = { [weak self] gID, tID in
            self?.onSelectTab?(gID, tID)
        }
        controller.onCloseTab = { [weak self] gID, tID in
            self?.onCloseTab?(gID, tID)
        }
        controller.onCloseOtherTabs = { [weak self] gID, tID in
            self?.onCloseOtherTabs?(gID, tID)
        }
        controller.onMoveTab = { [weak self] tabID, sourceGroupID, targetGroupID, targetIndex in
            self?.onMoveTab?(tabID, sourceGroupID, targetGroupID, targetIndex)
        }
        controller.onSplitGroup = { [weak self] gID, axis in
            self?.onSplitGroup?(gID, axis)
        }
        controller.onSplitTab = { [weak self] gID, tID, axis in
            self?.onSplitTab?(gID, tID, axis)
        }
        controller.onCloseGroup = { [weak self] gID in
            self?.onCloseGroup?(gID)
        }
        controller.onOpenTabInStage = { [weak self] gID, tID in
            self?.onOpenTabInStage?(gID, tID)
        }
        controller.onNewFile = { [weak self] in
            self?.onNewFile?()
        }
        controller.onNewTerminal = { [weak self] in
            self?.onNewTerminal?()
        }
        controller.onOpenProjectTree = { [weak self] gID in
            self?.onOpenProjectTree?(gID)
        }
        controller.onOpenDiff = { [weak self] gID, url, staged in
            self?.onOpenDiff?(gID, url, staged)
        }
        controller.onLaunchAgent = { [weak self] preset in
            self?.onLaunchAgent?(preset)
        }
        controller.onOpenFolder = { [weak self] in
            self?.onOpenWorkspaceFolder?()
        }
        controller.onQuickOpen = { [weak self] in
            self?.onQuickOpen?()
        }
        controller.onBifrostTapped = { [weak self] in
            self?.onBifrostTapped?()
        }
        addChild(controller)
        groupControllers[groupID] = controller
        return controller
    }

    private func ensureProjectTreeController(for tabID: UUID) -> ProjectTreeViewController {
        if let existing = projectTreeControllers[tabID] {
            return existing
        }
        let controller = ProjectTreeViewController()
        controller.onOpenFile = { [weak self] url in
            self?.onOpenFile?(url)
        }
        controller.onOpenInStage = { [weak self] url in
            self?.onOpenFileInStage?(url)
        }
        controller.onOpenInTerminal = { [weak self] url in
            self?.onOpenInTerminal?(url)
        }
        controller.onWillMutatePaths = { [weak self] urls in
            self?.onWillMutateFileTreePaths?(urls)
        }
        controller.onDidRenameItem = { [weak self] oldURL, newURL in
            self?.onDidRenameFileTreeItem?(oldURL, newURL)
        }
        controller.onDidDeleteItems = { [weak self] urls in
            self?.onDidDeleteFileTreeItems?(urls)
        }
        controller.openTerminalTargetsProvider = { [weak self] in
            self?.terminalTargetsProvider?(tabID) ?? []
        }
        controller.onSendURLsToTerminal = { [weak self] urls, targetTerminalTabID in
            self?.onSendFileTreeURLsToTerminal?(tabID, urls, targetTerminalTabID)
        }
        controller.pluginActionsProvider = { [weak self] targetURL in
            self?.fileTreePluginActionsProvider?(targetURL) ?? []
        }
        controller.onRunPluginAction = { [weak self] action, targetURL in
            self?.onRunFileTreePluginAction?(action, targetURL)
        }
        addChild(controller)
        projectTreeControllers[tabID] = controller
        return controller
    }

    private func ensureEditorController(for tab: MainTabItem, config: HammertimeConfig) -> EditorDocumentViewController {
        if let existing = editorControllers[tab.id] {
            return existing
        }
        let controller = EditorDocumentViewController(tabID: tab.id, fileURL: tab.fileURL)
        controller.applyConfig(config)
        controller.onMarkDirty = { [weak self] isDirty in
            self?.onMarkDirty?(tab.id, isDirty)
        }
        controller.onSave = { [weak self] content in
            self?.onSaveTab?(tab.id, content)
        }
        controller.onReloadExternalChange = { [weak self] in
            self?.onReloadExternalChange?(tab.id)
        }
        controller.onKeepLocalChanges = { [weak self] in
            self?.onKeepLocalChanges?(tab.id)
        }
        controller.openTerminalTargetsProvider = { [weak self] in
            self?.terminalTargetsProvider?(tab.id) ?? []
        }
        controller.onSendSelectionToTerminal = { [weak self] targetTerminalTabID in
            self?.onSendEditorSelectionToTerminal?(tab.id, targetTerminalTabID)
        }
        controller.onRevealInProjectTree = { [weak self] fileURL in
            self?.onRevealFileInProjectTree?(tab.id, fileURL)
        }
        controller.pluginActionsProvider = { [weak self] fileURL in
            self?.editorPluginActionsProvider?(tab.id, fileURL) ?? []
        }
        controller.onRunPluginAction = { [weak self] action in
            self?.onRunEditorPluginAction?(tab.id, action)
        }
        addChild(controller)
        editorControllers[tab.id] = controller
        onEditorTabCreated?(tab.id)
        return controller
    }

    private func ensureDiffView(for tabID: UUID) -> DiffContentView {
        if let existing = diffViews[tabID] {
            return existing
        }
        let diffView = DiffContentView()
        diffView.onStageHunk = { [weak self] diff, index in
            self?.onStageHunk?(diff, index)
        }
        diffView.onUnstageHunk = { [weak self] diff, index in
            self?.onUnstageHunk?(diff, index)
        }
        diffView.onRevertHunk = { [weak self] diff, index in
            self?.onRevertHunk?(diff, index)
        }
        diffView.onOpenFileAtLine = { [weak self] url, line in
            self?.onOpenFileAtLine?(url, line)
        }
        diffView.onAddReviewComment = { [weak self] comment in
            self?.onAddReviewComment?(comment)
        }
        diffView.onUpdateReviewComment = { [weak self] id, body in
            self?.onUpdateReviewComment?(id, body)
        }
        diffView.onDeleteReviewComment = { [weak self] id in
            self?.onDeleteReviewComment?(id)
        }
        diffView.onClearReviewComments = { [weak self] in
            self?.onClearReviewComments?()
        }
        diffView.onSendReviewToTerminal = { [weak self] targetTabID in
            self?.onSendReviewToTerminal?(targetTabID)
        }
        diffView.onSendReferenceToTerminal = { [weak self] reference, targetTabID in
            self?.onSendReferenceToTerminal?(reference, targetTabID)
        }
        diffViews[tabID] = diffView
        return diffView
    }

    func setBorrowedTerminalIDs(_ ids: Set<UUID>) {
        borrowedTerminalIDs = ids
    }

    func borrowTerminalView(
        for tabID: UUID,
        workspaceID: UUID,
        session: TerminalSession,
        config: HammertimeConfig,
        environment: [String: String]
    ) -> TerminalTabContentView {
        borrowedTerminalIDs.insert(tabID)
        let terminalView = ensureTerminalView(for: tabID)
        terminalView.isHidden = false
        terminalView.setIsolationHeaderVisible(false)
        terminalView.update(
            session: session,
            workspaceID: workspaceID,
            repositoryRoot: session.workingDirectory,
            isActive: true,
            envVars: environment,
            restoreMode: config.sessionRestoreMode,
            preservePlaceholders: updatePlaceholderLeafIDs,
            isGitRepository: true
        )
        terminalView.setSurfaceActive(true)
        return terminalView
    }

    private func ensureTerminalView(for tabID: UUID) -> TerminalTabContentView {
        if let existing = terminalViews[tabID] {
            return existing
        }
        let terminalView = TerminalTabContentView(tabID: tabID, persistentTerminals: persistentTerminals)
        terminalView.onLeafSnapshotChanged = { [weak self] tabID, leafID, snapshot in
            self?.onTerminalLeafSnapshotChanged?(tabID, leafID, snapshot)
        }
        terminalView.onLeafConnected = { [weak self] tabID, leafID in
            self?.onTerminalLeafConnected?(tabID, leafID)
        }
        terminalView.onSplitRootChanged = { [weak self] tabID, tree in
            self?.onTerminalSplitRootChanged?(tabID, tree)
        }
        terminalView.onTitleChanged = { [weak self] tID, title in
            self?.onTerminalTitleChanged?(tID, title)
        }
        terminalView.onDirectoryChanged = { [weak self] tID, url in
            self?.onTerminalDirectoryChanged?(tID, url)
        }
        terminalView.onBell = { [weak self] tID in
            self?.onTerminalBell?(tID)
        }
        terminalView.onCommandFinished = { [weak self] tID, exitCode, durationNanos in
            self?.onTerminalCommandFinished?(tID, exitCode, durationNanos)
        }
        terminalView.onProgressChanged = { [weak self] tID, activity in
            self?.onTerminalProgressChanged?(tID, activity)
        }
        terminalView.onLeafFocused = { [weak self] tID, leafID in
            self?.onTerminalLeafFocused?(tID, leafID)
        }
        terminalView.onCloseLeaf = { [weak self] tID, leafID, processAlive in
            self?.onTerminalCloseLeaf?(tID, leafID, processAlive)
        }
        terminalView.onOpenFileLink = { [weak self] url, line, column in
            self?.onTerminalOpenFileLink?(url, line, column)
        }
        terminalView.onPromoteToWorktree = { [weak self] tID in
            self?.onPromoteTerminalToWorktree?(tID)
        }
        terminalView.onMergeWorktree = { [weak self] tID in
            self?.onMergeTerminalWorktree?(tID)
        }
        terminalView.onResumePendingSession = { [weak self] tID in
            self?.onResumePendingTerminal?(tID)
        }
        terminalView.onOpenPendingShellOnly = { [weak self] tID in
            self?.onOpenPendingShellOnly?(tID)
        }
        terminalViews[tabID] = terminalView
        return terminalView
    }

    func hasHostsForAllLeaves(tabID: UUID) -> Bool {
        terminalViews[tabID]?.hasHostsForAllLeaves == true
    }
}

@MainActor
final class MainTabGroupViewController: NSViewController {
    var onActivateGroup: ((UUID) -> Void)?
    var onSelectTab: ((UUID, UUID) -> Void)?
    var onCloseTab: ((UUID, UUID) -> Void)?
    var onCloseOtherTabs: ((UUID, UUID) -> Void)?
    var onMoveTab: ((UUID, UUID, UUID, Int?) -> Void)?
    var onSplitGroup: ((UUID, TerminalSplitAxis) -> Void)?
    var onSplitTab: ((UUID, UUID, TerminalSplitAxis) -> Void)?
    var onCloseGroup: ((UUID) -> Void)?
    var onOpenTabInStage: ((UUID, UUID) -> Void)?
    var onNewFile: (() -> Void)?
    var onNewTerminal: (() -> Void)?
    var onOpenProjectTree: ((UUID) -> Void)?
    var onOpenDiff: ((UUID, URL, Bool) -> Void)?
    var onLaunchAgent: ((AgentPreset) -> Void)?
    var onOpenFolder: (() -> Void)?
    var onQuickOpen: (() -> Void)?
    var onBifrostTapped: (() -> Void)?

    let groupID: UUID

    private let headerBar = TabHeaderDropView()
    private let tabsScrollView = TabBarScrollView()
    private let tabsDocView = NSView()
    private let tabsStack = NSStackView()
    private let dropIndicatorView = NSView()
    private let addTabButton = HTHoverButton(
        symbolName: "plus",
        lucideName: "plus",
        iconSize: 13.5,
        pointSize: 12.5,
        weight: .regular,
        cornerRadius: HTDesignTokens.Radius.s,
        toolTip: "New Tab..."
    )
    private let splitRightButton = HTHoverButton(
        symbolName: "rectangle.split.2x1",
        lucideName: "columns-2",
        iconSize: 14,
        pointSize: 12.5,
        weight: .regular,
        cornerRadius: HTDesignTokens.Radius.s,
        toolTip: "Split Right (Cmd+\\)"
    )
    private let splitDownButton = HTHoverButton(
        symbolName: "rectangle.split.1x2",
        lucideName: "rows-2",
        iconSize: 14,
        pointSize: 12.5,
        weight: .regular,
        cornerRadius: HTDesignTokens.Radius.s,
        toolTip: "Split Down (Cmd+Shift+\\)"
    )
    private let closePaneButton = HTHoverButton(
        symbolName: "xmark",
        lucideName: "x",
        iconSize: 12,
        pointSize: 11.5,
        weight: .medium,
        cornerRadius: HTDesignTokens.Radius.s,
        toolTip: "Закрыть панель (⌘W)"
    )
    private let paneActionsStack = NSStackView()
    private let headerSeparator = HTHairlineView(orientation: .horizontal)
    private let contentContainer = NSView()
    private let emptyStateView = MainEmptyStateView()

    private var tabsLeadingExpandedConstraint: NSLayoutConstraint?
    private var tabsLeadingCollapsedConstraint: NSLayoutConstraint?
    private var tabsScrollPreferredWidthConstraint: NSLayoutConstraint?

    private var hostedTabViews: [UUID: NSView] = [:]
    private var pillViewsByTabID: [UUID: MainTabPillView] = [:]
    private var renderedPillStates: [TabPillState] = []
    private var resolvedFilePathCache: [URL: String] = [:]
    private var agents: [AgentPreset] = HammertimeConfig.defaultAgents
    private var workspaceRootURL: URL?
    private var workspaceName: String?
    private var gitStatus: GitRepositoryStatus?
    private var currentTabCount = 0
    private var isActiveGroupState = false
    private var showActiveGroupBorderState = false
    private var lastActiveTabID: UUID?

    private struct TabPillState: Equatable {
        enum KindTag: Equatable {
            case projectTree
            case file(URL?)
            case diff(staged: Bool)
            case terminal(activity: TerminalActivityState, statusText: String?)
        }

        let tabID: UUID
        let title: String
        let isDirty: Bool
        let isActive: Bool
        let isAgent: Bool
        let kind: KindTag
    }

    init(groupID: UUID) {
        self.groupID = groupID
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        let root = GroupContainerView()
        root.onMouseDown = { [weak self] in
            guard let self else { return }
            self.onActivateGroup?(self.groupID)
        }
        root.onAppearanceChanged = { [weak self] in
            self?.applyGroupAppearance()
        }
        root.wantsLayer = true
        view = root

        setupHeaderBar()

        contentContainer.translatesAutoresizingMaskIntoConstraints = false
        contentContainer.wantsLayer = true
        contentContainer.layer?.masksToBounds = true

        emptyStateView.onOpenFolder = { [weak self] in self?.onOpenFolder?() }
        emptyStateView.onNewTerminal = { [weak self] in self?.onNewTerminal?() }
        emptyStateView.onQuickOpen = { [weak self] in self?.onQuickOpen?() }
        emptyStateView.onBifrostTapped = { [weak self] in self?.onBifrostTapped?() }
        emptyStateView.onClosePane = { [weak self] in
            guard let self else { return }
            self.onCloseGroup?(self.groupID)
        }

        view.addSubview(headerBar)
        view.addSubview(headerSeparator)
        view.addSubview(contentContainer)
        contentContainer.addSubview(emptyStateView)

        NSLayoutConstraint.activate([
            headerBar.topAnchor.constraint(equalTo: view.topAnchor),
            headerBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            headerBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            headerBar.heightAnchor.constraint(equalToConstant: HTDesignTokens.Metrics.titlebarHeight),

            headerSeparator.topAnchor.constraint(equalTo: headerBar.bottomAnchor),
            headerSeparator.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            headerSeparator.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            contentContainer.topAnchor.constraint(equalTo: headerSeparator.bottomAnchor),
            contentContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            contentContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            contentContainer.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            emptyStateView.centerXAnchor.constraint(equalTo: contentContainer.centerXAnchor),
            emptyStateView.centerYAnchor.constraint(equalTo: contentContainer.centerYAnchor),
            emptyStateView.leadingAnchor.constraint(greaterThanOrEqualTo: contentContainer.leadingAnchor, constant: 12),
            emptyStateView.trailingAnchor.constraint(lessThanOrEqualTo: contentContainer.trailingAnchor, constant: -12),
        ])

        applyGroupAppearance()
    }

    func update(
        group: MainTabGroup,
        isActiveGroup: Bool,
        showActiveGroupBorder: Bool,
        needsTrafficLightsClearance: Bool,
        agentTouchedPaths: Set<String>,
        agents: [AgentPreset],
        workspaceRootURL: URL?,
        workspaceName: String?,
        gitStatus: GitRepositoryStatus?,
        contentViewsByTabID: [UUID: NSView]
    ) {
        loadViewIfNeeded()

        self.agents = agents.isEmpty ? HammertimeConfig.defaultAgents : agents
        self.workspaceRootURL = workspaceRootURL
        self.workspaceName = workspaceName
        self.gitStatus = gitStatus
        self.currentTabCount = group.tabs.count
        isActiveGroupState = isActiveGroup
        showActiveGroupBorderState = showActiveGroupBorder
        closePaneButton.isHidden = !showActiveGroupBorder
        emptyStateView.setCanClosePane(showActiveGroupBorder)
        applyGroupAppearance()

        tabsLeadingExpandedConstraint?.isActive = !needsTrafficLightsClearance
        tabsLeadingCollapsedConstraint?.isActive = needsTrafficLightsClearance

        rebuildTabs(tabs: group.tabs, activeTabID: group.activeTabID, agentTouchedPaths: agentTouchedPaths)

        let validTabIDs = Set(group.tabs.map(\.id))
        for (tabID, hosted) in hostedTabViews where !validTabIDs.contains(tabID) || contentViewsByTabID[tabID] == nil {
            if hosted.superview === contentContainer {
                hosted.removeFromSuperview()
            }
            hostedTabViews.removeValue(forKey: tabID)
        }

        for tab in group.tabs {
            guard let targetView = contentViewsByTabID[tab.id] else { continue }
            if targetView.superview !== contentContainer {
                targetView.removeFromSuperview()
                targetView.translatesAutoresizingMaskIntoConstraints = false
                contentContainer.addSubview(targetView)
                NSLayoutConstraint.activate([
                    targetView.topAnchor.constraint(equalTo: contentContainer.topAnchor),
                    targetView.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
                    targetView.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
                    targetView.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor),
                ])
            }
            hostedTabViews[tab.id] = targetView
            targetView.isHidden = (tab.id != group.activeTabID)
        }

        emptyStateView.isHidden = group.activeTab != nil
    }

    func playMolotilkaEmptyStateIfVisible() {
        guard !emptyStateView.isHidden else { return }
        emptyStateView.playMolotilkaSplitFlap()
    }

    private func applyGroupAppearance() {
        view.layer?.backgroundColor = HTColors.mainBackground.resolvedCGColor(in: view)
        headerBar.layer?.backgroundColor = HTColors.mainBackground.resolvedCGColor(in: headerBar)

        if showActiveGroupBorderState {
            view.layer?.borderWidth = 1
            let border = isActiveGroupState ? HTColors.focusBorder : HTColors.hairline
            view.layer?.borderColor = border.resolvedCGColor(in: view)
        } else {
            view.layer?.borderWidth = 0
            view.layer?.borderColor = nil
        }
    }

    private func setupHeaderBar() {
        headerBar.wantsLayer = true
        headerBar.translatesAutoresizingMaskIntoConstraints = false
        headerBar.onSingleClick = { [weak self] in
            guard let self else { return }
            self.onActivateGroup?(self.groupID)
        }
        headerBar.registerForDraggedTypes([.hammertimeMainTabDrag])
        headerBar.onDraggingEntered = { [weak self] info in
            self?.handleTabDragUpdated(info) ?? []
        }
        headerBar.onDraggingUpdated = { [weak self] info in
            self?.handleTabDragUpdated(info) ?? []
        }
        headerBar.onDraggingExited = { [weak self] in
            self?.hideDropIndicator()
        }
        headerBar.onDraggingEnded = { [weak self] in
            self?.hideDropIndicator()
        }
        headerBar.onPerformDragOperation = { [weak self] info in
            self?.handleTabDragPerform(info) ?? false
        }

        tabsScrollView.drawsBackground = false
        tabsScrollView.automaticallyAdjustsContentInsets = false
        tabsScrollView.contentInsets = NSEdgeInsets()
        tabsScrollView.hasHorizontalScroller = true
        tabsScrollView.hasVerticalScroller = false
        tabsScrollView.scrollerStyle = .overlay
        tabsScrollView.autohidesScrollers = true
        tabsScrollView.horizontalScrollElasticity = .allowed
        tabsScrollView.verticalScrollElasticity = .none
        tabsScrollView.translatesAutoresizingMaskIntoConstraints = false
        tabsScrollView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        tabsScrollView.setContentHuggingPriority(.defaultLow, for: .horizontal)

        tabsStack.orientation = .horizontal
        tabsStack.alignment = .centerY
        tabsStack.spacing = HTDesignTokens.Spacing.xs
        tabsStack.edgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        tabsStack.translatesAutoresizingMaskIntoConstraints = false

        tabsDocView.translatesAutoresizingMaskIntoConstraints = false
        tabsDocView.addSubview(tabsStack)
        tabsScrollView.documentView = tabsDocView

        dropIndicatorView.wantsLayer = true
        dropIndicatorView.layer?.cornerRadius = 1
        dropIndicatorView.isHidden = true

        addTabButton.target = self
        addTabButton.action = #selector(addTabButtonTapped)
        addTabButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        splitRightButton.target = self
        splitRightButton.action = #selector(splitRightTapped)
        splitRightButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        splitDownButton.target = self
        splitDownButton.action = #selector(splitDownTapped)
        splitDownButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        closePaneButton.target = self
        closePaneButton.action = #selector(closePaneTapped)
        closePaneButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        closePaneButton.isHidden = true

        paneActionsStack.orientation = .horizontal
        paneActionsStack.alignment = .centerY
        paneActionsStack.spacing = 2
        paneActionsStack.translatesAutoresizingMaskIntoConstraints = false
        paneActionsStack.addArrangedSubview(splitRightButton)
        paneActionsStack.addArrangedSubview(splitDownButton)
        paneActionsStack.addArrangedSubview(closePaneButton)

        headerBar.addSubview(tabsScrollView)
        headerBar.addSubview(addTabButton)
        headerBar.addSubview(paneActionsStack)
        headerBar.addSubview(dropIndicatorView)

        let expandedLeading = tabsScrollView.leadingAnchor.constraint(equalTo: headerBar.leadingAnchor, constant: HTDesignTokens.Spacing.sm)
        let collapsedLeading = tabsScrollView.leadingAnchor.constraint(equalTo: headerBar.leadingAnchor, constant: HTDesignTokens.Metrics.collapsedTabsLeadingInset)
        tabsLeadingExpandedConstraint = expandedLeading
        tabsLeadingCollapsedConstraint = collapsedLeading

        let scrollPreferredWidth = tabsScrollView.widthAnchor.constraint(equalToConstant: 0)
        scrollPreferredWidth.priority = .defaultLow
        tabsScrollPreferredWidthConstraint = scrollPreferredWidth

        let clipView = tabsScrollView.contentView
        NSLayoutConstraint.activate([
            tabsDocView.topAnchor.constraint(equalTo: clipView.topAnchor),
            tabsDocView.bottomAnchor.constraint(equalTo: clipView.bottomAnchor),
            tabsDocView.leadingAnchor.constraint(equalTo: clipView.leadingAnchor),
            tabsDocView.heightAnchor.constraint(equalToConstant: HTDesignTokens.Metrics.titlebarHeight),

            tabsStack.topAnchor.constraint(equalTo: tabsDocView.topAnchor),
            tabsStack.bottomAnchor.constraint(equalTo: tabsDocView.bottomAnchor),
            tabsStack.leadingAnchor.constraint(equalTo: tabsDocView.leadingAnchor),
            tabsStack.trailingAnchor.constraint(equalTo: tabsDocView.trailingAnchor),

            expandedLeading,
            tabsScrollView.topAnchor.constraint(equalTo: headerBar.topAnchor),
            tabsScrollView.bottomAnchor.constraint(equalTo: headerBar.bottomAnchor),
            scrollPreferredWidth,

            addTabButton.leadingAnchor.constraint(equalTo: tabsScrollView.trailingAnchor, constant: HTDesignTokens.Spacing.xs),
            addTabButton.trailingAnchor.constraint(lessThanOrEqualTo: paneActionsStack.leadingAnchor, constant: -HTDesignTokens.Spacing.s),
            addTabButton.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            addTabButton.widthAnchor.constraint(equalToConstant: 26),
            addTabButton.heightAnchor.constraint(equalToConstant: 26),

            splitRightButton.widthAnchor.constraint(equalToConstant: 26),
            splitRightButton.heightAnchor.constraint(equalToConstant: 26),
            splitDownButton.widthAnchor.constraint(equalToConstant: 26),
            splitDownButton.heightAnchor.constraint(equalToConstant: 26),
            closePaneButton.widthAnchor.constraint(equalToConstant: 26),
            closePaneButton.heightAnchor.constraint(equalToConstant: 26),

            paneActionsStack.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            paneActionsStack.trailingAnchor.constraint(equalTo: headerBar.trailingAnchor, constant: -HTDesignTokens.Spacing.s),
        ])
    }

    private func rebuildTabs(tabs: [MainTabItem], activeTabID: UUID?, agentTouchedPaths: Set<String>) {
        let activeTabChanged = (activeTabID != lastActiveTabID)
        lastActiveTabID = activeTabID

        let desiredStates: [TabPillState] = tabs.map { tab in
            let isAgentBadge: Bool
            let kindTag: TabPillState.KindTag
            switch tab.kind {
            case .file:
                if !agentTouchedPaths.isEmpty, let url = tab.fileURL {
                    let standardized = url.standardizedFileURL
                    let resolvedPath: String
                    if let cached = resolvedFilePathCache[standardized] {
                        resolvedPath = cached
                    } else {
                        let computed = standardized.resolvingSymlinksInPath().path
                        resolvedFilePathCache[standardized] = computed
                        resolvedPath = computed
                    }
                    isAgentBadge = agentTouchedPaths.contains(resolvedPath)
                } else {
                    isAgentBadge = false
                }
                kindTag = .file(tab.fileURL)
            case .terminal(let session):
                isAgentBadge = session.initialCommand != nil
                let presentation = TerminalSmartTitleResolver.resolve(
                    session: session,
                    branchName: gitStatus?.branch.head,
                    workspaceName: workspaceName
                )
                kindTag = .terminal(activity: session.activity, statusText: presentation.tickerText)
            case .diff(let staged):
                isAgentBadge = false
                kindTag = .diff(staged: staged)
            case .projectTree:
                isAgentBadge = false
                kindTag = .projectTree
            }

            return TabPillState(
                tabID: tab.id,
                title: tab.title,
                isDirty: tab.isDirty,
                isActive: tab.id == activeTabID,
                isAgent: isAgentBadge,
                kind: kindTag
            )
        }

        if desiredStates == renderedPillStates {
            if activeTabChanged, let activeTabID {
                scrollActiveTabToVisible(activeTabID: activeTabID)
            }
            return
        }

        let savedScrollX = tabsScrollView.contentView.bounds.origin.x
        let validIDs = Set(tabs.map(\.id))
        for (tabID, pill) in pillViewsByTabID where !validIDs.contains(tabID) {
            tabsStack.removeArrangedSubview(pill)
            pill.removeFromSuperview()
            pillViewsByTabID.removeValue(forKey: tabID)
        }
        if resolvedFilePathCache.count > max(32, tabs.count * 2) {
            let activeFileURLs = Set(tabs.compactMap { $0.fileURL?.standardizedFileURL })
            resolvedFilePathCache = resolvedFilePathCache.filter { activeFileURLs.contains($0.key) }
        }

        let previousOrder = renderedPillStates.map(\.tabID)
        let desiredOrder = desiredStates.map(\.tabID)
        let orderChanged = previousOrder != desiredOrder

        for (index, (tab, state)) in zip(tabs, desiredStates).enumerated() {
            let statusTooltip: String?
            if case .terminal(_, let statusText) = state.kind {
                statusTooltip = statusText
            } else {
                statusTooltip = nil
            }
            let canCloseOthers = tabs.count > 1

            let pill: MainTabPillView
            if let existing = pillViewsByTabID[tab.id] {
                existing.update(
                    tab: tab,
                    isActive: state.isActive,
                    isAgent: state.isAgent,
                    statusTooltip: statusTooltip,
                    canCloseOthers: canCloseOthers
                )
                pill = existing
            } else {
                let created = MainTabPillView(
                    tab: tab,
                    groupID: groupID,
                    isActive: state.isActive,
                    isAgent: state.isAgent,
                    statusTooltip: statusTooltip,
                    canCloseOthers: canCloseOthers,
                    onSelect: { [weak self] in
                        guard let self else { return }
                        self.onActivateGroup?(self.groupID)
                        self.onSelectTab?(self.groupID, tab.id)
                    },
                    onClose: { [weak self] in
                        guard let self else { return }
                        self.onCloseTab?(self.groupID, tab.id)
                    },
                    onCloseOthers: { [weak self] in
                        guard let self else { return }
                        self.onCloseOtherTabs?(self.groupID, tab.id)
                    },
                    onSplitTab: { [weak self] axis in
                        guard let self else { return }
                        self.onSplitTab?(self.groupID, tab.id, axis)
                    },
                    onOpenInStage: { [weak self] in
                        guard let self else { return }
                        self.onOpenTabInStage?(self.groupID, tab.id)
                    }
                )
                pillViewsByTabID[tab.id] = created
                pill = created
            }

            if orderChanged || pill.superview !== tabsStack {
                let currentArranged = tabsStack.arrangedSubviews
                if index < currentArranged.count, currentArranged[index] === pill {
                    continue
                }
                if pill.superview === tabsStack {
                    tabsStack.removeArrangedSubview(pill)
                    pill.removeFromSuperview()
                }
                let insertAt = min(index, tabsStack.arrangedSubviews.count)
                tabsStack.insertArrangedSubview(pill, at: insertAt)
            }
        }

        renderedPillStates = desiredStates

        tabsDocView.layoutSubtreeIfNeeded()
        let newWidth = tabsDocView.fittingSize.width
        let widthChanged = abs((tabsScrollPreferredWidthConstraint?.constant ?? 0) - newWidth) > 0.5
        if widthChanged {
            tabsScrollPreferredWidthConstraint?.constant = newWidth
        }
        if orderChanged || widthChanged || activeTabChanged {
            headerBar.layoutSubtreeIfNeeded()
        }

        let maxX = max(0, tabsDocView.frame.width - tabsScrollView.contentView.bounds.width)
        let clampedX = min(max(0, savedScrollX), maxX)
        if abs(clampedX - tabsScrollView.contentView.bounds.origin.x) > 0.5 {
            tabsScrollView.contentView.scroll(to: NSPoint(x: clampedX, y: 0))
            tabsScrollView.reflectScrolledClipView(tabsScrollView.contentView)
        }

        if activeTabChanged, let activeTabID {
            scrollActiveTabToVisible(activeTabID: activeTabID)
        }
    }

    private func scrollActiveTabToVisible(activeTabID: UUID) {
        guard let pill = tabsStack.arrangedSubviews.compactMap({ $0 as? MainTabPillView }).first(where: { $0.tabID == activeTabID }) else {
            return
        }
        let pillFrame = tabsDocView.convert(pill.bounds, from: pill)
        let visibleRect = tabsScrollView.contentView.bounds
        let maxX = max(0, tabsDocView.frame.width - visibleRect.width)
        guard maxX > 0 else { return }

        let padding: CGFloat = 12
        var targetX = visibleRect.origin.x
        if pillFrame.minX - padding < visibleRect.minX {
            targetX = max(0, pillFrame.minX - padding)
        } else if pillFrame.maxX + padding > visibleRect.maxX {
            targetX = min(maxX, pillFrame.maxX + padding - visibleRect.width)
        }
        if abs(targetX - visibleRect.origin.x) > 0.5 {
            tabsScrollView.contentView.scroll(to: NSPoint(x: targetX, y: 0))
            tabsScrollView.reflectScrolledClipView(tabsScrollView.contentView)
        }
    }

    private func dragPayload(from info: NSDraggingInfo) -> MainTabDragPayload? {
        guard let data = info.draggingPasteboard.data(forType: .hammertimeMainTabDrag) else {
            return nil
        }
        return try? JSONDecoder().decode(MainTabDragPayload.self, from: data)
    }

    private func computeInsertionIndexAndIndicatorX(for windowLocation: NSPoint) -> (index: Int, headerX: CGFloat) {
        let pills = tabsStack.arrangedSubviews.compactMap { $0 as? MainTabPillView }
        let stackPoint = tabsStack.convert(windowLocation, from: nil)

        var insertionIndex = pills.count
        for (index, pill) in pills.enumerated() {
            if stackPoint.x < pill.frame.midX {
                insertionIndex = index
                break
            }
        }

        let headerX: CGFloat
        if pills.isEmpty {
            headerX = tabsScrollView.frame.minX + 2
        } else if insertionIndex == 0 {
            let minX = headerBar.convert(NSPoint(x: pills[0].frame.minX, y: 0), from: tabsStack).x
            headerX = minX - 2
        } else if insertionIndex >= pills.count {
            let maxX = headerBar.convert(NSPoint(x: pills[pills.count - 1].frame.maxX, y: 0), from: tabsStack).x
            headerX = maxX + 2
        } else {
            let prevMax = pills[insertionIndex - 1].frame.maxX
            let nextMin = pills[insertionIndex].frame.minX
            let mid = (prevMax + nextMin) * 0.5
            headerX = headerBar.convert(NSPoint(x: mid, y: 0), from: tabsStack).x
        }

        let minAllowed = tabsScrollView.frame.minX
        let maxAllowed = max(minAllowed, tabsScrollView.frame.maxX)
        return (insertionIndex, min(max(headerX, minAllowed), maxAllowed))
    }

    private func handleTabDragUpdated(_ info: NSDraggingInfo) -> NSDragOperation {
        guard dragPayload(from: info) != nil else {
            hideDropIndicator()
            return []
        }

        autoScrollTabsIfNeeded(windowLocation: info.draggingLocation)

        let (_, headerX) = computeInsertionIndexAndIndicatorX(for: info.draggingLocation)
        let indicatorHeight = HTDesignTokens.Metrics.tabPillHeight
        let y = (headerBar.bounds.height - indicatorHeight) * 0.5
        dropIndicatorView.frame = NSRect(x: headerX - 1, y: y, width: 2, height: indicatorHeight)
        dropIndicatorView.layer?.backgroundColor = HTColors.focusBorder.resolvedCGColor(in: headerBar)
        dropIndicatorView.isHidden = false
        return .move
    }

    private func autoScrollTabsIfNeeded(windowLocation: NSPoint) {
        let maxX = max(0, tabsDocView.frame.width - tabsScrollView.contentView.bounds.width)
        guard maxX > 0 else { return }

        let scrollPoint = tabsScrollView.convert(windowLocation, from: nil)
        let edgeZone: CGFloat = 24
        let step: CGFloat = 10
        let currentX = tabsScrollView.contentView.bounds.origin.x
        var nextX = currentX
        if scrollPoint.x >= 0 && scrollPoint.x < edgeZone {
            nextX = max(0, currentX - step)
        } else if scrollPoint.x <= tabsScrollView.bounds.width && scrollPoint.x > tabsScrollView.bounds.width - edgeZone {
            nextX = min(maxX, currentX + step)
        }
        if abs(nextX - currentX) > 0.5 {
            tabsScrollView.contentView.scroll(to: NSPoint(x: nextX, y: 0))
            tabsScrollView.reflectScrolledClipView(tabsScrollView.contentView)
        }
    }

    private func hideDropIndicator() {
        dropIndicatorView.isHidden = true
    }

    private func handleTabDragPerform(_ info: NSDraggingInfo) -> Bool {
        hideDropIndicator()
        guard let payload = dragPayload(from: info) else { return false }
        let (insertionIndex, _) = computeInsertionIndexAndIndicatorX(for: info.draggingLocation)
        onMoveTab?(payload.tabID, payload.sourceGroupID, groupID, insertionIndex)
        return true
    }

    @objc private func addTabButtonTapped() {
        onActivateGroup?(groupID)
        let menu = NSMenu()
        menu.autoenablesItems = false

        let termItem = NSMenuItem(title: "New Terminal", action: #selector(newTerminalTapped), keyEquivalent: "t")
        termItem.target = self
        menu.addItem(termItem)

        let newFileItem = NSMenuItem(title: "New File...", action: #selector(newFileTapped), keyEquivalent: "n")
        newFileItem.target = self
        menu.addItem(newFileItem)

        let quickOpenItem = NSMenuItem(title: "Open File...", action: #selector(quickOpenTapped), keyEquivalent: "")
        quickOpenItem.target = self
        menu.addItem(quickOpenItem)

        let filesTreeItem = NSMenuItem(title: "Files", action: #selector(openProjectTreeTapped), keyEquivalent: "")
        filesTreeItem.target = self
        menu.addItem(filesTreeItem)

        if let rootURL = workspaceRootURL, let gitStatus {
            let diffEntries: [(entry: GitStatusEntry, staged: Bool)] =
                gitStatus.entries.filter { $0.isUnstaged || $0.isUntracked }.map { ($0, false) }
                + gitStatus.stagedEntries.map { ($0, true) }

            let diffRootItem = NSMenuItem(title: "Open Git Diff", action: nil, keyEquivalent: "")
            let diffSubmenu = NSMenu(title: "Open Git Diff")
            diffSubmenu.autoenablesItems = false
            if diffEntries.isEmpty {
                let emptyItem = NSMenuItem(title: "No Git Changes", action: nil, keyEquivalent: "")
                emptyItem.isEnabled = false
                diffSubmenu.addItem(emptyItem)
            } else {
                for item in diffEntries.prefix(30) {
                    let suffix = item.staged ? " (Staged)" : ""
                    let fileURL = rootURL.appendingPathComponent(item.entry.path).standardizedFileURL
                    let menuItem = NSMenuItem(
                        title: "\(item.entry.path)\(suffix)",
                        action: #selector(openDiffFromMenuTapped(_:)),
                        keyEquivalent: ""
                    )
                    menuItem.target = self
                    menuItem.representedObject = AddTabDiffPayload(fileURL: fileURL, staged: item.staged)
                    diffSubmenu.addItem(menuItem)
                }
            }
            diffRootItem.submenu = diffSubmenu
            menu.addItem(diffRootItem)
        }

        let agentRootItem = NSMenuItem(title: "Launch Agent", action: nil, keyEquivalent: "")
        let agentSubmenu = NSMenu(title: "Launch Agent")
        for (index, preset) in agents.enumerated() {
            let item = NSMenuItem(
                title: "\(preset.name)  (\(preset.command))",
                action: #selector(launchAgentMenuTapped(_:)),
                keyEquivalent: ""
            )
            item.tag = index
            item.target = self
            agentSubmenu.addItem(item)
        }
        agentRootItem.submenu = agentSubmenu
        menu.addItem(agentRootItem)

        menu.addItem(.separator())

        let splitRightItem = NSMenuItem(title: "Split Pane Right", action: #selector(splitRightTapped), keyEquivalent: "")
        splitRightItem.target = self
        menu.addItem(splitRightItem)

        let splitDownItem = NSMenuItem(title: "Split Pane Down", action: #selector(splitDownTapped), keyEquivalent: "")
        splitDownItem.target = self
        menu.addItem(splitDownItem)

        if showActiveGroupBorderState {
            let closePaneItem = NSMenuItem(title: "Закрыть панель", action: #selector(closePaneTapped), keyEquivalent: "")
            closePaneItem.target = self
            menu.addItem(closePaneItem)
        }

        let anchor = NSPoint(x: 0, y: addTabButton.bounds.height + 4)
        menu.popUp(positioning: nil, at: anchor, in: addTabButton)
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        emptyStateView.updateLayout(forAvailableWidth: contentContainer.bounds.width)
    }

    @objc private func quickOpenTapped() {
        onQuickOpen?()
    }

    @objc private func openProjectTreeTapped() {
        onOpenProjectTree?(groupID)
    }

    @objc private func openDiffFromMenuTapped(_ sender: NSMenuItem) {
        guard let payload = sender.representedObject as? AddTabDiffPayload else { return }
        onOpenDiff?(groupID, payload.fileURL, payload.staged)
    }

    @objc private func newFileTapped() {
        onNewFile?()
    }

    @objc private func newTerminalTapped() {
        onNewTerminal?()
    }

    @objc private func launchAgentMenuTapped(_ sender: NSMenuItem) {
        guard agents.indices.contains(sender.tag) else { return }
        onLaunchAgent?(agents[sender.tag])
    }

    @objc private func splitRightTapped() {
        onActivateGroup?(groupID)
        onSplitGroup?(groupID, .vertical)
    }

    @objc private func splitDownTapped() {
        onActivateGroup?(groupID)
        onSplitGroup?(groupID, .horizontal)
    }

    @objc private func closePaneTapped() {
        onCloseGroup?(groupID)
    }
}

@MainActor
private final class TabHeaderDropView: HTTitlebarDragView {
    var onDraggingEntered: ((NSDraggingInfo) -> NSDragOperation)?
    var onDraggingUpdated: ((NSDraggingInfo) -> NSDragOperation)?
    var onDraggingExited: (() -> Void)?
    var onDraggingEnded: (() -> Void)?
    var onPerformDragOperation: ((NSDraggingInfo) -> Bool)?

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        onDraggingEntered?(sender) ?? []
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        onDraggingUpdated?(sender) ?? []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        onDraggingExited?()
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        onDraggingEnded?()
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        onPerformDragOperation?(sender) ?? false
    }
}

@MainActor
private final class TabBarScrollView: NSScrollView {
    override var mouseDownCanMoveWindow: Bool { false }

    private var isOverflowingHorizontally: Bool {
        guard let documentView else { return false }
        return documentView.frame.width > contentView.bounds.width + 1
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        var cursor: NSView? = hit
        while let current = cursor {
            if current is MainTabPillView || current is NSScroller {
                return hit
            }
            if current === self {
                if isOverflowingHorizontally {
                    return hit
                }
                if let documentView {
                    let localInDoc = documentView.convert(point, from: superview)
                    if documentView.bounds.contains(localInDoc) {
                        return hit
                    }
                }
                return nil
            }
            cursor = current.superview
        }
        return nil
    }

    override func scrollWheel(with event: NSEvent) {
        guard let documentView else {
            super.scrollWheel(with: event)
            return
        }
        let maxX = max(0, documentView.frame.width - contentView.bounds.width)
        guard maxX > 0 else {
            super.scrollWheel(with: event)
            return
        }

        let deltaX = event.scrollingDeltaX
        let deltaY = event.scrollingDeltaY
        let rawDelta = abs(deltaY) > abs(deltaX) ? deltaY : deltaX
        guard rawDelta != 0 else { return }

        let scale: CGFloat = event.hasPreciseScrollingDeltas ? 1.0 : 20.0
        let currentX = contentView.bounds.origin.x
        let nextX = min(max(0, currentX - rawDelta * scale), maxX)
        contentView.scroll(to: NSPoint(x: nextX, y: contentView.bounds.origin.y))
        reflectScrolledClipView(contentView)
    }
}

@MainActor
private final class NonHitTestableImageView: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor
private final class NonHitTestableLabel: NSTextField {
    convenience init(labelText: String) {
        self.init(frame: .zero)
        stringValue = labelText
        isBezeled = false
        isBordered = false
        drawsBackground = false
        isEditable = false
        isSelectable = false
        usesSingleLineMode = true
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private final class AddTabDiffPayload: NSObject {
    let fileURL: URL
    let staged: Bool

    init(fileURL: URL, staged: Bool) {
        self.fileURL = fileURL
        self.staged = staged
    }
}

@MainActor
private final class MainTabPillView: NSControl, NSDraggingSource, HTThemeRefreshable {
    let tabID: UUID
    private let groupID: UUID
    private var tab: MainTabItem
    private var isActive: Bool
    private var isAgent: Bool
    private var statusTooltip: String?
    private var canCloseOthers: Bool
    private var isHovered = false
    private var hoverTrackingArea: NSTrackingArea?
    private var mouseDownLocation: NSPoint?
    private var didStartDrag = false
    private let titleLabel = NonHitTestableLabel(labelText: "")
    private let kindIcon = NonHitTestableImageView()
    private let agentBadge = NonHitTestableLabel(labelText: " Agent ")
    private let closeButton = HTHoverButton(
        symbolName: "xmark",
        lucideName: "x",
        iconSize: 10.5,
        pointSize: 9.5,
        weight: .medium,
        cornerRadius: HTDesignTokens.Radius.xs,
        toolTip: "Close Tab (Cmd+W)"
    )
    private var closeLeadingToTitleConstraint: NSLayoutConstraint?
    private var closeLeadingToAgentConstraint: NSLayoutConstraint?
    private var agentLeadingConstraint: NSLayoutConstraint?
    private var agentCenterYConstraint: NSLayoutConstraint?
    private let onSelect: () -> Void
    private let onClose: () -> Void
    private let onCloseOthers: () -> Void
    private let onSplitTab: (TerminalSplitAxis) -> Void
    private let onOpenInStage: () -> Void

    override var mouseDownCanMoveWindow: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(
        tab: MainTabItem,
        groupID: UUID,
        isActive: Bool,
        isAgent: Bool,
        statusTooltip: String?,
        canCloseOthers: Bool,
        onSelect: @escaping () -> Void,
        onClose: @escaping () -> Void,
        onCloseOthers: @escaping () -> Void,
        onSplitTab: @escaping (TerminalSplitAxis) -> Void,
        onOpenInStage: @escaping () -> Void
    ) {
        self.tabID = tab.id
        self.groupID = groupID
        self.tab = tab
        self.isActive = isActive
        self.isAgent = isAgent
        self.statusTooltip = statusTooltip
        self.canCloseOthers = canCloseOthers
        self.onSelect = onSelect
        self.onClose = onClose
        self.onCloseOthers = onCloseOthers
        self.onSplitTab = onSplitTab
        self.onOpenInStage = onOpenInStage
        super.init(frame: .zero)

        wantsLayer = true
        layer?.cornerRadius = HTDesignTokens.Radius.s
        translatesAutoresizingMaskIntoConstraints = false

        kindIcon.imageScaling = .scaleProportionallyDown
        kindIcon.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.lineBreakMode = .byTruncatingMiddle
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        agentBadge.font = .systemFont(ofSize: 9.5, weight: .semibold)
        agentBadge.wantsLayer = true
        agentBadge.layer?.cornerRadius = 4
        agentBadge.translatesAutoresizingMaskIntoConstraints = false

        closeButton.target = self
        closeButton.action = #selector(closeTapped)
        closeButton.normalTintColor = HTColors.textTertiary
        closeButton.hoverBackgroundColor = HTColors.pillHover

        addSubview(kindIcon)
        addSubview(titleLabel)
        addSubview(agentBadge)
        addSubview(closeButton)

        let closeToTitle = closeButton.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 6)
        let closeToAgent = closeButton.leadingAnchor.constraint(equalTo: agentBadge.trailingAnchor, constant: 6)
        let agentLeading = agentBadge.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 6)
        let agentCenterY = agentBadge.centerYAnchor.constraint(equalTo: centerYAnchor)
        closeLeadingToTitleConstraint = closeToTitle
        closeLeadingToAgentConstraint = closeToAgent
        agentLeadingConstraint = agentLeading
        agentCenterYConstraint = agentCenterY

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: HTDesignTokens.Metrics.tabPillHeight),
            widthAnchor.constraint(lessThanOrEqualToConstant: 240),
            kindIcon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: HTDesignTokens.Spacing.s),
            kindIcon.centerYAnchor.constraint(equalTo: centerYAnchor),
            kindIcon.widthAnchor.constraint(equalToConstant: 13),
            kindIcon.heightAnchor.constraint(equalToConstant: 13),

            titleLabel.leadingAnchor.constraint(equalTo: kindIcon.trailingAnchor, constant: 6),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            closeButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            closeButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            closeButton.widthAnchor.constraint(equalToConstant: 18),
            closeButton.heightAnchor.constraint(equalToConstant: 18),
        ])

        applyState()
    }

    func update(
        tab: MainTabItem,
        isActive: Bool,
        isAgent: Bool,
        statusTooltip: String?,
        canCloseOthers: Bool
    ) {
        self.tab = tab
        self.isActive = isActive
        self.isAgent = isAgent
        self.statusTooltip = statusTooltip
        self.canCloseOthers = canCloseOthers
        applyState()
    }

    func refreshTheme() {
        applyState()
    }

    private func applyState() {
        updateKindIcon()

        let dirtyPrefix = tab.isDirty ? "● " : ""
        let newTitle = "\(dirtyPrefix)\(tab.title)"
        if titleLabel.stringValue != newTitle {
            titleLabel.stringValue = newTitle
        }
        titleLabel.font = .systemFont(ofSize: 12.5, weight: isActive ? .medium : .regular)
        titleLabel.textColor = isActive ? HTColors.textPrimary : HTColors.textSecondary

        if let statusTooltip, !statusTooltip.isEmpty {
            toolTip = "\(tab.title) — \(statusTooltip)"
        } else if let path = tab.fileURL?.path {
            toolTip = path
        } else {
            toolTip = tab.title
        }

        agentBadge.isHidden = !isAgent
        agentBadge.textColor = HTColors.accentBlue
        agentLeadingConstraint?.isActive = isAgent
        agentCenterYConstraint?.isActive = isAgent
        closeLeadingToAgentConstraint?.isActive = isAgent
        closeLeadingToTitleConstraint?.isActive = !isAgent

        closeButton.normalTintColor = HTColors.textTertiary
        closeButton.hoverBackgroundColor = HTColors.pillHover

        applyAppearance(agentBadge: agentBadge)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        menu.autoenablesItems = false

        let splitRightItem = NSMenuItem(
            title: "Split Right with This Tab",
            action: #selector(contextSplitRightTapped),
            keyEquivalent: ""
        )
        splitRightItem.target = self
        menu.addItem(splitRightItem)

        let splitDownItem = NSMenuItem(
            title: "Split Down with This Tab",
            action: #selector(contextSplitDownTapped),
            keyEquivalent: ""
        )
        splitDownItem.target = self
        menu.addItem(splitDownItem)

        switch tab.kind {
        case .file, .diff:
            if tab.fileURL != nil {
                let stageItem = NSMenuItem(
                    title: "Open in Right Stage",
                    action: #selector(contextOpenInStageTapped),
                    keyEquivalent: ""
                )
                stageItem.target = self
                menu.addItem(stageItem)
            }
        case .projectTree:
            let stageItem = NSMenuItem(
                title: "Open in Right Stage",
                action: #selector(contextOpenInStageTapped),
                keyEquivalent: ""
            )
            stageItem.target = self
            menu.addItem(stageItem)
        case .terminal:
            break
        }

        menu.addItem(.separator())

        let closeItem = NSMenuItem(
            title: "Close Tab",
            action: #selector(closeTapped),
            keyEquivalent: ""
        )
        closeItem.target = self
        menu.addItem(closeItem)

        let closeOthersItem = NSMenuItem(
            title: "Close Other Tabs",
            action: #selector(contextCloseOthersTapped),
            keyEquivalent: ""
        )
        closeOthersItem.target = self
        closeOthersItem.isEnabled = canCloseOthers
        menu.addItem(closeOthersItem)

        return menu
    }

    @objc private func contextSplitRightTapped() {
        onSplitTab(.vertical)
    }

    @objc private func contextSplitDownTapped() {
        onSplitTab(.horizontal)
    }

    @objc private func contextOpenInStageTapped() {
        onOpenInStage()
    }

    @objc private func contextCloseOthersTapped() {
        onCloseOthers()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }
        if !closeButton.isHidden && closeButton.frame.insetBy(dx: -4, dy: -4).contains(local) {
            return closeButton
        }
        return self
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea {
            removeTrackingArea(hoverTrackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        applyBackground()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        applyBackground()
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownLocation = convert(event.locationInWindow, from: nil)
        didStartDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard !didStartDrag, let start = mouseDownLocation else { return }
        let current = convert(event.locationInWindow, from: nil)
        guard hypot(current.x - start.x, current.y - start.y) > 4 else { return }

        didStartDrag = true
        let payload = MainTabDragPayload(tabID: tab.id, sourceGroupID: groupID)
        guard let data = try? JSONEncoder().encode(payload) else { return }

        let pasteboardItem = NSPasteboardItem()
        pasteboardItem.setData(data, forType: .hammertimeMainTabDrag)
        if let fileURL = tab.fileURL {
            pasteboardItem.setData(fileURL.standardizedFileURL.dataRepresentation, forType: .fileURL)
        }

        let draggingItem = NSDraggingItem(pasteboardWriter: pasteboardItem)
        let snapshot = makeDragSnapshotImage()
        draggingItem.setDraggingFrame(bounds, contents: snapshot)

        alphaValue = 0.4
        beginDraggingSession(with: [draggingItem], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        let shouldSelect = !didStartDrag && mouseDownLocation != nil
        mouseDownLocation = nil
        didStartDrag = false
        if shouldSelect {
            onSelect()
        }
    }

    func draggingSession(
        _ session: NSDraggingSession,
        sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        context == .withinApplication ? [.move, .copy] : []
    }

    func draggingSession(
        _ session: NSDraggingSession,
        endedAt screenPoint: NSPoint,
        operation: NSDragOperation
    ) {
        alphaValue = 1.0
        mouseDownLocation = nil
        didStartDrag = false
    }

    private func makeDragSnapshotImage() -> NSImage? {
        guard bounds.width > 0, bounds.height > 0,
              let rep = bitmapImageRepForCachingDisplay(in: bounds) else {
            return nil
        }
        cacheDisplay(in: bounds, to: rep)
        let image = NSImage(size: bounds.size)
        image.addRepresentation(rep)
        return image
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateKindIcon()
        applyBackground()
    }

    private func updateKindIcon() {
        let isDark = HammertimeIcons.isDark(for: self)
        switch tab.kind {
        case .projectTree:
            kindIcon.image = HammertimeIcons.catppuccin("_folder", isDark: isDark, size: 14)
                ?? HammertimeIcons.lucide("folder", size: 13, fallbackSymbol: "folder.fill")
            kindIcon.contentTintColor = nil
        case .file:
            if let url = tab.fileURL {
                kindIcon.image = HammertimeIcons.fileIcon(for: url, isDirectory: false, isDark: isDark, size: 14)
            } else {
                kindIcon.image = HammertimeIcons.catppuccin("_file", isDark: isDark, size: 14)
            }
            kindIcon.contentTintColor = nil
        case .diff:
            kindIcon.image = HammertimeIcons.lucide("git-branch", size: 13, fallbackSymbol: "arrow.triangle.branch")
            kindIcon.contentTintColor = HTColors.gitModified
        case .terminal(let session):
            kindIcon.image = HammertimeIcons.lucide("terminal", size: 13, fallbackSymbol: "terminal")
            switch session.activity {
            case .running:
                kindIcon.contentTintColor = HTColors.runningGreen
            case .bell:
                kindIcon.contentTintColor = HTColors.bellAmber
            case .idle:
                kindIcon.contentTintColor = isActive ? HTColors.textPrimary : HTColors.textSecondary
            }
        }
    }

    private func applyAppearance(agentBadge: NSTextField) {
        agentBadge.layer?.backgroundColor = HTColors.accentBlue.withAlphaComponent(0.15).resolvedCGColor(in: self)
        applyBackground()
    }

    private func applyBackground() {
        let bg: NSColor
        if isActive {
            bg = HTColors.tabActive
        } else if isHovered {
            bg = HTColors.tabHover
        } else {
            bg = .clear
        }
        layer?.backgroundColor = bg.resolvedCGColor(in: self)
    }

    @objc private func closeTapped() {
        onClose()
    }
}

@MainActor
private final class MainAIDEBadgeView: NSView, HTThemeRefreshable {
    var onTap: (() -> Void)?
    let hammerView = HTBifrostHammerView(style: .glyph)
    private let label = NSTextField(labelWithString: "AIDE")
    private var hoverTrackingArea: NSTrackingArea?
    private var isHovered = false
    private var isLit = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        layer?.cornerRadius = HTDesignTokens.Radius.s
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1

        label.font = HTTypography.monoBadge
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentHuggingPriority(.required, for: .horizontal)

        addSubview(hammerView)
        addSubview(label)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 22),
            hammerView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 5),
            hammerView.centerYAnchor.constraint(equalTo: centerYAnchor),
            hammerView.widthAnchor.constraint(equalToConstant: 14),
            hammerView.heightAnchor.constraint(equalToConstant: 14),

            label.leadingAnchor.constraint(equalTo: hammerView.trailingAnchor, constant: 4),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        refreshTheme()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setLit(_ lit: Bool) {
        isLit = lit
        applyAppearance()
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea {
            removeTrackingArea(hoverTrackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        applyAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        applyAppearance()
    }

    override func mouseUp(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        if bounds.contains(local) {
            onTap?()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshTheme()
    }

    func refreshTheme() {
        hammerView.refreshTheme()
        applyAppearance()
    }

    private func applyAppearance() {
        if isLit {
            label.textColor = HTColors.textPrimary
            layer?.backgroundColor = HTColors.accent.withAlphaComponent(0.16).resolvedCGColor(in: self)
            layer?.borderColor = HTColors.accent.withAlphaComponent(0.55).resolvedCGColor(in: self)
        } else if isHovered {
            label.textColor = HTColors.textPrimary
            layer?.backgroundColor = HTColors.pillHover.resolvedCGColor(in: self)
            layer?.borderColor = HTColors.accent.withAlphaComponent(0.45).resolvedCGColor(in: self)
        } else {
            label.textColor = HTColors.textSecondary
            layer?.backgroundColor = HTColors.pillFill.resolvedCGColor(in: self)
            layer?.borderColor = HTColors.pillBorder.resolvedCGColor(in: self)
        }
    }
}

@MainActor
private final class MainEmptyStateView: NSView, HTThemeRefreshable {
    var onOpenFolder: (() -> Void)?
    var onNewTerminal: (() -> Void)?
    var onQuickOpen: (() -> Void)?
    var onBifrostTapped: (() -> Void)?
    var onClosePane: (() -> Void)?

    private let hammerHero = HTBifrostHammerView(style: .appIconTile)
    private let titleLabel = NSTextField(labelWithString: "Hammertime")
    private let aideBadge = MainAIDEBadgeView()
    private let splitFlapAnimator = HTSplitFlapAnimator()
    private let actionsRow = NSStackView()
    private let openFolderButton = HTPillButton(
        title: "Open Folder",
        symbolName: "folder",
        lucideName: "folder",
        iconSize: 13,
        symbolPointSize: 12,
        fontSize: 12,
        cornerRadius: HTDesignTokens.Radius.m,
        horizontalPadding: 12,
        verticalPadding: 6,
        toolTip: "Open Workspace Folder (Cmd+O)"
    )
    private let newTerminalButton = HTPillButton(
        title: "New Terminal",
        symbolName: "terminal",
        lucideName: "terminal",
        iconSize: 13,
        symbolPointSize: 12,
        fontSize: 12,
        cornerRadius: HTDesignTokens.Radius.m,
        horizontalPadding: 12,
        verticalPadding: 6,
        toolTip: "New Terminal (Cmd+T)"
    )
    private let quickOpenButton = HTPillButton(
        title: "Quick Open",
        symbolName: "magnifyingglass",
        lucideName: "search",
        iconSize: 13,
        symbolPointSize: 12,
        fontSize: 12,
        cornerRadius: HTDesignTokens.Radius.m,
        horizontalPadding: 12,
        verticalPadding: 6,
        toolTip: "Quick Open (Cmd+Shift+O)"
    )
    private let closePaneButton = HTPillButton(
        title: "Закрыть панель",
        symbolName: "xmark",
        lucideName: "x",
        iconSize: 12,
        symbolPointSize: 11,
        fontSize: 12,
        cornerRadius: HTDesignTokens.Radius.m,
        horizontalPadding: 12,
        verticalPadding: 5,
        toolTip: "Закрыть пустую панель (Cmd+W)"
    )

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false

        hammerHero.toolTip = "Hammertime"
        hammerHero.onTap = { [weak self] in
            self?.onBifrostTapped?()
        }

        titleLabel.font = .systemFont(ofSize: 21, weight: .semibold)
        titleLabel.textColor = HTColors.textPrimary
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        aideBadge.toolTip = "Hammertime AIDE"
        aideBadge.onTap = { [weak self] in
            self?.onBifrostTapped?()
        }

        let titleRow = NSStackView(views: [titleLabel, aideBadge])
        titleRow.orientation = .horizontal
        titleRow.alignment = .centerY
        titleRow.spacing = HTDesignTokens.Spacing.s
        titleRow.translatesAutoresizingMaskIntoConstraints = false

        openFolderButton.target = self
        openFolderButton.action = #selector(openFolderTapped)
        newTerminalButton.target = self
        newTerminalButton.action = #selector(newTerminalTapped)
        quickOpenButton.target = self
        quickOpenButton.action = #selector(quickOpenTapped)
        closePaneButton.target = self
        closePaneButton.action = #selector(closePaneTapped)
        closePaneButton.isHidden = true

        actionsRow.orientation = .horizontal
        actionsRow.alignment = .centerY
        actionsRow.spacing = HTDesignTokens.Spacing.s
        actionsRow.translatesAutoresizingMaskIntoConstraints = false
        actionsRow.addArrangedSubview(openFolderButton)
        actionsRow.addArrangedSubview(newTerminalButton)
        actionsRow.addArrangedSubview(quickOpenButton)

        let rootStack = NSStackView(views: [actionsRow, closePaneButton])
        rootStack.orientation = .vertical
        rootStack.alignment = .centerX
        rootStack.spacing = HTDesignTokens.Spacing.s
        rootStack.translatesAutoresizingMaskIntoConstraints = false

        addSubview(hammerHero)
        addSubview(titleRow)
        addSubview(rootStack)

        NSLayoutConstraint.activate([
            hammerHero.topAnchor.constraint(equalTo: topAnchor),
            hammerHero.centerXAnchor.constraint(equalTo: centerXAnchor),
            hammerHero.widthAnchor.constraint(equalToConstant: 60),
            hammerHero.heightAnchor.constraint(equalToConstant: 60),

            titleRow.topAnchor.constraint(equalTo: hammerHero.bottomAnchor, constant: HTDesignTokens.Spacing.sm),
            titleRow.centerXAnchor.constraint(equalTo: centerXAnchor),
            titleRow.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor),
            titleRow.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),

            rootStack.topAnchor.constraint(equalTo: titleRow.bottomAnchor, constant: HTDesignTokens.Spacing.m),
            rootStack.leadingAnchor.constraint(equalTo: leadingAnchor),
            rootStack.trailingAnchor.constraint(equalTo: trailingAnchor),
            rootStack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        applyAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setCanClosePane(_ canClose: Bool) {
        closePaneButton.isHidden = !canClose
    }

    func updateLayout(forAvailableWidth width: CGFloat) {
        guard width > 0 else { return }
        let isCompact = width < 380
        let desiredOrientation: NSUserInterfaceLayoutOrientation = isCompact ? .vertical : .horizontal
        if actionsRow.orientation != desiredOrientation {
            actionsRow.orientation = desiredOrientation
            actionsRow.alignment = isCompact ? .centerX : .centerY
        }
        aideBadge.isHidden = width < 220
    }

    func playMolotilkaSplitFlap() {
        hammerHero.playSplitFlapNod()
        aideBadge.hammerView.playSplitFlapNod()
        let titleFont = NSFont.systemFont(ofSize: 21, weight: .semibold)
        splitFlapAnimator.run(
            originalText: "Hammertime",
            targetText: "МОЛОТИЛКА",
            font: titleFont,
            baseColor: { HTColors.textPrimary },
            applyAttributed: { [weak self] attributed in
                self?.titleLabel.attributedStringValue = attributed
            },
            onPeakStart: { [weak self] in
                self?.aideBadge.setLit(true)
            },
            onFinish: { [weak self] in
                guard let self else { return }
                self.aideBadge.setLit(false)
                self.titleLabel.stringValue = "Hammertime"
                self.titleLabel.textColor = HTColors.textPrimary
            }
        )
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    func refreshTheme() {
        applyAppearance()
    }

    private func applyAppearance() {
        hammerHero.refreshTheme()
        if !splitFlapAnimator.isAnimating {
            titleLabel.textColor = HTColors.textPrimary
        }
        aideBadge.refreshTheme()
    }

    @objc private func openFolderTapped() {
        onOpenFolder?()
    }

    @objc private func newTerminalTapped() {
        onNewTerminal?()
    }

    @objc private func quickOpenTapped() {
        onQuickOpen?()
    }

    @objc private func closePaneTapped() {
        onClosePane?()
    }
}

@MainActor
private final class MainBackgroundView: NSView, HTThemeRefreshable {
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
private final class MainPaneSplitView: HTSplitView {
    private let initialRatio: CGFloat
    private var didApplyInitialRatio = false

    init(axis: TerminalSplitAxis, initialRatio: Double) {
        self.initialRatio = CGFloat(min(max(initialRatio, 0.1), 0.9))
        super.init(frame: .zero)
        isVertical = (axis == .vertical)
        dividerStyle = .thin
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        guard !didApplyInitialRatio, arrangedSubviews.count == 2 else { return }
        let total = isVertical ? bounds.width : bounds.height
        guard total > 40 else { return }
        didApplyInitialRatio = true
        setPosition(total * initialRatio, ofDividerAt: 0)
    }
}

@MainActor
private final class GroupContainerView: NSView, HTThemeRefreshable {
    var onMouseDown: (() -> Void)?
    var onAppearanceChanged: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        onMouseDown?()
        super.mouseDown(with: event)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChanged?()
    }

    func refreshTheme() {
        onAppearanceChanged?()
    }
}
