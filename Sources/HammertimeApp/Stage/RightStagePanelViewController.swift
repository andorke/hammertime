import AppKit
import HammertimeCore

@MainActor
final class RightStagePanelViewController: NSViewController, HTThemeRefreshable {
    var onToggleWide: (() -> Void)?
    var onClose: (() -> Void)?
    var onSendTextToAgent: ((String) -> Void)?
    var onOpenFileInMainEditor: ((URL) -> Void)?
    var onOpenDiffInMainWindow: ((URL, Bool) -> Void)?
    var onOpenProjectTreeInMainWindow: (() -> Void)?
    var onSendReferenceToTerminal: ((String, UUID) -> Void)?
    var gitChangesProvider: (() -> [(path: String, fileURL: URL, staged: Bool)])?
    var openFilesProvider: (() -> [(title: String, fileURL: URL)])?
    var onRequestLoadDiffInStage: ((URL, Bool) -> Void)?
    var onRequestOpenFileInStage: ((URL) -> Void)?
    var onRequestOpenProjectTreeInStage: (() -> Void)?
    var onReceiveStageDrop: ((StageDropItem) -> Void)?

    // ProjectTree callbacks forwarded when Files tab is hosted inside Stage
    var onOpenInTerminal: ((URL) -> Void)?
    var onWillMutateFileTreePaths: (([URL]) -> Void)?
    var onDidRenameFileTreeItem: ((URL, URL) -> Void)?
    var onDidDeleteFileTreeItems: (([URL]) -> Void)?
    var openTerminalTargetsProvider: (() -> [(tabID: UUID, title: String)])?
    var onSendFileTreeURLsToTerminal: (([URL], UUID) -> Void)?
    var fileTreePluginActionsProvider: ((URL?) -> [PluginAction])?
    var onRunFileTreePluginAction: ((PluginAction, URL?) -> Void)?

    private struct StageDiffPayload {
        let workspaceRootURL: URL?
        let fileURL: URL
        let title: String
        let diff: GitFileDiff?
        let staged: Bool
        let isUntracked: Bool
        let isReadOnly: Bool
        let availableTerminals: [DiffTerminalTarget]
        let preferredTerminalTabID: UUID?
    }

    private let islandView = HTIslandView(surfaceStep: .islandSurface, cornerRadius: HTDesignTokens.Radius.island, showsBorder: true)
    private let dropOverlayView = StageDropOverlayView()

    // Header bar with scrollable closeable tabs + add + wide + hide panel
    private let headerBar = NSView()
    private let tabsScrollView = StageTabBarScrollView()
    private let tabsDocView = NSView()
    private let tabsStack = NSStackView()
    private var tabsScrollPreferredWidthConstraint: NSLayoutConstraint?
    private let addTabButton = HTHoverButton(
        symbolName: "plus",
        lucideName: "plus",
        iconSize: 12,
        pointSize: 12,
        weight: .medium,
        cornerRadius: 5,
        toolTip: "Открыть вкладку в Stage"
    )
    private let wideButton = HTHoverButton(
        symbolName: "arrow.left.and.right",
        iconSize: 12,
        pointSize: 12,
        cornerRadius: 5,
        toolTip: "Широкий режим Stage"
    )
    private let closeButton = HTHoverButton(
        symbolName: "xmark",
        iconSize: 11,
        pointSize: 11,
        cornerRadius: 5,
        toolTip: "Скрыть панель Stage (⌘E)"
    )
    private let headerDivider = HTHairlineView(orientation: .horizontal)

    private let contentContainer = NSView()

    // Empty state (when all Stage tabs are closed)
    private let emptyStateContainer = NSView()
    private let emptyStateStack = NSStackView()
    private let emptyDiffLabel = NSTextField(
        wrappingLabelWithString: "Панель Stage — файлы, diff, дерево Files и веб-превью рядом с терминалами.\n\n• Перетащите сюда вкладку (включая Files), файл, Git-изменение или URL\n• Закрывайте ненужные вкладки кнопкой × или через контекстное меню\n• Нажмите + в шапке или используйте ⌘⌥E"
    )
    private let emptyButtonsStack = NSStackView()
    private let emptyPickButton = HTActionButton(title: "Файл или diff", role: .primary, symbolName: "doc.text.magnifyingglass")
    private let emptyFilesButton = HTPillButton(
        title: "Files",
        symbolName: "folder",
        lucideName: "folder",
        iconSize: 12,
        symbolPointSize: 11.5,
        fontSize: 12,
        cornerRadius: HTDesignTokens.Radius.m,
        horizontalPadding: 10,
        verticalPadding: 5,
        toolTip: "Открыть дерево файлов в Stage"
    )
    private let emptyPreviewButton = HTPillButton(
        title: "Веб-превью",
        symbolName: "globe",
        lucideName: "globe",
        iconSize: 12,
        symbolPointSize: 11.5,
        fontSize: 12,
        cornerRadius: HTDesignTokens.Radius.m,
        horizontalPadding: 10,
        verticalPadding: 5,
        toolTip: "Открыть веб-превью в Stage"
    )

    // Diff & Source host
    private let diffSourceContainer = NSView()
    private let diffSubHeader = NSView()
    private let fileTitleLabel = NSTextField(labelWithString: "")
    private let subModeSwitcher = HTSegmentedPillView(
        items: [
            .init(id: StageTabSubMode.diff.rawValue, title: "Diff"),
            .init(id: StageTabSubMode.source.rawValue, title: "Source"),
        ],
        selectedID: StageTabSubMode.diff.rawValue
    )
    private let openMainButton = HTHoverButton(
        symbolName: "arrow.up.right.square",
        iconSize: 12,
        pointSize: 12,
        cornerRadius: 4,
        toolTip: "Открыть в основном редакторе"
    )
    private let subDivider = HTHairlineView(orientation: .horizontal)
    private let diffSourceBody = NSView()
    private let diffView = DiffContentView()
    private var sourceEditorController: EditorDocumentViewController?
    private var mountedSourceFileURL: URL?

    // Lazy ProjectTree (Files) host
    private var projectTreeController: ProjectTreeViewController?
    private var lastTreeGitStatus: GitRepositoryStatus?
    private var lastTreeAgentTouchedURLs: [URL] = []
    private var lastTreeWorkspaceName: String?

    // Lazy WKWebView Preview (0 MB until a .preview tab is open!)
    private var webPreviewController: StageWebPreviewViewController?
    private var webPreviewWorkspaceID: UUID?
    private var loadedPreviewTabID: UUID?

