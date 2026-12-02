import AppKit
import HammertimeCore

@MainActor
final class RightStagePanelViewController: NSViewController, HTThemeRefreshable {
    enum TopTab: String {
        case diffSource
        case preview
    }

    enum DiffSourceSubMode: String {
        case diff
        case source
    }

    var onToggleWide: (() -> Void)?
    var onClose: (() -> Void)?
    var onSendTextToAgent: ((String) -> Void)?
    var onOpenFileInMainEditor: ((URL) -> Void)?
    var onSendReferenceToTerminal: ((String, UUID) -> Void)?
    var gitChangesProvider: (() -> [(path: String, fileURL: URL, staged: Bool)])?
    var openFilesProvider: (() -> [(title: String, fileURL: URL)])?
    var onRequestLoadDiffInStage: ((URL, Bool) -> Void)?
    var onRequestOpenFileInStage: ((URL) -> Void)?
    var onReceiveStageDrop: ((StageDropItem) -> Void)?

    private let islandView = HTIslandView(surfaceStep: .islandSurface, cornerRadius: HTDesignTokens.Radius.island, showsBorder: true)
    private let dropOverlayView = StageDropOverlayView()
    private let headerBar = NSView()
    private let tabSwitcher = HTSegmentedPillView(
        items: [
            .init(id: TopTab.diffSource.rawValue, title: "Diff & Source", lucideName: "file-diff", symbolName: "doc.text.magnifyingglass"),
            .init(id: TopTab.preview.rawValue, title: "Preview", lucideName: "globe", symbolName: "globe"),
        ],
        selectedID: TopTab.diffSource.rawValue
    )
    private let wideButton = HTHoverButton(symbolName: "arrow.left.and.right", iconSize: 12, pointSize: 12, cornerRadius: 5, toolTip: "Toggle Wide Stage")
    private let closeButton = HTHoverButton(symbolName: "xmark", iconSize: 11, pointSize: 11, cornerRadius: 5, toolTip: "Close Stage Panel (⌘E)")
    private let headerDivider = HTHairlineView(orientation: .horizontal)

    private let contentContainer = NSView()

    // Diff & Source host
    private let diffSourceContainer = NSView()
    private let diffSubHeader = NSView()
    private let fileTitleLabel = NSTextField(labelWithString: "Файл или diff не выбран")
    private let pickSourceButton = HTHoverButton(
        symbolName: "chevron.down.circle",
        iconSize: 12,
        pointSize: 11.5,
        weight: .medium,
        title: "Выбрать",
        cornerRadius: 4,
        toolTip: "Открыть файл или Git diff в Stage"
    )
    private let subModeSwitcher = HTSegmentedPillView(
        items: [
            .init(id: DiffSourceSubMode.diff.rawValue, title: "Diff"),
            .init(id: DiffSourceSubMode.source.rawValue, title: "Source"),
        ],
        selectedID: DiffSourceSubMode.diff.rawValue
    )
    private let openMainButton = HTHoverButton(symbolName: "arrow.up.right.square", iconSize: 12, pointSize: 12, cornerRadius: 4, toolTip: "Open in Main Editor")
    private let subDivider = HTHairlineView(orientation: .horizontal)
    private let diffSourceBody = NSView()
    private let diffView = DiffContentView()
    private let emptyStateStack = NSStackView()
    private let emptyDiffLabel = NSTextField(
        wrappingLabelWithString: "Правая панель Stage — diff, код или веб-превью рядом с терминалом, без переключения вкладок.\n\n• Перетащите сюда (или на кнопку Stage) файл, вкладку, Git-изменение, файл из Git Log или URL\n• ⌥+клик или ПКМ по файлу в Git → «Open Diff in Stage»\n• ПКМ по файлу в Files или по вкладке → «Open in Stage»\n• Шорткат ⌘⌥E, кнопка «Выбрать» или hammer open-stage <путь/URL>"
    )
    private let emptyPickButton = HTActionButton(title: "Выбрать файл или diff", role: .primary, symbolName: "doc.text.magnifyingglass")
    private var sourceEditorController: EditorDocumentViewController?

    // Lazy WKWebView Preview (0 MB until first switch to Preview!)
    private var webPreviewController: StageWebPreviewViewController?
    private var webPreviewWorkspaceID: UUID?

    private let stageDiffTabID = UUID()
    private var activeTopTab: TopTab = .diffSource
    private var activeSubMode: DiffSourceSubMode = .diff
    private var currentFileURL: URL?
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

        headerBar.translatesAutoresizingMaskIntoConstraints = false
        headerBar.wantsLayer = true
        headerDivider.translatesAutoresizingMaskIntoConstraints = false
        contentContainer.translatesAutoresizingMaskIntoConstraints = false

        tabSwitcher.onSelect = { [weak self] raw in
            guard let tab = TopTab(rawValue: raw) else { return }
            self?.selectTopTab(tab)
        }

        wideButton.target = self
        wideButton.action = #selector(wideTapped)

