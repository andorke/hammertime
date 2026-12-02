import AppKit
import HammertimeCore

enum QuickOpenMode {
    case projectFiles
    case recentAndAgent
}

@MainActor
final class QuickOpenPanelController: NSWindowController, NSWindowDelegate, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate, HTThemeRefreshable {
    var onSelectFile: ((URL) -> Void)?
    var onClose: (() -> Void)?

    private let modeLabel = NSTextField(labelWithString: "")
    private let closeButton = HTHoverButton(
        symbolName: "xmark",
        lucideName: "x",
        iconSize: 11,
        pointSize: 11,
        weight: .medium,
        cornerRadius: 6,
        toolTip: "Закрыть (Esc)"
    )
    private let searchField = NSTextField()
    private let emptyLabel = NSTextField(labelWithString: "No matching files")
    private let scrollView = NSScrollView()
    private let tableView = NSTableView()

    private var mode: QuickOpenMode = .projectFiles
    private var rootURL: URL?
    private var isIndexing = false
    private var allProjectEntries: [ProjectFileEntry] = []
    private var recentEntries: [(entry: ProjectFileEntry, isAgentTouched: Bool)] = []
    private var agentTouchedPaths: Set<String> = []
    private var displayedItems: [(entry: ProjectFileEntry, isAgentTouched: Bool)] = []

    init() {
        let panel = QuickOpenPanel(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 390),
            styleMask: [.titled, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = true
        panel.hasShadow = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true

        super.init(window: panel)
        panel.delegate = self
        panel.onDismiss = { [weak self] in
            self?.closePanel()
        }
        setupUI(in: panel)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func show(
        mode: QuickOpenMode,
        relativeTo parentWindow: NSWindow?,
        rootURL: URL?,
        entries: [ProjectFileEntry],
        recentAndAgentFiles: [(url: URL, isAgentTouched: Bool)],
        agentTouchedURLs: [URL],
        isIndexing: Bool = false
    ) {
        self.mode = mode
        self.rootURL = rootURL?.standardizedFileURL
        self.isIndexing = isIndexing
        self.allProjectEntries = entries
        self.agentTouchedPaths = Set(agentTouchedURLs.map { $0.standardizedFileURL.resolvingSymlinksInPath().path })

        let resolvedRootPrefix: String? = self.rootURL.map { root in
            let resolvedRoot = root.resolvingSymlinksInPath().path
            return resolvedRoot.hasSuffix("/") ? resolvedRoot : resolvedRoot + "/"
        }
        self.recentEntries = recentAndAgentFiles.map { item in
            let relPath = Self.displayRelativePath(for: item.url, resolvedRootPrefix: resolvedRootPrefix)
            let entry = ProjectFileEntry(url: item.url, relativePath: relPath)
            return (entry: entry, isAgentTouched: item.isAgentTouched)
        }

        switch mode {
        case .projectFiles:
            modeLabel.stringValue = "Quick Open (Cmd+Shift+O)"
            searchField.placeholderString = rootURL == nil
                ? "Open a project folder first..."
                : "Type file name or path..."
        case .recentAndAgent:
            modeLabel.stringValue = "Recent & Agent Files (Cmd+E)"
            searchField.placeholderString = "Filter recent and agent-touched files..."
        }

        searchField.stringValue = ""
        refreshTheme()
        applyFilter()
        positionPanel(relativeTo: parentWindow)

        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(searchField)
    }

    func updateProjectEntries(
        _ entries: [ProjectFileEntry],
        for rootURL: URL? = nil,
        isIndexing: Bool = false
    ) {
        if let rootURL, let currentRoot = self.rootURL,
           rootURL.standardizedFileURL != currentRoot {
            return
        }
        self.allProjectEntries = entries
        self.isIndexing = isIndexing
        if mode == .projectFiles {
            applyFilter()
        }
    }

    func refreshTheme() {
        modeLabel.textColor = HTColors.textSecondary
        closeButton.applyAppearance()
        searchField.textColor = HTColors.textPrimary
        emptyLabel.textColor = HTColors.textSecondary
        refreshHTThemeHierarchy(in: window?.contentView)
        if !displayedItems.isEmpty {
            let selected = tableView.selectedRowIndexes
            tableView.reloadData()
            if !selected.isEmpty {
                tableView.selectRowIndexes(selected, byExtendingSelection: false)
            }
        }
    }

    func closePanel() {
        let wasVisible = window?.isVisible ?? false
        window?.orderOut(nil)
        if wasVisible {
            onClose?()
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        closePanel()
    }

    func controlTextDidChange(_ obj: Notification) {
        applyFilter()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.moveUp(_:)):
            moveSelection(delta: -1)
            return true
        case #selector(NSResponder.moveDown(_:)):
            moveSelection(delta: 1)
            return true
        case #selector(NSResponder.insertNewline(_:)):
            confirmSelection()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            closePanel()
            return true
        default:
            return false
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        displayedItems.count
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        HTRoundedSelectionRowView()
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard displayedItems.indices.contains(row) else { return nil }
        let item = displayedItems[row]
        let id = NSUserInterfaceItemIdentifier("QuickOpenCell")
        let cell = (tableView.makeView(withIdentifier: id, owner: self) as? QuickOpenResultCellView)
            ?? QuickOpenResultCellView(identifier: id)
        cell.configure(entry: item.entry, isAgentTouched: item.isAgentTouched)
        return cell
    }

    @objc private func tableDoubleClicked() {
        let row = tableView.clickedRow
        guard displayedItems.indices.contains(row) else { return }
        openItem(at: row)
    }

    private func setupUI(in panel: NSPanel) {
        let container = HTHudPanelContainerView()
        panel.contentView = container

        modeLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        modeLabel.textColor = HTColors.textSecondary
        modeLabel.translatesAutoresizingMaskIntoConstraints = false

        closeButton.target = self
        closeButton.action = #selector(closeButtonTapped)

        searchField.font = .systemFont(ofSize: 15)
        searchField.textColor = HTColors.textPrimary
        searchField.focusRingType = .none
        searchField.isBezeled = false
        searchField.drawsBackground = false
        searchField.delegate = self
        searchField.translatesAutoresizingMaskIntoConstraints = false

        let separator = HTHairlineView(orientation: .horizontal)

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("ResultColumn"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.rowHeight = 36
        tableView.backgroundColor = .clear
        tableView.style = .plain
        tableView.selectionHighlightStyle = .regular
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.doubleAction = #selector(tableDoubleClicked)

        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        emptyLabel.font = .systemFont(ofSize: 12.5)
        emptyLabel.textColor = HTColors.textSecondary
        emptyLabel.alignment = .center
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false

        container.addSubview(modeLabel)
        container.addSubview(closeButton)
        container.addSubview(searchField)
        container.addSubview(separator)
        container.addSubview(scrollView)
        container.addSubview(emptyLabel)

        NSLayoutConstraint.activate([
            modeLabel.topAnchor.constraint(equalTo: container.topAnchor, constant: HTDesignTokens.Spacing.sm),
            modeLabel.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 14),
            modeLabel.trailingAnchor.constraint(lessThanOrEqualTo: closeButton.leadingAnchor, constant: -8),

            closeButton.centerYAnchor.constraint(equalTo: modeLabel.centerYAnchor),
            closeButton.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -10),
            closeButton.widthAnchor.constraint(equalToConstant: 22),
            closeButton.heightAnchor.constraint(equalToConstant: 22),

            searchField.topAnchor.constraint(equalTo: modeLabel.bottomAnchor, constant: 6),
            searchField.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 14),
            searchField.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -14),
            searchField.heightAnchor.constraint(equalToConstant: 24),

            separator.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: HTDesignTokens.Spacing.s),
            separator.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: container.trailingAnchor),