    private let stageDiffTabID = UUID()
    private var stripState = StageTabStripState()
    private var diffPayloadsByTabID: [UUID: StageDiffPayload] = [:]
    private var pillViewsByTabID: [UUID: StageTabPillView] = [:]

    private var currentWorkspaceRootURL: URL?
    private var currentWorkspaceID: UUID?
    private var currentConfig: HammertimeConfig = HammertimeConfig()
    private var currentTheme: HammertimeTheme = .system
    private var currentPalette: HammertimeColorPalette?

    override func loadView() {
        let root = StageDropReceiverView(frame: NSRect(x: 0, y: 0, width: 460, height: 700))
        root.currentDirectoryProvider = { [weak self] in
            self?.currentWorkspaceRootURL
        }
        root.onDragHoverChanged = { [weak self] item in
            self?.updateDropOverlay(for: item)
        }
        root.onDropItem = { [weak self] item in
            self?.onReceiveStageDrop?(item)
        }
        view = root

        view.addSubview(islandView)
        view.addSubview(dropOverlayView)

        setupHeaderBar()
        setupEmptyStateHost()
        setupDiffSourceHost()

        islandView.addSubview(headerBar)
        islandView.addSubview(headerDivider)
        islandView.addSubview(contentContainer)

        NSLayoutConstraint.activate([
            islandView.topAnchor.constraint(equalTo: view.topAnchor),
            islandView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 4),
            islandView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            islandView.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -4),

            dropOverlayView.topAnchor.constraint(equalTo: islandView.topAnchor),
            dropOverlayView.leadingAnchor.constraint(equalTo: islandView.leadingAnchor),
            dropOverlayView.trailingAnchor.constraint(equalTo: islandView.trailingAnchor),
            dropOverlayView.bottomAnchor.constraint(equalTo: islandView.bottomAnchor),

            headerBar.topAnchor.constraint(equalTo: islandView.topAnchor),
            headerBar.leadingAnchor.constraint(equalTo: islandView.leadingAnchor),
            headerBar.trailingAnchor.constraint(equalTo: islandView.trailingAnchor),
            headerBar.heightAnchor.constraint(equalToConstant: 36),

            headerDivider.topAnchor.constraint(equalTo: headerBar.bottomAnchor),
            headerDivider.leadingAnchor.constraint(equalTo: islandView.leadingAnchor),
            headerDivider.trailingAnchor.constraint(equalTo: islandView.trailingAnchor),

            contentContainer.topAnchor.constraint(equalTo: headerDivider.bottomAnchor),
            contentContainer.leadingAnchor.constraint(equalTo: islandView.leadingAnchor),
            contentContainer.trailingAnchor.constraint(equalTo: islandView.trailingAnchor),
            contentContainer.bottomAnchor.constraint(equalTo: islandView.bottomAnchor),
        ])

        renderActiveState()
        refreshTheme()
    }

    private func setupHeaderBar() {
        headerBar.translatesAutoresizingMaskIntoConstraints = false
        headerBar.wantsLayer = true
        headerDivider.translatesAutoresizingMaskIntoConstraints = false
        contentContainer.translatesAutoresizingMaskIntoConstraints = false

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
        tabsStack.spacing = 4
        tabsStack.translatesAutoresizingMaskIntoConstraints = false

        tabsDocView.translatesAutoresizingMaskIntoConstraints = false
        tabsDocView.addSubview(tabsStack)
        tabsScrollView.documentView = tabsDocView

        addTabButton.target = self
        addTabButton.action = #selector(pickSourceTapped(_:))
        addTabButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        wideButton.target = self
        wideButton.action = #selector(wideTapped)
        wideButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        closeButton.target = self
        closeButton.action = #selector(closeTapped)
        closeButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        headerBar.addSubview(tabsScrollView)
        headerBar.addSubview(addTabButton)
        headerBar.addSubview(wideButton)
        headerBar.addSubview(closeButton)

        let preferredWidth = tabsScrollView.widthAnchor.constraint(equalToConstant: 0)
        preferredWidth.priority = .defaultLow
        tabsScrollPreferredWidthConstraint = preferredWidth

        let clipView = tabsScrollView.contentView
        NSLayoutConstraint.activate([
            tabsDocView.topAnchor.constraint(equalTo: clipView.topAnchor),
            tabsDocView.bottomAnchor.constraint(equalTo: clipView.bottomAnchor),
            tabsDocView.leadingAnchor.constraint(equalTo: clipView.leadingAnchor),
            tabsDocView.heightAnchor.constraint(equalToConstant: 36),

            tabsStack.topAnchor.constraint(equalTo: tabsDocView.topAnchor),
            tabsStack.bottomAnchor.constraint(equalTo: tabsDocView.bottomAnchor),
            tabsStack.leadingAnchor.constraint(equalTo: tabsDocView.leadingAnchor),
            tabsStack.trailingAnchor.constraint(equalTo: tabsDocView.trailingAnchor),

            tabsScrollView.leadingAnchor.constraint(equalTo: headerBar.leadingAnchor, constant: 8),
            tabsScrollView.topAnchor.constraint(equalTo: headerBar.topAnchor),
            tabsScrollView.bottomAnchor.constraint(equalTo: headerBar.bottomAnchor),
            preferredWidth,

            addTabButton.leadingAnchor.constraint(equalTo: tabsScrollView.trailingAnchor, constant: 4),
            addTabButton.trailingAnchor.constraint(lessThanOrEqualTo: wideButton.leadingAnchor, constant: -6),
            addTabButton.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            addTabButton.widthAnchor.constraint(equalToConstant: 24),
            addTabButton.heightAnchor.constraint(equalToConstant: 24),

            closeButton.trailingAnchor.constraint(equalTo: headerBar.trailingAnchor, constant: -8),
            closeButton.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 24),
            closeButton.heightAnchor.constraint(equalToConstant: 24),

            wideButton.trailingAnchor.constraint(equalTo: closeButton.leadingAnchor, constant: -4),
            wideButton.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            wideButton.widthAnchor.constraint(equalToConstant: 24),
            wideButton.heightAnchor.constraint(equalToConstant: 24),
        ])
    }

    private func setupEmptyStateHost() {
        emptyStateContainer.translatesAutoresizingMaskIntoConstraints = false

        emptyDiffLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyDiffLabel.font = HTTypography.caption
        emptyDiffLabel.alignment = .left
        emptyDiffLabel.maximumNumberOfLines = 10

        emptyPickButton.target = self
        emptyPickButton.action = #selector(pickSourceTapped(_:))

        emptyFilesButton.target = self
        emptyFilesButton.action = #selector(openFilesEmptyTapped)

        emptyPreviewButton.target = self
        emptyPreviewButton.action = #selector(openWebPreviewMenuTapped)

        emptyButtonsStack.orientation = .horizontal
        emptyButtonsStack.alignment = .centerY
        emptyButtonsStack.spacing = 8
        emptyButtonsStack.translatesAutoresizingMaskIntoConstraints = false
        emptyButtonsStack.addArrangedSubview(emptyPickButton)
        emptyButtonsStack.addArrangedSubview(emptyFilesButton)
        emptyButtonsStack.addArrangedSubview(emptyPreviewButton)

        emptyStateStack.orientation = .vertical
        emptyStateStack.alignment = .centerX
        emptyStateStack.spacing = 14
        emptyStateStack.translatesAutoresizingMaskIntoConstraints = false
        emptyStateStack.addArrangedSubview(emptyDiffLabel)
        emptyStateStack.addArrangedSubview(emptyButtonsStack)

        emptyStateContainer.addSubview(emptyStateStack)
        contentContainer.addSubview(emptyStateContainer)

        NSLayoutConstraint.activate([
            emptyStateContainer.topAnchor.constraint(equalTo: contentContainer.topAnchor),
            emptyStateContainer.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
            emptyStateContainer.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
            emptyStateContainer.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor),

            emptyStateStack.centerXAnchor.constraint(equalTo: emptyStateContainer.centerXAnchor),
            emptyStateStack.centerYAnchor.constraint(equalTo: emptyStateContainer.centerYAnchor),
            emptyStateStack.leadingAnchor.constraint(greaterThanOrEqualTo: emptyStateContainer.leadingAnchor, constant: 20),
            emptyStateStack.trailingAnchor.constraint(lessThanOrEqualTo: emptyStateContainer.trailingAnchor, constant: -20),
            emptyDiffLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 360),
        ])
    }

    private func setupDiffSourceHost() {
        diffSourceContainer.translatesAutoresizingMaskIntoConstraints = false
        diffSubHeader.translatesAutoresizingMaskIntoConstraints = false
        diffSubHeader.wantsLayer = true
        subDivider.translatesAutoresizingMaskIntoConstraints = false
        diffSourceBody.translatesAutoresizingMaskIntoConstraints = false

        fileTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        fileTitleLabel.font = HTTypography.bodyMedium
        fileTitleLabel.lineBreakMode = .byTruncatingMiddle
        fileTitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        subModeSwitcher.onSelect = { [weak self] raw in
            guard let self,
                  let mode = StageTabSubMode(rawValue: raw),
                  let activeID = self.stripState.activeTabID else { return }
            self.switchActiveDiffSourceSubMode(mode, tabID: activeID)
        }

        openMainButton.target = self
        openMainButton.action = #selector(openMainEditorTapped)
        openMainButton.isHidden = true

        diffSubHeader.addSubview(fileTitleLabel)
        diffSubHeader.addSubview(subModeSwitcher)
        diffSubHeader.addSubview(openMainButton)

        diffView.translatesAutoresizingMaskIntoConstraints = false
        diffView.isHidden = true
        diffView.onOpenFileAtLine = { [weak self] url, _ in
            self?.onOpenFileInMainEditor?(url)
        }
        diffView.onSendReferenceToTerminal = { [weak self] ref, tabID in
            self?.onSendReferenceToTerminal?(ref, tabID)
        }

        diffSourceBody.addSubview(diffView)

        diffSourceContainer.addSubview(diffSubHeader)
        diffSourceContainer.addSubview(subDivider)
        diffSourceContainer.addSubview(diffSourceBody)

        contentContainer.addSubview(diffSourceContainer)

        NSLayoutConstraint.activate([
            diffSourceContainer.topAnchor.constraint(equalTo: contentContainer.topAnchor),
            diffSourceContainer.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
            diffSourceContainer.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
            diffSourceContainer.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor),

            diffSubHeader.topAnchor.constraint(equalTo: diffSourceContainer.topAnchor),
            diffSubHeader.leadingAnchor.constraint(equalTo: diffSourceContainer.leadingAnchor),
            diffSubHeader.trailingAnchor.constraint(equalTo: diffSourceContainer.trailingAnchor),
            diffSubHeader.heightAnchor.constraint(equalToConstant: 30),

            fileTitleLabel.leadingAnchor.constraint(equalTo: diffSubHeader.leadingAnchor, constant: 10),
            fileTitleLabel.centerYAnchor.constraint(equalTo: diffSubHeader.centerYAnchor),

            openMainButton.trailingAnchor.constraint(equalTo: diffSubHeader.trailingAnchor, constant: -8),
            openMainButton.centerYAnchor.constraint(equalTo: diffSubHeader.centerYAnchor),
            openMainButton.widthAnchor.constraint(equalToConstant: 22),
            openMainButton.heightAnchor.constraint(equalToConstant: 22),

            subModeSwitcher.trailingAnchor.constraint(equalTo: openMainButton.leadingAnchor, constant: -6),
            subModeSwitcher.centerYAnchor.constraint(equalTo: diffSubHeader.centerYAnchor),

            fileTitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: subModeSwitcher.leadingAnchor, constant: -8),

            subDivider.topAnchor.constraint(equalTo: diffSubHeader.bottomAnchor),
            subDivider.leadingAnchor.constraint(equalTo: diffSourceContainer.leadingAnchor),
            subDivider.trailingAnchor.constraint(equalTo: diffSourceContainer.trailingAnchor),

            diffSourceBody.topAnchor.constraint(equalTo: subDivider.bottomAnchor),
            diffSourceBody.leadingAnchor.constraint(equalTo: diffSourceContainer.leadingAnchor),
            diffSourceBody.trailingAnchor.constraint(equalTo: diffSourceContainer.trailingAnchor),
            diffSourceBody.bottomAnchor.constraint(equalTo: diffSourceContainer.bottomAnchor),

            diffView.topAnchor.constraint(equalTo: diffSourceBody.topAnchor),
            diffView.leadingAnchor.constraint(equalTo: diffSourceBody.leadingAnchor),
            diffView.trailingAnchor.constraint(equalTo: diffSourceBody.trailingAnchor),
            diffView.bottomAnchor.constraint(equalTo: diffSourceBody.bottomAnchor),
        ])
    }

    // MARK: - Public API

    func setWideState(_ isWide: Bool) {
        wideButton.isActiveState = isWide
    }

    func updateContext(workspaceID: UUID?, workspaceRootURL: URL?, config: HammertimeConfig) {
        self.currentWorkspaceID = workspaceID
        self.currentWorkspaceRootURL = workspaceRootURL
        self.currentConfig = config
        sourceEditorController?.applyConfig(config)
    }

    func updateProjectTreeState(
        rootURL: URL?,
        gitStatus: GitRepositoryStatus?,
        agentTouchedURLs: [URL],
        workspaceName: String?,
        forceTreeReload: Bool = false
    ) {
        lastTreeGitStatus = gitStatus
        lastTreeAgentTouchedURLs = agentTouchedURLs
        lastTreeWorkspaceName = workspaceName
        guard let tree = projectTreeController else { return }
        let activeTreeRoot: URL?
        if case .projectTree(_, let tabRoot) = stripState.activeTab?.kind {
            activeTreeRoot = tabRoot
        } else {
            activeTreeRoot = rootURL ?? currentWorkspaceRootURL
        }
        tree.update(
            rootURL: activeTreeRoot,
            gitStatus: gitStatus,
            agentTouchedURLs: agentTouchedURLs,
            ignoredNames: Set(currentConfig.ignoredDirectories),
            forceTreeReload: forceTreeReload,
            workspaceName: workspaceName,
            branchName: gitStatus?.branch.head,
            showWorkspacePill: false
        )
    }

    func refreshProjectTree() {
        projectTreeController?.refreshTree()
    }

    func showProjectTree(
        workspaceID: UUID?,
        rootURL: URL,
        gitStatus: GitRepositoryStatus?,
        agentTouchedURLs: [URL],
        workspaceName: String?
    ) {
        loadViewIfNeeded()
        currentWorkspaceID = workspaceID
        currentWorkspaceRootURL = rootURL
        lastTreeGitStatus = gitStatus
        lastTreeAgentTouchedURLs = agentTouchedURLs
        lastTreeWorkspaceName = workspaceName

        _ = stripState.openOrUpdate(
            title: "Files",
            kind: .projectTree(workspaceID: workspaceID, rootURL: rootURL.standardizedFileURL)
        )
        renderActiveState()
    }

    func showDiff(
        workspaceRootURL: URL?,
        fileURL: URL,
        title: String,
        diff: GitFileDiff?,
        staged: Bool = false,
        isUntracked: Bool = false,
        isReadOnly: Bool = true,
        availableTerminals: [DiffTerminalTarget] = [],
        preferredTerminalTabID: UUID? = nil
    ) {
        loadViewIfNeeded()
        currentWorkspaceRootURL = workspaceRootURL

        let entry = stripState.openOrUpdate(
            title: title,
            kind: .diffSource(
                fileURL: fileURL.standardizedFileURL,
                staged: staged,
                isUntracked: isUntracked,
                isReadOnly: isReadOnly,
                subMode: .diff
            )
        )
        diffPayloadsByTabID[entry.id] = StageDiffPayload(
            workspaceRootURL: workspaceRootURL,
            fileURL: fileURL.standardizedFileURL,
            title: title,
            diff: diff,
            staged: staged,
            isUntracked: isUntracked,
            isReadOnly: isReadOnly,
            availableTerminals: availableTerminals,
            preferredTerminalTabID: preferredTerminalTabID
        )
        renderActiveState()
    }

    func showSource(fileURL: URL, workspaceRootURL: URL?) {
        loadViewIfNeeded()
        currentWorkspaceRootURL = workspaceRootURL
        let normalized = fileURL.standardizedFileURL

        _ = stripState.openOrUpdate(
            title: normalized.lastPathComponent,
            kind: .diffSource(
                fileURL: normalized,
                staged: false,
                isUntracked: false,
                isReadOnly: true,
                subMode: .source
            )
        )
        renderActiveState()
    }

    func openTarget(
        _ target: StageTarget,
        requestedTab: StageTabKind,
        workspaceID: UUID?,
        workspaceRootURL: URL?,
        diff: GitFileDiff? = nil
    ) {
        loadViewIfNeeded()
        self.currentWorkspaceID = workspaceID
        self.currentWorkspaceRootURL = workspaceRootURL
        let resolvedTab = StageTargetValidator.resolveTab(for: target, requested: requestedTab)

        switch resolvedTab {
        case .preview, .web, .auto:
            openPreviewTab(target: target, workspaceRootURL: workspaceRootURL, focusURLBar: false)

        case .diff:
            if case .localFile(let fileURL) = target {
                showDiff(
                    workspaceRootURL: workspaceRootURL,
                    fileURL: fileURL,
                    title: fileURL.lastPathComponent,
                    diff: diff,
                    isReadOnly: true
                )
            } else {
                openPreviewTab(target: target, workspaceRootURL: workspaceRootURL, focusURLBar: false)
            }

        case .source:
            if case .localFile(let fileURL) = target {
                showSource(fileURL: fileURL, workspaceRootURL: workspaceRootURL)
            } else {
                openPreviewTab(target: target, workspaceRootURL: workspaceRootURL, focusURLBar: false)
            }
        }
    }

    // MARK: - Tab Management & Rendering

    private func openPreviewTab(target: StageTarget, workspaceRootURL: URL?, focusURLBar: Bool) {
        let title = previewTabTitle(for: target)
        let entry = stripState.openOrUpdate(title: title, kind: .preview(target: target))
        loadedPreviewTabID = nil // Force reload if re-invoked explicitly
        renderActiveState()
        if focusURLBar {
            webPreviewController?.focusURLField()
        }
        _ = entry
    }

    private func previewTabTitle(for target: StageTarget) -> String {
        switch target {
        case .webURL(let url):
            if let host = url.host, !host.isEmpty {
                if let port = url.port {
                    return "\(host):\(port)"
                }
                return host
            }
            return "Preview"
        case .localFile(let url):
            return url.lastPathComponent
        }
    }

    private func selectStageTab(id: UUID) {
        guard stripState.select(id: id) else { return }
        renderActiveState()
    }

    private func closeStageTab(id: UUID) {
        guard stripState.close(id: id) else { return }
        diffPayloadsByTabID.removeValue(forKey: id)
        if loadedPreviewTabID == id {
            loadedPreviewTabID = nil
        }
        cleanupUnusedHosts()
        renderActiveState()
    }

    private func closeOtherStageTabs(keeping id: UUID) {
        stripState.closeOthers(keeping: id)
        let validIDs = Set(stripState.tabs.map(\.id))
        diffPayloadsByTabID = diffPayloadsByTabID.filter { validIDs.contains($0.key) }
        if let loaded = loadedPreviewTabID, !validIDs.contains(loaded) {
            loadedPreviewTabID = nil
        }
        cleanupUnusedHosts()
        renderActiveState()
    }

    private func closeAllStageTabs() {
        stripState.closeAll()
        diffPayloadsByTabID.removeAll()
        loadedPreviewTabID = nil
        cleanupUnusedHosts()
        renderActiveState()
    }

    private func openStageTabInMainWindow(id: UUID) {
        guard let entry = stripState.tabs.first(where: { $0.id == id }) else { return }
        switch entry.kind {
        case .diffSource(let fileURL, let staged, _, _, let subMode):
            if subMode == .diff, let onOpenDiffInMainWindow {
                onOpenDiffInMainWindow(fileURL, staged)
            } else {
                onOpenFileInMainEditor?(fileURL)
            }
        case .projectTree:
            onOpenProjectTreeInMainWindow?()
        case .preview(.localFile(let url)):
            onOpenFileInMainEditor?(url)
        case .preview(.webURL(let url)):
            NSWorkspace.shared.open(url)
        }
    }

    private func switchActiveDiffSourceSubMode(_ mode: StageTabSubMode, tabID: UUID) {
        guard stripState.setSubMode(mode, forTabID: tabID) else { return }
        if mode == .diff,
           diffPayloadsByTabID[tabID] == nil,
           let entry = stripState.activeTab,
           case .diffSource(let fileURL, let staged, _, _, _) = entry.kind {
            onRequestLoadDiffInStage?(fileURL, staged)
        }
        renderActiveState()
    }

    private func cleanupUnusedHosts() {
        if !stripState.hasPreviewTab, let preview = webPreviewController {
            preview.view.removeFromSuperview()
            preview.removeFromParent()
            webPreviewController = nil
            webPreviewWorkspaceID = nil
            loadedPreviewTabID = nil
        }
        let hasProjectTree = stripState.tabs.contains {
            if case .projectTree = $0.kind { return true }
            return false
        }
        if !hasProjectTree, let tree = projectTreeController {
            tree.view.removeFromSuperview()
            tree.removeFromParent()
            projectTreeController = nil
        }
        let hasDiffSource = stripState.tabs.contains {
            if case .diffSource = $0.kind { return true }
            return false
        }
        if !hasDiffSource, let editor = sourceEditorController {
            editor.view.removeFromSuperview()
            editor.removeFromParent()
            sourceEditorController = nil
            mountedSourceFileURL = nil
        }
    }

    private func renderActiveState() {
        rebuildTabStrip()

        guard let active = stripState.activeTab else {
            emptyStateContainer.isHidden = false
            diffSourceContainer.isHidden = true
            projectTreeController?.view.isHidden = true
            webPreviewController?.view.isHidden = true
            return
        }

        emptyStateContainer.isHidden = true

        switch active.kind {
        case .diffSource(let fileURL, let staged, let isUntracked, let isReadOnly, let subMode):
            diffSourceContainer.isHidden = false
            projectTreeController?.view.isHidden = true
            webPreviewController?.view.isHidden = true

            fileTitleLabel.stringValue = displayPathTitle(for: fileURL, fallback: active.title)
            openMainButton.isHidden = !FileManager.default.fileExists(atPath: fileURL.path)
            subModeSwitcher.select(id: subMode.rawValue, notify: false)

            switch subMode {
            case .diff:
                sourceEditorController?.view.isHidden = true
                diffView.isHidden = false
                if let payload = diffPayloadsByTabID[active.id] {
                    diffView.update(
                        tabID: stageDiffTabID,
                        workspaceRootURL: payload.workspaceRootURL,
                        fileURL: payload.fileURL,
                        fileName: payload.title,
                        diff: payload.diff,
                        staged: payload.staged,
                        isUntracked: payload.isUntracked,
                        isReadOnly: payload.isReadOnly,
                        fileReviewComments: [],
                        totalWorkspaceReviewCommentCount: 0,
                        availableTerminals: payload.availableTerminals,
                        preferredTerminalTabID: payload.preferredTerminalTabID
                    )
                } else {
                    diffView.update(
                        tabID: stageDiffTabID,
                        workspaceRootURL: currentWorkspaceRootURL,
                        fileURL: fileURL,
                        fileName: active.title,
                        diff: nil,
                        staged: staged,
                        isUntracked: isUntracked,
                        isReadOnly: isReadOnly,
                        fileReviewComments: [],
                        totalWorkspaceReviewCommentCount: 0,
                        availableTerminals: [],
                        preferredTerminalTabID: nil
                    )
                }

            case .source:
                diffView.isHidden = true
                mountSourceEditorIfNeeded(for: fileURL)
                sourceEditorController?.view.isHidden = false
            }

        case .projectTree(_, let rootURL):
            diffSourceContainer.isHidden = true
            webPreviewController?.view.isHidden = true
            let tree = ensureProjectTreeController()
            tree.update(
                rootURL: rootURL,
                gitStatus: lastTreeGitStatus,
                agentTouchedURLs: lastTreeAgentTouchedURLs,
                ignoredNames: Set(currentConfig.ignoredDirectories),
                forceTreeReload: false,
                workspaceName: lastTreeWorkspaceName ?? rootURL.lastPathComponent,
                branchName: lastTreeGitStatus?.branch.head,
                showWorkspacePill: false
            )
            tree.view.isHidden = false

        case .preview(let target):
            diffSourceContainer.isHidden = true
            projectTreeController?.view.isHidden = true
            let preview = ensureWebPreviewController()
            preview.view.isHidden = false
            if loadedPreviewTabID != active.id {
                loadedPreviewTabID = active.id
                preview.load(target: target, workspaceRootURL: currentWorkspaceRootURL)
            }
        }
    }

    private func displayPathTitle(for fileURL: URL, fallback: String) -> String {
        if let root = currentWorkspaceRootURL {
            let rootPath = root.standardizedFileURL.path
            let filePath = fileURL.standardizedFileURL.path
            let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
            if filePath.hasPrefix(prefix) {
                return String(filePath.dropFirst(prefix.count))
            }
        }
        return fallback
    }

    private func rebuildTabStrip() {
        let tabs = stripState.tabs
        let activeID = stripState.activeTabID
        let validIDs = Set(tabs.map(\.id))

        for (id, pill) in pillViewsByTabID where !validIDs.contains(id) {
            tabsStack.removeArrangedSubview(pill)
            pill.removeFromSuperview()
            pillViewsByTabID.removeValue(forKey: id)
        }

        for (index, entry) in tabs.enumerated() {
            let isActive = entry.id == activeID
            let canCloseOthers = tabs.count > 1

            let pill: StageTabPillView
            if let existing = pillViewsByTabID[entry.id] {
                existing.update(entry: entry, isActive: isActive, canCloseOthers: canCloseOthers)
                pill = existing
            } else {
                let created = StageTabPillView(
                    entry: entry,
                    isActive: isActive,
                    canCloseOthers: canCloseOthers,
                    onSelect: { [weak self] in
                        self?.selectStageTab(id: entry.id)
                    },
                    onClose: { [weak self] in
                        self?.closeStageTab(id: entry.id)
                    },
                    onCloseOthers: { [weak self] in
                        self?.closeOtherStageTabs(keeping: entry.id)
                    },
                    onCloseAll: { [weak self] in
                        self?.closeAllStageTabs()
                    },
                    onOpenInMainWindow: { [weak self] in
                        self?.openStageTabInMainWindow(id: entry.id)
                    }
                )
                pillViewsByTabID[entry.id] = created
                pill = created
            }

            let arranged = tabsStack.arrangedSubviews
            if index >= arranged.count || arranged[index] !== pill {
                if pill.superview === tabsStack {
                    tabsStack.removeArrangedSubview(pill)
                    pill.removeFromSuperview()
                }
                tabsStack.insertArrangedSubview(pill, at: min(index, tabsStack.arrangedSubviews.count))
            }
        }

        tabsDocView.layoutSubtreeIfNeeded()
        let desiredWidth = tabs.isEmpty ? 0 : tabsDocView.fittingSize.width
        tabsScrollPreferredWidthConstraint?.constant = desiredWidth
        headerBar.layoutSubtreeIfNeeded()

        if let activeID, let pill = pillViewsByTabID[activeID] {
            let pillFrame = tabsDocView.convert(pill.bounds, from: pill)
            let visibleRect = tabsScrollView.contentView.bounds
            let maxX = max(0, tabsDocView.frame.width - visibleRect.width)
            if maxX > 0 {
                var targetX = visibleRect.origin.x
                if pillFrame.minX - 8 < visibleRect.minX {
                    targetX = max(0, pillFrame.minX - 8)
                } else if pillFrame.maxX + 8 > visibleRect.maxX {
                    targetX = min(maxX, pillFrame.maxX + 8 - visibleRect.width)
                }
                if abs(targetX - visibleRect.origin.x) > 0.5 {
                    tabsScrollView.contentView.scroll(to: NSPoint(x: targetX, y: 0))
                    tabsScrollView.reflectScrolledClipView(tabsScrollView.contentView)
                }
            }
        }
    }

    private func mountSourceEditorIfNeeded(for fileURL: URL) {
        let normalized = fileURL.standardizedFileURL
        if let existing = sourceEditorController, mountedSourceFileURL == normalized {
            existing.applyConfig(currentConfig)
            return
        }
        if let existing = sourceEditorController {
            existing.view.removeFromSuperview()
            existing.removeFromParent()
            sourceEditorController = nil
        }

        let tab = MainTabItem(fileURL: normalized, kind: .file())
        let editor = EditorDocumentViewController(tabID: tab.id, fileURL: normalized)
        editor.applyConfig(currentConfig)
        editor.refreshTheme(theme: currentTheme, palette: currentPalette)
        addChild(editor)
        let editorView = editor.view
        editor.disableDragDropInterception()
        editorView.translatesAutoresizingMaskIntoConstraints = false
        diffSourceBody.addSubview(editorView)
        NSLayoutConstraint.activate([
            editorView.topAnchor.constraint(equalTo: diffSourceBody.topAnchor),
            editorView.leadingAnchor.constraint(equalTo: diffSourceBody.leadingAnchor),
            editorView.trailingAnchor.constraint(equalTo: diffSourceBody.trailingAnchor),
            editorView.bottomAnchor.constraint(equalTo: diffSourceBody.bottomAnchor),
        ])
        editor.configure(
            tab: tab,
            workspaceName: currentWorkspaceRootURL?.lastPathComponent,
            branchName: nil,
            showWorkspacePill: false
        ) {
            try? String(contentsOf: normalized, encoding: .utf8)
        }
        sourceEditorController = editor
        mountedSourceFileURL = normalized
    }

    private func ensureProjectTreeController() -> ProjectTreeViewController {
        if let existing = projectTreeController {
            return existing
        }
        let tree = ProjectTreeViewController()
        tree.onOpenFile = { [weak self] url in
            self?.onOpenFileInMainEditor?(url)
        }
        tree.onOpenInStage = { [weak self] url in
            self?.onRequestOpenFileInStage?(url)
        }
        tree.onOpenInTerminal = { [weak self] dirURL in
            self?.onOpenInTerminal?(dirURL)
        }
        tree.onWillMutatePaths = { [weak self] urls in
            self?.onWillMutateFileTreePaths?(urls)
        }
        tree.onDidRenameItem = { [weak self] oldURL, newURL in
            self?.onDidRenameFileTreeItem?(oldURL, newURL)
        }
        tree.onDidDeleteItems = { [weak self] urls in
            self?.onDidDeleteFileTreeItems?(urls)
        }
        tree.openTerminalTargetsProvider = { [weak self] in
            self?.openTerminalTargetsProvider?() ?? []
        }
        tree.onSendURLsToTerminal = { [weak self] urls, terminalTabID in
            self?.onSendFileTreeURLsToTerminal?(urls, terminalTabID)
        }
        tree.pluginActionsProvider = { [weak self] targetURL in
            self?.fileTreePluginActionsProvider?(targetURL) ?? []
        }
        tree.onRunPluginAction = { [weak self] action, targetURL in
            self?.onRunFileTreePluginAction?(action, targetURL)
        }
        addChild(tree)
        let treeView = tree.view
        treeView.translatesAutoresizingMaskIntoConstraints = false
        contentContainer.addSubview(treeView)
        NSLayoutConstraint.activate([
            treeView.topAnchor.constraint(equalTo: contentContainer.topAnchor),
            treeView.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
            treeView.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
            treeView.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor),
        ])
        projectTreeController = tree
        return tree
    }

    private func ensureWebPreviewController() -> StageWebPreviewViewController {
        if let existing = webPreviewController, webPreviewWorkspaceID == currentWorkspaceID {
            return existing
        }
        if let existing = webPreviewController {
            existing.view.removeFromSuperview()
            existing.removeFromParent()
        }
        let preview = StageWebPreviewViewController(workspaceID: currentWorkspaceID)
        preview.onSendTextToAgent = { [weak self] text in
            self?.onSendTextToAgent?(text)
        }
        preview.onStageDropHover = { [weak self] item in
            self?.updateDropOverlay(for: item)
        }
        preview.onStageDropItem = { [weak self] item in
            self?.onReceiveStageDrop?(item)
        }
        addChild(preview)
        let previewView = preview.view
        previewView.translatesAutoresizingMaskIntoConstraints = false
        contentContainer.addSubview(previewView)
        NSLayoutConstraint.activate([
            previewView.topAnchor.constraint(equalTo: contentContainer.topAnchor),
            previewView.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
            previewView.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
            previewView.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor),
        ])
        webPreviewController = preview
        webPreviewWorkspaceID = currentWorkspaceID
        return preview
    }

    // MARK: - Actions

    @objc private func wideTapped() {
        onToggleWide?()
    }

    @objc private func closeTapped() {
        onClose?()
    }

    @objc private func openMainEditorTapped() {
        guard let active = stripState.activeTab else { return }
        openStageTabInMainWindow(id: active.id)
    }

    @objc private func openFilesEmptyTapped() {
        onRequestOpenProjectTreeInStage?()
    }

    @objc private func openWebPreviewMenuTapped() {
        let defaultURL = URL(string: "http://localhost:3000")!
        openPreviewTab(target: .webURL(defaultURL), workspaceRootURL: currentWorkspaceRootURL, focusURLBar: true)
    }

    @objc private func pickSourceTapped(_ sender: NSView) {
        let menu = NSMenu()
        menu.autoenablesItems = false

        let filesItem = NSMenuItem(
            title: "Дерево файлов (Files)",
            action: #selector(openFilesEmptyTapped),
            keyEquivalent: ""
        )
        filesItem.target = self
        filesItem.isEnabled = currentWorkspaceRootURL != nil
        menu.addItem(filesItem)

        let previewItem = NSMenuItem(
            title: "Веб-превью (URL…)",
            action: #selector(openWebPreviewMenuTapped),
            keyEquivalent: ""
        )
        previewItem.target = self
        menu.addItem(previewItem)

        let changes = gitChangesProvider?() ?? []
        if !changes.isEmpty {
            menu.addItem(.separator())
            let header = NSMenuItem(title: "Git Changes (Diff)", action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)
            for item in changes.prefix(30) {
                let suffix = item.staged ? " (Staged)" : ""
                let menuItem = NSMenuItem(
                    title: "\(item.path)\(suffix)",
                    action: #selector(pickStageDiffItemTapped(_:)),
                    keyEquivalent: ""
                )
                menuItem.target = self
                menuItem.representedObject = StagePickerDiffPayload(fileURL: item.fileURL, staged: item.staged)
                menu.addItem(menuItem)
            }
        }

        let openFiles = openFilesProvider?() ?? []
        if !openFiles.isEmpty {
            menu.addItem(.separator())
            let header = NSMenuItem(title: "Открытые файлы (Source)", action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)
            for item in openFiles.prefix(20) {
                let menuItem = NSMenuItem(
                    title: item.title,
                    action: #selector(pickStageFileItemTapped(_:)),
                    keyEquivalent: ""
                )
                menuItem.target = self
                menuItem.representedObject = item.fileURL
                menu.addItem(menuItem)
            }
        }

        if !stripState.tabs.isEmpty {
            menu.addItem(.separator())
            let closeAllItem = NSMenuItem(
                title: "Закрыть все вкладки Stage",
                action: #selector(closeAllMenuTapped),
                keyEquivalent: ""
            )
            closeAllItem.target = self
            menu.addItem(closeAllItem)
        }

        let anchor = NSPoint(x: 0, y: sender.bounds.height + 4)
        menu.popUp(positioning: nil, at: anchor, in: sender)
    }

    @objc private func closeAllMenuTapped() {
        closeAllStageTabs()
    }

    @objc private func pickStageDiffItemTapped(_ sender: NSMenuItem) {
        guard let payload = sender.representedObject as? StagePickerDiffPayload else { return }
        onRequestLoadDiffInStage?(payload.fileURL, payload.staged)
    }

    @objc private func pickStageFileItemTapped(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        onRequestOpenFileInStage?(url)
    }

    private func updateDropOverlay(for item: StageDropItem?) {
        if let item {
            dropOverlayView.show(for: item)
        } else {
            dropOverlayView.hide()
        }
    }

    // MARK: - Theme

    func refreshTheme(theme: HammertimeTheme, palette: HammertimeColorPalette?) {
        currentTheme = theme
        currentPalette = palette
        sourceEditorController?.refreshTheme(theme: theme, palette: palette)
        refreshTheme()
    }

    func refreshTheme() {
        view.layer?.backgroundColor = HTColors.canvasFrame.resolvedCGColor(in: view)
        islandView.refreshTheme()
        dropOverlayView.refreshTheme()
        headerBar.layer?.backgroundColor = HTColors.tabBarBackground.resolvedCGColor(in: headerBar)
        diffSubHeader.layer?.backgroundColor = HTColors.islandSurface.resolvedCGColor(in: diffSubHeader)
        fileTitleLabel.textColor = HTColors.textPrimary
        emptyDiffLabel.textColor = HTColors.textSecondary
        emptyPickButton.refreshTheme()
        emptyFilesButton.refreshTheme()
        emptyPreviewButton.refreshTheme()
        addTabButton.applyAppearance()
        wideButton.applyAppearance()
        closeButton.applyAppearance()
        openMainButton.applyAppearance()
        subModeSwitcher.refreshTheme()
        diffView.refreshTheme()
        webPreviewController?.refreshTheme()
        for pill in pillViewsByTabID.values {
            pill.refreshTheme()
        }
    }
}