        closeButton.target = self
        closeButton.action = #selector(closeTapped)

        headerBar.addSubview(tabSwitcher)
        headerBar.addSubview(wideButton)
        headerBar.addSubview(closeButton)

        islandView.addSubview(headerBar)
        islandView.addSubview(headerDivider)
        islandView.addSubview(contentContainer)

        setupDiffSourceHost()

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

            tabSwitcher.leadingAnchor.constraint(equalTo: headerBar.leadingAnchor, constant: 8),
            tabSwitcher.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),

            closeButton.trailingAnchor.constraint(equalTo: headerBar.trailingAnchor, constant: -8),
            closeButton.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 24),
            closeButton.heightAnchor.constraint(equalToConstant: 24),

            wideButton.trailingAnchor.constraint(equalTo: closeButton.leadingAnchor, constant: -4),
            wideButton.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            wideButton.widthAnchor.constraint(equalToConstant: 24),
            wideButton.heightAnchor.constraint(equalToConstant: 24),

            headerDivider.topAnchor.constraint(equalTo: headerBar.bottomAnchor),
            headerDivider.leadingAnchor.constraint(equalTo: islandView.leadingAnchor),
            headerDivider.trailingAnchor.constraint(equalTo: islandView.trailingAnchor),

            contentContainer.topAnchor.constraint(equalTo: headerDivider.bottomAnchor),
            contentContainer.leadingAnchor.constraint(equalTo: islandView.leadingAnchor),
            contentContainer.trailingAnchor.constraint(equalTo: islandView.trailingAnchor),
            contentContainer.bottomAnchor.constraint(equalTo: islandView.bottomAnchor),
        ])

        selectTopTab(.diffSource)
        refreshTheme()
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
            guard let mode = DiffSourceSubMode(rawValue: raw) else { return }
            self?.selectDiffSourceSubMode(mode)
        }

        pickSourceButton.font = HTTypography.caption
        pickSourceButton.target = self
        pickSourceButton.action = #selector(pickSourceTapped(_:))
        pickSourceButton.setContentHuggingPriority(.required, for: .horizontal)
        pickSourceButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        openMainButton.target = self
        openMainButton.action = #selector(openMainEditorTapped)
        openMainButton.isHidden = true

        diffSubHeader.addSubview(fileTitleLabel)
        diffSubHeader.addSubview(pickSourceButton)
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

        emptyDiffLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyDiffLabel.font = HTTypography.caption
        emptyDiffLabel.alignment = .left
        emptyDiffLabel.maximumNumberOfLines = 10

        emptyPickButton.target = self
        emptyPickButton.action = #selector(pickSourceTapped(_:))

        emptyStateStack.orientation = .vertical
        emptyStateStack.alignment = .centerX
        emptyStateStack.spacing = 14
        emptyStateStack.translatesAutoresizingMaskIntoConstraints = false
        emptyStateStack.addArrangedSubview(emptyDiffLabel)
        emptyStateStack.addArrangedSubview(emptyPickButton)

        diffSourceBody.addSubview(diffView)
        diffSourceBody.addSubview(emptyStateStack)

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
            diffSubHeader.heightAnchor.constraint(equalToConstant: 32),

            fileTitleLabel.leadingAnchor.constraint(equalTo: diffSubHeader.leadingAnchor, constant: 10),
            fileTitleLabel.centerYAnchor.constraint(equalTo: diffSubHeader.centerYAnchor),

            openMainButton.trailingAnchor.constraint(equalTo: diffSubHeader.trailingAnchor, constant: -8),
            openMainButton.centerYAnchor.constraint(equalTo: diffSubHeader.centerYAnchor),
            openMainButton.widthAnchor.constraint(equalToConstant: 22),
            openMainButton.heightAnchor.constraint(equalToConstant: 22),

            subModeSwitcher.trailingAnchor.constraint(equalTo: openMainButton.leadingAnchor, constant: -6),
            subModeSwitcher.centerYAnchor.constraint(equalTo: diffSubHeader.centerYAnchor),

            pickSourceButton.trailingAnchor.constraint(equalTo: subModeSwitcher.leadingAnchor, constant: -6),
            pickSourceButton.centerYAnchor.constraint(equalTo: diffSubHeader.centerYAnchor),
            pickSourceButton.heightAnchor.constraint(equalToConstant: 22),

            fileTitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: pickSourceButton.leadingAnchor, constant: -6),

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

            emptyStateStack.centerXAnchor.constraint(equalTo: diffSourceBody.centerXAnchor),
            emptyStateStack.centerYAnchor.constraint(equalTo: diffSourceBody.centerYAnchor),
            emptyStateStack.leadingAnchor.constraint(greaterThanOrEqualTo: diffSourceBody.leadingAnchor, constant: 24),
            emptyStateStack.trailingAnchor.constraint(lessThanOrEqualTo: diffSourceBody.trailingAnchor, constant: -24),
            emptyDiffLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 360),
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
        currentFileURL = fileURL
        fileTitleLabel.stringValue = title
        openMainButton.isHidden = !FileManager.default.fileExists(atPath: fileURL.path)

        diffView.update(
            tabID: stageDiffTabID,
            workspaceRootURL: workspaceRootURL,
            fileURL: fileURL,
            fileName: title,
            diff: diff,
            staged: staged,
            isUntracked: isUntracked,
            isReadOnly: isReadOnly,
            fileReviewComments: [],
            totalWorkspaceReviewCommentCount: 0,
            availableTerminals: availableTerminals,
            preferredTerminalTabID: preferredTerminalTabID
        )

        selectTopTab(.diffSource)
        selectDiffSourceSubMode(.diff)
        diffView.isHidden = false
        emptyStateStack.isHidden = true
    }

    func showSource(fileURL: URL, workspaceRootURL: URL?) {
        loadViewIfNeeded()
        currentWorkspaceRootURL = workspaceRootURL
        currentFileURL = fileURL
        fileTitleLabel.stringValue = fileURL.lastPathComponent
        openMainButton.isHidden = false

        selectTopTab(.diffSource)
        selectDiffSourceSubMode(.source)
        mountSourceEditor(for: fileURL)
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
            selectTopTab(.preview)
            let preview = ensureWebPreviewController()
            preview.load(target: target, workspaceRootURL: workspaceRootURL)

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
                selectTopTab(.preview)
                ensureWebPreviewController().load(target: target, workspaceRootURL: workspaceRootURL)
            }

        case .source:
            if case .localFile(let fileURL) = target {
                showSource(fileURL: fileURL, workspaceRootURL: workspaceRootURL)
            } else {
                selectTopTab(.preview)
                ensureWebPreviewController().load(target: target, workspaceRootURL: workspaceRootURL)
            }
        }
    }

    // MARK: - Internal Switching

    private func selectTopTab(_ tab: TopTab) {
        activeTopTab = tab
        tabSwitcher.select(id: tab.rawValue, notify: false)

        switch tab {
        case .diffSource:
            diffSourceContainer.isHidden = false
            webPreviewController?.view.isHidden = true
        case .preview:
            diffSourceContainer.isHidden = true
            let preview = ensureWebPreviewController()
            preview.view.isHidden = false
        }
    }

    private func selectDiffSourceSubMode(_ mode: DiffSourceSubMode) {
        activeSubMode = mode
        subModeSwitcher.select(id: mode.rawValue, notify: false)

        switch mode {
        case .diff:
            sourceEditorController?.view.isHidden = true
            if currentFileURL != nil {
                diffView.isHidden = false
                emptyStateStack.isHidden = true
            } else {
                diffView.isHidden = true
                emptyStateStack.isHidden = false
            }

        case .source:
            diffView.isHidden = true
            if let fileURL = currentFileURL {
                emptyStateStack.isHidden = true
                mountSourceEditor(for: fileURL)
                sourceEditorController?.view.isHidden = false
            } else {
                sourceEditorController?.view.isHidden = true
                emptyStateStack.isHidden = false
            }
        }
    }

    private func mountSourceEditor(for fileURL: URL) {
        if let existing = sourceEditorController {
            existing.view.removeFromSuperview()
            existing.removeFromParent()
            sourceEditorController = nil
        }

        let tab = MainTabItem(fileURL: fileURL, kind: .file())
        let editor = EditorDocumentViewController(tabID: tab.id, fileURL: fileURL)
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
            try? String(contentsOf: fileURL, encoding: .utf8)
        }
        sourceEditorController = editor
        editor.view.isHidden = (activeSubMode != .source)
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

    @objc private func wideTapped() {
        onToggleWide?()
    }

    @objc private func closeTapped() {
        onClose?()
    }

    @objc private func openMainEditorTapped() {
        guard let url = currentFileURL else { return }
        onOpenFileInMainEditor?(url)
    }

    @objc private func pickSourceTapped(_ sender: NSView) {
        let menu = NSMenu()
        menu.autoenablesItems = false

        let changes = gitChangesProvider?() ?? []
        if !changes.isEmpty {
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
            if !changes.isEmpty {
                menu.addItem(.separator())
            }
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

        if changes.isEmpty && openFiles.isEmpty {
            let emptyItem = NSMenuItem(title: "Нет изменённых или открытых файлов", action: nil, keyEquivalent: "")
            emptyItem.isEnabled = false
            menu.addItem(emptyItem)
        }

        let anchor = NSPoint(x: 0, y: sender.bounds.height + 4)
        menu.popUp(positioning: nil, at: anchor, in: sender)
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
        pickSourceButton.applyAppearance()
        emptyPickButton.refreshTheme()
        tabSwitcher.refreshTheme()
        subModeSwitcher.refreshTheme()
        diffView.refreshTheme()
        webPreviewController?.refreshTheme()
    }
}

private final class StagePickerDiffPayload: NSObject {
    let fileURL: URL
    let staged: Bool

    init(fileURL: URL, staged: Bool) {
        self.fileURL = fileURL
        self.staged = staged
    }
}