            scrollView.topAnchor.constraint(equalTo: separator.bottomAnchor, constant: HTDesignTokens.Spacing.xs),
            scrollView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -HTDesignTokens.Spacing.xs),

            emptyLabel.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
        ])
    }

    private func positionPanel(relativeTo parentWindow: NSWindow?) {
        guard let panel = window else { return }
        HTFloatingPanelPositioner.position(panel, relativeTo: parentWindow, topOffset: 90)
    }

    private func applyFilter() {
        let query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)

        switch mode {
        case .projectFiles:
            let ranked = FuzzyMatcher.filterAndRank(query: query, entries: allProjectEntries, limit: 100)
            if agentTouchedPaths.isEmpty {
                displayedItems = ranked.map { (entry: $0, isAgentTouched: false) }
            } else {
                displayedItems = ranked.map { entry in
                    let key = entry.url.standardizedFileURL.resolvingSymlinksInPath().path
                    return (entry: entry, isAgentTouched: agentTouchedPaths.contains(key))
                }
            }
            if allProjectEntries.isEmpty {
                emptyLabel.stringValue = isIndexing ? "Indexing project files..." : "No project files indexed"
            } else {
                emptyLabel.stringValue = "No matching files"
            }

        case .recentAndAgent:
            if query.isEmpty {
                displayedItems = recentEntries
            } else {
                let scored = recentEntries.compactMap { item -> (item: (entry: ProjectFileEntry, isAgentTouched: Bool), score: Int)? in
                    guard let s = FuzzyMatcher.score(query: query, entry: item.entry) else { return nil }
                    return (item, s)
                }
                displayedItems = scored
                    .sorted { lhs, rhs in
                        if lhs.score != rhs.score { return lhs.score > rhs.score }
                        return lhs.item.entry.fileName.count < rhs.item.entry.fileName.count
                    }
                    .map(\.item)
            }
            emptyLabel.stringValue = recentEntries.isEmpty
                ? "No recent or agent-touched files"
                : "No matching files"
        }

        emptyLabel.isHidden = !displayedItems.isEmpty
        tableView.reloadData()

        if !displayedItems.isEmpty {
            tableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            tableView.scrollRowToVisible(0)
        }
    }

    private func moveSelection(delta: Int) {
        guard !displayedItems.isEmpty else { return }
        let current = tableView.selectedRow
        let next: Int
        if current < 0 {
            next = 0
        } else {
            next = max(0, min(displayedItems.count - 1, current + delta))
        }
        tableView.selectRowIndexes(IndexSet(integer: next), byExtendingSelection: false)
        tableView.scrollRowToVisible(next)
    }

    private func confirmSelection() {
        let row = tableView.selectedRow
        let targetRow = row >= 0 ? row : 0
        guard displayedItems.indices.contains(targetRow) else { return }
        openItem(at: targetRow)
    }

    private func openItem(at row: Int) {
        let url = displayedItems[row].entry.url
        closePanel()
        onSelectFile?(url)
    }

    private static func displayRelativePath(for url: URL, resolvedRootPrefix: String?) -> String {
        if let resolvedRootPrefix {
            let resolvedFile = url.standardizedFileURL.resolvingSymlinksInPath().path
            if resolvedFile.hasPrefix(resolvedRootPrefix) {
                return String(resolvedFile.dropFirst(resolvedRootPrefix.count))
            }
        }
        return url.standardizedFileURL.path
    }

    @objc private func closeButtonTapped() {
        closePanel()
    }
}