// MARK: - StageTabPillView

@MainActor
private final class StageTabPillView: NSControl, HTThemeRefreshable {
    private var entry: StageTabEntry
    private var isActive: Bool
    private var canCloseOthers: Bool
    private var isHovered = false
    private var hoverTrackingArea: NSTrackingArea?

    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let closeButton = HTHoverButton(
        symbolName: "xmark",
        lucideName: "x",
        iconSize: 9.5,
        pointSize: 9,
        weight: .medium,
        cornerRadius: HTDesignTokens.Radius.xs,
        toolTip: "Закрыть вкладку"
    )

    private let onSelect: () -> Void
    private let onClose: () -> Void
    private let onCloseOthers: () -> Void
    private let onCloseAll: () -> Void
    private let onOpenInMainWindow: () -> Void

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(
        entry: StageTabEntry,
        isActive: Bool,
        canCloseOthers: Bool,
        onSelect: @escaping () -> Void,
        onClose: @escaping () -> Void,
        onCloseOthers: @escaping () -> Void,
        onCloseAll: @escaping () -> Void,
        onOpenInMainWindow: @escaping () -> Void
    ) {
        self.entry = entry
        self.isActive = isActive
        self.canCloseOthers = canCloseOthers
        self.onSelect = onSelect
        self.onClose = onClose
        self.onCloseOthers = onCloseOthers
        self.onCloseAll = onCloseAll
        self.onOpenInMainWindow = onOpenInMainWindow
        super.init(frame: .zero)

        wantsLayer = true
        layer?.cornerRadius = HTDesignTokens.Radius.s
        layer?.cornerCurve = .continuous
        translatesAutoresizingMaskIntoConstraints = false

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyDown

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 11.5, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingMiddle
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        closeButton.target = self
        closeButton.action = #selector(closeButtonTapped)
        closeButton.normalTintColor = HTColors.textTertiary
        closeButton.hoverBackgroundColor = HTColors.pillHover

        addSubview(iconView)
        addSubview(titleLabel)
        addSubview(closeButton)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 24),
            widthAnchor.constraint(lessThanOrEqualToConstant: 190),

            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 12),
            iconView.heightAnchor.constraint(equalToConstant: 12),

            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 5),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            closeButton.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 4),
            closeButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            closeButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 16),
            closeButton.heightAnchor.constraint(equalToConstant: 16),
        ])

        applyState()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(entry: StageTabEntry, isActive: Bool, canCloseOthers: Bool) {
        self.entry = entry
        self.isActive = isActive
        self.canCloseOthers = canCloseOthers
        applyState()
    }

    func refreshTheme() {
        applyState()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea {
            removeTrackingArea(hoverTrackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        applyState()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        applyState()
    }

    override func mouseDown(with event: NSEvent) {
        let loc = convert(event.locationInWindow, from: nil)
        if closeButton.frame.contains(loc) {
            return
        }
        onSelect()
    }

    override func otherMouseDown(with event: NSEvent) {
        if event.buttonNumber == 2 {
            onClose()
            return
        }
        super.otherMouseDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        menu.autoenablesItems = false

        let openMainItem = NSMenuItem(
            title: "Открыть в основном окне",
            action: #selector(openInMainWindowTapped),
            keyEquivalent: ""
        )
        openMainItem.target = self
        menu.addItem(openMainItem)

        menu.addItem(.separator())

        let closeItem = NSMenuItem(
            title: "Закрыть вкладку",
            action: #selector(closeButtonTapped),
            keyEquivalent: ""
        )
        closeItem.target = self
        menu.addItem(closeItem)

        let closeOthersItem = NSMenuItem(
            title: "Закрыть остальные",
            action: #selector(closeOthersTapped),
            keyEquivalent: ""
        )
        closeOthersItem.target = self
        closeOthersItem.isEnabled = canCloseOthers
        menu.addItem(closeOthersItem)

        let closeAllItem = NSMenuItem(
            title: "Закрыть все",
            action: #selector(closeAllTapped),
            keyEquivalent: ""
        )
        closeAllItem.target = self
        menu.addItem(closeAllItem)

        return menu
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyState()
    }

    private func applyState() {
        titleLabel.stringValue = entry.title
        toolTip = entry.fileURL?.path ?? entry.title

        let symbolName: String
        switch entry.kind {
        case .diffSource(_, _, _, _, let subMode):
            symbolName = subMode == .diff ? "doc.text.magnifyingglass" : "doc.text"
        case .projectTree:
            symbolName = "folder"
        case .preview:
            symbolName = "globe"
        }
        let cfg = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
        iconView.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(cfg)

        if isActive {
            layer?.backgroundColor = HTColors.tabActive.resolvedCGColor(in: self)
            layer?.borderWidth = 1
            layer?.borderColor = HTColors.pillBorder.resolvedCGColor(in: self)
            titleLabel.textColor = HTColors.textPrimary
            titleLabel.font = .systemFont(ofSize: 11.5, weight: .semibold)
            iconView.contentTintColor = HTColors.accent
            closeButton.alphaValue = 1.0
        } else if isHovered {
            layer?.backgroundColor = HTColors.pillHover.resolvedCGColor(in: self)
            layer?.borderWidth = 0
            titleLabel.textColor = HTColors.textPrimary
            titleLabel.font = .systemFont(ofSize: 11.5, weight: .medium)
            iconView.contentTintColor = HTColors.textSecondary
            closeButton.alphaValue = 0.95
        } else {
            layer?.backgroundColor = NSColor.clear.cgColor
            layer?.borderWidth = 0
            titleLabel.textColor = HTColors.textSecondary
            titleLabel.font = .systemFont(ofSize: 11.5, weight: .medium)
            iconView.contentTintColor = HTColors.textTertiary
            closeButton.alphaValue = 0.55
        }
        closeButton.applyAppearance()
    }

    @objc private func closeButtonTapped() {
        onClose()
    }

    @objc private func closeOthersTapped() {
        onCloseOthers()
    }

    @objc private func closeAllTapped() {
        onCloseAll()
    }

    @objc private func openInMainWindowTapped() {
        onOpenInMainWindow()
    }
}

@MainActor
private final class StageTabBarScrollView: NSScrollView {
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
        let currentX = contentView.contentViewBoundsOriginX
        let nextX = min(max(0, currentX - rawDelta * scale), maxX)
        contentView.scroll(to: NSPoint(x: nextX, y: contentView.bounds.origin.y))
        reflectScrolledClipView(contentView)
    }
}

private extension NSClipView {
    var contentViewBoundsOriginX: CGFloat { bounds.origin.x }
}

private final class StagePickerDiffPayload: NSObject {
    let fileURL: URL
    let staged: Bool

    init(fileURL: URL, staged: Bool) {
        self.fileURL = fileURL
        self.staged = staged
    }
}