@MainActor
private final class QuickOpenPanel: NSPanel {
    var onDismiss: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onDismiss?()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if event.keyCode == 53 || (flags == .command && event.charactersIgnoringModifiers?.lowercased() == "w") {
            onDismiss?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor
private final class QuickOpenResultCellView: NSView, HTThemeRefreshable {
    private let iconView = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let pathLabel = NSTextField(labelWithString: "")
    private let agentDot = NSView()

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier

        iconView.imageScaling = .scaleProportionallyDown
        iconView.translatesAutoresizingMaskIntoConstraints = false

        nameLabel.font = .systemFont(ofSize: 13, weight: .medium)
        nameLabel.textColor = HTColors.textPrimary
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.setContentHuggingPriority(.required, for: .horizontal)

        pathLabel.font = .systemFont(ofSize: 11.5)
        pathLabel.textColor = HTColors.textSecondary
        pathLabel.lineBreakMode = .byTruncatingMiddle
        pathLabel.translatesAutoresizingMaskIntoConstraints = false
        pathLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        agentDot.wantsLayer = true
        agentDot.layer?.cornerRadius = 3
        agentDot.translatesAutoresizingMaskIntoConstraints = false
        agentDot.toolTip = "Edited by Agent"

        addSubview(iconView)
        addSubview(nameLabel)
        addSubview(pathLabel)
        addSubview(agentDot)

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 16),
            iconView.heightAnchor.constraint(equalToConstant: 16),

            nameLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: HTDesignTokens.Spacing.s),
            nameLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            pathLabel.leadingAnchor.constraint(equalTo: nameLabel.trailingAnchor, constant: HTDesignTokens.Spacing.s),
            pathLabel.trailingAnchor.constraint(lessThanOrEqualTo: agentDot.leadingAnchor, constant: -HTDesignTokens.Spacing.s),
            pathLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            agentDot.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            agentDot.centerYAnchor.constraint(equalTo: centerYAnchor),
            agentDot.widthAnchor.constraint(equalToConstant: 6),
            agentDot.heightAnchor.constraint(equalToConstant: 6),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(entry: ProjectFileEntry, isAgentTouched: Bool) {
        iconView.image = HammertimeIcons.fileIcon(
            for: entry.url,
            isDirectory: false,
            isDark: HammertimeIcons.isDark(for: self),
            size: 16
        )
        iconView.contentTintColor = nil
        nameLabel.stringValue = entry.fileName
        pathLabel.stringValue = entry.relativePath == entry.fileName ? "" : entry.relativePath
        agentDot.isHidden = !isAgentTouched
        refreshTheme()
    }

    func refreshTheme() {
        nameLabel.textColor = HTColors.textPrimary
        pathLabel.textColor = HTColors.textSecondary
        agentDot.layer?.backgroundColor = HTColors.accentBlue.resolvedCGColor(in: self)
    }
}
