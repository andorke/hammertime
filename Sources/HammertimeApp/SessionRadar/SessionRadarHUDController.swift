import AppKit
import HammertimeCore

@MainActor
final class SessionRadarHUDController: NSWindowController, NSWindowDelegate, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate, HTThemeRefreshable {
    var onContinueSession: ((RadarSessionItem, Bool) -> Void)?
    var onFocusParentApp: ((RadarSessionItem) -> Void)?
    var onRefreshRequested: (() -> Void)?

    private enum FilterMode: String, CaseIterable {
        case all
        case external
        case attention
        case recent
    }

    private let titleLabel = NSTextField(labelWithString: "Live CLI Session Radar")
    private let summaryBadgeLabel = NSTextField(labelWithString: "")
    private let refreshButton = HTHoverButton(
        symbolName: "arrow.clockwise",
        lucideName: "refresh-cw",
        iconSize: 12,
        pointSize: 11,
        weight: .medium,
        title: "Обновить",
        cornerRadius: 6,
        toolTip: "Пересканировать активные CLI-процессы и недавние сессии"
    )
    private let closeButton = HTHoverButton(
        symbolName: "xmark",
        lucideName: "x",
        iconSize: 11,
        pointSize: 11,
        weight: .medium,
        cornerRadius: 6,
        toolTip: "Закрыть (Esc)"
    )
    private let searchIconView = NSImageView()
    private let searchField = NSTextField()
    private let filterPill = HTSegmentedPillView()
    private let topDivider = HTHairlineView(orientation: .horizontal)
    private let bodyDivider = HTHairlineView(orientation: .vertical)
    private let footerDivider = HTHairlineView(orientation: .horizontal)
    private let footerHintLabel = NSTextField(labelWithString: "↑↓ выбор · ↵ продолжить · ⌘↵ в Split · ⌥↵ в исходное окно · Esc закрыть")

    private let scrollView = NSScrollView()
    private let tableView = NSTableView()
    private let emptyLabel = NSTextField(labelWithString: "")
    private let previewView = SessionRadarPreviewView()

    private var snapshot = SessionRadarSnapshot()
    private var activeFilter: FilterMode = .all
    private var displayedItems: [RadarSessionItem] = []
    private var lastFilterCounts: (all: Int, external: Int, attention: Int, recent: Int) = (-1, -1, -1, -1)

    var isVisible: Bool {
        window?.isVisible ?? false
    }

    init() {
        let panel = SessionRadarHUDPanel(
            contentRect: NSRect(x: 0, y: 0, width: 840, height: 480),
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
        panel.onCommandKey = { [weak self] action in
            self?.handlePanelKeyAction(action) ?? false
        }
        setupUI(in: panel)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func present(snapshot: SessionRadarSnapshot, relativeTo parentWindow: NSWindow?) {
        self.snapshot = snapshot
        searchField.stringValue = ""
        refreshTheme()
        rebuildFilterSegmentsIfNeeded()
        applyFilter(preservingSelectionID: nil)
        if let panel = window {
            HTFloatingPanelPositioner.position(panel, relativeTo: parentWindow, topOffset: 76)
            panel.makeKeyAndOrderFront(nil)
            panel.makeFirstResponder(searchField)
        }
    }

    func update(snapshot: SessionRadarSnapshot) {
        let selectedID = selectedItem?.id
        self.snapshot = snapshot
        rebuildFilterSegmentsIfNeeded()
        updateSummaryBadge()
        applyFilter(preservingSelectionID: selectedID)
    }

    func closePanel() {
        window?.orderOut(nil)
    }

    func refreshTheme() {
        titleLabel.textColor = HTColors.textPrimary
        summaryBadgeLabel.textColor = HTColors.textSecondary
        searchIconView.contentTintColor = HTColors.textSecondary
        searchField.textColor = HTColors.textPrimary
        searchField.placeholderAttributedString = NSAttributedString(
            string: "Поиск по проекту, ветке, агенту, PID или последнему запросу…",
            attributes: [
                .font: NSFont.systemFont(ofSize: 13.5, weight: .regular),
                .foregroundColor: HTColors.textTertiary,
            ]
        )
        emptyLabel.textColor = HTColors.textSecondary
        footerHintLabel.textColor = HTColors.textTertiary
        refreshButton.applyAppearance()
        closeButton.applyAppearance()
        filterPill.refreshTheme()
        previewView.refreshTheme()
        refreshHTThemeHierarchy(in: window?.contentView)

        if isVisible && !displayedItems.isEmpty {
            let selected = tableView.selectedRowIndexes
            tableView.reloadData()
            if !selected.isEmpty {
                tableView.selectRowIndexes(selected, byExtendingSelection: false)
            }
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        closePanel()
    }

    func controlTextDidChange(_ obj: Notification) {
        applyFilter(preservingSelectionID: selectedItem?.id)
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
            let flags = NSApp.currentEvent?.modifierFlags.intersection(.deviceIndependentFlagsMask) ?? []
            if flags.contains(.option) {
                triggerFocusParentApp()
            } else {
                confirmSelection(openInSplit: flags.contains(.command))
            }
            return true
        case #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
            triggerFocusParentApp()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            closePanel()
            return true
        default:
            return false
        }
    }

    // MARK: - NSTableViewDataSource / NSTableViewDelegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        displayedItems.count
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        HTRoundedSelectionRowView()
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard displayedItems.indices.contains(row) else { return nil }
        let item = displayedItems[row]
        let id = NSUserInterfaceItemIdentifier("SessionRadarRowCell")
        let cell = (tableView.makeView(withIdentifier: id, owner: self) as? SessionRadarRowCellView)
            ?? SessionRadarRowCellView(identifier: id)
        cell.configure(item: item)
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        previewView.configure(item: selectedItem)
    }

    // MARK: - Setup

    private func setupUI(in panel: NSPanel) {
        let container = HTHudPanelContainerView()
        panel.contentView = container

        titleLabel.font = .systemFont(ofSize: 12.5, weight: .semibold)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        summaryBadgeLabel.font = .systemFont(ofSize: 11, weight: .medium)
        summaryBadgeLabel.translatesAutoresizingMaskIntoConstraints = false

        refreshButton.font = HTTypography.captionMedium
        refreshButton.target = self
        refreshButton.action = #selector(refreshTapped)

        closeButton.target = self
        closeButton.action = #selector(closeTapped)

        searchIconView.image = HammertimeIcons.lucide("search", size: 14, fallbackSymbol: "magnifyingglass")
        searchIconView.imageScaling = .scaleProportionallyDown
        searchIconView.translatesAutoresizingMaskIntoConstraints = false

        searchField.font = .systemFont(ofSize: 13.5, weight: .regular)
        searchField.focusRingType = .none
        searchField.isBezeled = false
        searchField.drawsBackground = false
        searchField.usesSingleLineMode = true
        searchField.lineBreakMode = .byTruncatingTail
        searchField.delegate = self
        searchField.translatesAutoresizingMaskIntoConstraints = false

        filterPill.onSelect = { [weak self] raw in
            guard let self, let mode = FilterMode(rawValue: raw) else { return }
            self.activeFilter = mode
            self.applyFilter(preservingSelectionID: self.selectedItem?.id)
        }

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("RadarSessionColumn"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.rowHeight = 54
        tableView.intercellSpacing = NSSize(width: 0, height: 2)
        tableView.backgroundColor = .clear
        tableView.style = .plain
        tableView.selectionHighlightStyle = .regular
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.doubleAction = #selector(tableDoubleClicked)

        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        emptyLabel.font = .systemFont(ofSize: 12.5)
        emptyLabel.alignment = .center
        emptyLabel.lineBreakMode = .byWordWrapping
        emptyLabel.maximumNumberOfLines = 3
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false

        previewView.onContinue = { [weak self] item in
            self?.runContinue(item: item, openInSplit: false)
        }
        previewView.onContinueInSplit = { [weak self] item in
            self?.runContinue(item: item, openInSplit: true)
        }
        previewView.onFocusParentApp = { [weak self] item in
            self?.runFocusParentApp(item: item)
        }

        footerHintLabel.font = .systemFont(ofSize: 11, weight: .regular)
        footerHintLabel.lineBreakMode = .byTruncatingTail
        footerHintLabel.translatesAutoresizingMaskIntoConstraints = false

        container.addSubview(titleLabel)
        container.addSubview(summaryBadgeLabel)
        container.addSubview(refreshButton)
        container.addSubview(closeButton)
        container.addSubview(searchIconView)
        container.addSubview(searchField)
        container.addSubview(filterPill)
        container.addSubview(topDivider)
        container.addSubview(scrollView)
        container.addSubview(emptyLabel)
        container.addSubview(bodyDivider)
        container.addSubview(previewView)
        container.addSubview(footerDivider)
        container.addSubview(footerHintLabel)

        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: container.topAnchor, constant: 12),
            titleLabel.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),

            summaryBadgeLabel.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            summaryBadgeLabel.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 10),
            summaryBadgeLabel.trailingAnchor.constraint(lessThanOrEqualTo: refreshButton.leadingAnchor, constant: -10),

            closeButton.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            closeButton.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -12),
            closeButton.widthAnchor.constraint(equalToConstant: 24),
            closeButton.heightAnchor.constraint(equalToConstant: 24),

            refreshButton.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            refreshButton.trailingAnchor.constraint(equalTo: closeButton.leadingAnchor, constant: -6),
            refreshButton.heightAnchor.constraint(equalToConstant: 24),

            searchIconView.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 12),
            searchIconView.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
            searchIconView.widthAnchor.constraint(equalToConstant: 14),
            searchIconView.heightAnchor.constraint(equalToConstant: 14),

            searchField.centerYAnchor.constraint(equalTo: searchIconView.centerYAnchor),
            searchField.leadingAnchor.constraint(equalTo: searchIconView.trailingAnchor, constant: 8),
            searchField.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -16),
            searchField.heightAnchor.constraint(equalToConstant: 22),

            filterPill.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 10),
            filterPill.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
            filterPill.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -16),

            topDivider.topAnchor.constraint(equalTo: filterPill.bottomAnchor, constant: 10),
            topDivider.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            topDivider.trailingAnchor.constraint(equalTo: container.trailingAnchor),

            scrollView.topAnchor.constraint(equalTo: topDivider.bottomAnchor, constant: 4),
            scrollView.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 4),
            scrollView.bottomAnchor.constraint(equalTo: footerDivider.topAnchor, constant: -4),
            scrollView.widthAnchor.constraint(equalTo: container.widthAnchor, multiplier: 0.55),

            emptyLabel.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
            emptyLabel.widthAnchor.constraint(lessThanOrEqualTo: scrollView.widthAnchor, constant: -32),

            bodyDivider.topAnchor.constraint(equalTo: topDivider.bottomAnchor),
            bodyDivider.leadingAnchor.constraint(equalTo: scrollView.trailingAnchor, constant: 4),
            bodyDivider.bottomAnchor.constraint(equalTo: footerDivider.topAnchor),

            previewView.topAnchor.constraint(equalTo: topDivider.bottomAnchor),
            previewView.leadingAnchor.constraint(equalTo: bodyDivider.trailingAnchor),
            previewView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            previewView.bottomAnchor.constraint(equalTo: footerDivider.topAnchor),

            footerDivider.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            footerDivider.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            footerDivider.bottomAnchor.constraint(equalTo: footerHintLabel.topAnchor, constant: -7),

            footerHintLabel.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
            footerHintLabel.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -16),
            footerHintLabel.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -8),
        ])

        rebuildFilterSegmentsIfNeeded()
        updateSummaryBadge()
        refreshTheme()
    }

    // MARK: - Filtering & Selection

    private var selectedItem: RadarSessionItem? {
        let row = tableView.selectedRow
        guard displayedItems.indices.contains(row) else { return nil }
        return displayedItems[row]
    }

    private func rebuildFilterSegmentsIfNeeded() {
        let allCount = snapshot.items.count
        let externalCount = snapshot.items.filter { $0.origin.isLiveExternalProcess }.count
        let attentionCount = snapshot.attentionCount
        let recentCount = snapshot.items.filter {
            if case .recentHistory = $0.origin { return true }
            return false
        }.count

        let counts = (allCount, externalCount, attentionCount, recentCount)
        guard counts != lastFilterCounts else { return }
        lastFilterCounts = counts

        let items: [HTSegmentedPillView.Item] = [
            .init(id: FilterMode.all.rawValue, title: allCount > 0 ? "Все (\(allCount))" : "Все"),
            .init(id: FilterMode.external.rawValue, title: externalCount > 0 ? "Снаружи (\(externalCount))" : "Снаружи"),
            .init(id: FilterMode.attention.rawValue, title: attentionCount > 0 ? "Ждут (\(attentionCount))" : "Ждут"),
            .init(id: FilterMode.recent.rawValue, title: recentCount > 0 ? "Недавние (\(recentCount))" : "Недавние"),
        ]
        filterPill.setItems(items, selectedID: activeFilter.rawValue)
    }

    private func updateSummaryBadge() {
        let liveCount = snapshot.liveWorkingCount
        let externalCount = snapshot.liveExternalCount
        let attentionCount = snapshot.attentionCount
        var parts: [String] = []
        if attentionCount > 0 {
            parts.append("\(attentionCount) ждут")
        }
        if liveCount > 0 {
            parts.append("\(liveCount) работают")
        }
        if externalCount > 0 {
            parts.append("\(externalCount) снаружи")
        }
        if parts.isEmpty {
            summaryBadgeLabel.stringValue = snapshot.items.isEmpty
                ? "Нет обнаруженных CLI-сессий"
                : "\(snapshot.items.count) в списке"
        } else {
            summaryBadgeLabel.stringValue = parts.joined(separator: " · ")
        }
    }

    private func applyFilter(preservingSelectionID: String?) {
        let query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        let byCategory: [RadarSessionItem]
        switch activeFilter {
        case .all:
            byCategory = snapshot.items
        case .external:
            byCategory = snapshot.items.filter { $0.origin.isLiveExternalProcess }
        case .attention:
            byCategory = snapshot.items.filter { $0.status == .needsInput || $0.status == .error }
        case .recent:
            byCategory = snapshot.items.filter {
                if case .recentHistory = $0.origin { return true }
                return false
            }
        }

        if query.isEmpty {
            displayedItems = byCategory
        } else {
            displayedItems = byCategory.filter { item in
                let haystack = [
                    item.title,
                    item.statusDetail,
                    item.previewText ?? "",
                    item.matchedWorkspaceName ?? "",
                    item.branchName ?? "",
                    item.workingDirectory.path,
                    item.agentKind.displayName,
                    item.agentKind.shortTag,
                    item.origin.shortBadge,
                    item.origin.fullSourceDescription,
                    item.commandSummary ?? "",
                    item.sessionID ?? "",
                ].joined(separator: " ").lowercased()
                return haystack.contains(query)
            }
        }

        if displayedItems.isEmpty {
            emptyLabel.stringValue = snapshot.diagnostic ?? (snapshot.items.isEmpty
                ? "Нет активных или недавних CLI-сессий для открытых воркспейсов."
                : "Ничего не найдено по текущему фильтру.")
            emptyLabel.isHidden = false
        } else {
            emptyLabel.isHidden = true
        }

        tableView.reloadData()
        if !displayedItems.isEmpty {
            let targetRow: Int
            if let preservingSelectionID,
               let idx = displayedItems.firstIndex(where: { $0.id == preservingSelectionID }) {
                targetRow = idx
            } else {
                targetRow = 0
            }
            tableView.selectRowIndexes(IndexSet(integer: targetRow), byExtendingSelection: false)
            tableView.scrollRowToVisible(targetRow)
            previewView.configure(item: displayedItems[targetRow])
        } else {
            previewView.configure(item: nil)
        }
        updateSummaryBadge()
    }

    private func moveSelection(delta: Int) {
        guard !displayedItems.isEmpty else { return }
        let current = tableView.selectedRow
        let next = current < 0 ? 0 : max(0, min(displayedItems.count - 1, current + delta))
        tableView.selectRowIndexes(IndexSet(integer: next), byExtendingSelection: false)
        tableView.scrollRowToVisible(next)
        previewView.configure(item: displayedItems[next])
    }

    private func confirmSelection(openInSplit: Bool) {
        guard let item = selectedItem ?? displayedItems.first else { return }
        runContinue(item: item, openInSplit: openInSplit)
    }

    private func triggerFocusParentApp() {
        guard let item = selectedItem ?? displayedItems.first, item.origin.isLiveExternalProcess else { return }
        runFocusParentApp(item: item)
    }

    private func runContinue(item: RadarSessionItem, openInSplit: Bool) {
        closePanel()
        onContinueSession?(item, openInSplit)
    }

    private func runFocusParentApp(item: RadarSessionItem) {
        closePanel()
        onFocusParentApp?(item)
    }

    private func handlePanelKeyAction(_ action: SessionRadarHUDPanel.KeyAction) -> Bool {
        switch action {
        case .escape:
            closePanel()
            return true
        case .continueDefault:
            confirmSelection(openInSplit: false)
            return true
        case .continueSplit:
            confirmSelection(openInSplit: true)
            return true
        case .focusParentApp:
            triggerFocusParentApp()
            return true
        case .moveUp:
            moveSelection(delta: -1)
            return true
        case .moveDown:
            moveSelection(delta: 1)
            return true
        }
    }

    @objc private func tableDoubleClicked() {
        let row = tableView.clickedRow
        guard displayedItems.indices.contains(row) else { return }
        runContinue(item: displayedItems[row], openInSplit: false)
    }

    @objc private func refreshTapped() {
        onRefreshRequested?()
    }

    @objc private func closeTapped() {
        closePanel()
    }
}

// MARK: - Panel

@MainActor
private final class SessionRadarHUDPanel: NSPanel {
    enum KeyAction {
        case escape
        case continueDefault
        case continueSplit
        case focusParentApp
        case moveUp
        case moveDown
    }

    var onCommandKey: ((KeyAction) -> Bool)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        _ = onCommandKey?(.escape)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if event.keyCode == 53 {
            return onCommandKey?(.escape) ?? false
        }
        if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "w" {
            return onCommandKey?(.escape) ?? false
        }
        if event.keyCode == 36 || event.keyCode == 76 {
            if flags.contains(.command) {
                return onCommandKey?(.continueSplit) ?? false
            }
            if flags.contains(.option) {
                return onCommandKey?(.focusParentApp) ?? false
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        switch event.keyCode {
        case 53:
            if onCommandKey?(.escape) == true { return }
        case 126:
            if onCommandKey?(.moveUp) == true { return }
        case 125:
            if onCommandKey?(.moveDown) == true { return }
        case 36, 76:
            if flags.contains(.command), onCommandKey?(.continueSplit) == true { return }
            if flags.contains(.option), onCommandKey?(.focusParentApp) == true { return }
            if onCommandKey?(.continueDefault) == true { return }
        default:
            break
        }
        super.keyDown(with: event)
    }
}

// MARK: - Row Cell

@MainActor
private final class SessionRadarRowCellView: NSTableCellView, HTThemeRefreshable {
    private let dotView = HTStatusDotView(status: .idle, size: 7)
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let sourceBadge = NSTextField(labelWithString: "")
    private let timeLabel = NSTextField(labelWithString: "")
    private var currentItem: RadarSessionItem?

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        setupUI()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(item: RadarSessionItem) {
        currentItem = item
        dotView.status = Self.dotStatus(for: item.status)
        titleLabel.stringValue = item.compactDisplayTitle.isEmpty ? item.title : item.compactDisplayTitle

        var subParts: [String] = []
        if item.agentKind.supportsResume {
            subParts.append(item.agentKind.shortTag)
        }
        let wsName = item.matchedWorkspaceName ?? item.workingDirectory.lastPathComponent
        if !wsName.isEmpty {
            subParts.append(wsName)
        }
        if let branch = item.branchName, !branch.isEmpty {
            subParts.append(branch)
        }
        if !item.statusDetail.isEmpty {
            subParts.append(item.statusDetail)
        }
        subtitleLabel.stringValue = subParts.joined(separator: " · ")

        sourceBadge.stringValue = " \(item.origin.shortBadge) "
        timeLabel.stringValue = SessionRadarTimeFormatter.relativeShort(from: item.lastActivityAt)
        refreshTheme()
    }

    func refreshTheme() {
        dotView.refreshTheme()
        titleLabel.textColor = HTColors.textPrimary
        subtitleLabel.textColor = HTColors.textSecondary
        timeLabel.textColor = HTColors.textTertiary

        let badgeColor: NSColor
        if let item = currentItem {
            switch item.origin {
            case .hammertimeBackground, .persistentTerminal:
                badgeColor = HTColors.signalLive
            case .externalProcess:
                badgeColor = HTColors.accent
            case .recentHistory:
                badgeColor = HTColors.textSecondary
            }
        } else {
            badgeColor = HTColors.textSecondary
        }

        sourceBadge.textColor = badgeColor
        sourceBadge.layer?.backgroundColor = badgeColor.withAlphaComponent(0.14).resolvedCGColor(in: sourceBadge)
        sourceBadge.layer?.borderColor = badgeColor.withAlphaComponent(0.32).resolvedCGColor(in: sourceBadge)
    }

    private func setupUI() {
        titleLabel.font = .systemFont(ofSize: 12.5, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        subtitleLabel.font = .systemFont(ofSize: 11, weight: .regular)
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false

        sourceBadge.font = .systemFont(ofSize: 9.5, weight: .semibold)
        sourceBadge.wantsLayer = true
        sourceBadge.layer?.cornerRadius = 4
        sourceBadge.layer?.borderWidth = 1
        sourceBadge.translatesAutoresizingMaskIntoConstraints = false
        sourceBadge.setContentHuggingPriority(.required, for: .horizontal)
        sourceBadge.setContentCompressionResistancePriority(.required, for: .horizontal)

        timeLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        timeLabel.alignment = .right
        timeLabel.translatesAutoresizingMaskIntoConstraints = false
        timeLabel.setContentHuggingPriority(.required, for: .horizontal)
        timeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        addSubview(dotView)
        addSubview(titleLabel)
        addSubview(subtitleLabel)
        addSubview(sourceBadge)
        addSubview(timeLabel)

        NSLayoutConstraint.activate([
            dotView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            dotView.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),

            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 9),
            titleLabel.leadingAnchor.constraint(equalTo: dotView.trailingAnchor, constant: 8),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: sourceBadge.leadingAnchor, constant: -8),

            sourceBadge.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            sourceBadge.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            sourceBadge.heightAnchor.constraint(equalToConstant: 16),

            subtitleLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 4),
            subtitleLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            subtitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: timeLabel.leadingAnchor, constant: -8),

            timeLabel.centerYAnchor.constraint(equalTo: subtitleLabel.centerYAnchor),
            timeLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
        ])
    }

    static func dotStatus(for status: RadarSessionStatus) -> HTStatusDotView.Status {
        switch status {
        case .needsInput: return .attention
        case .error: return .error
        case .working: return .running
        case .idle, .recent: return .idle
        }
    }
}

// MARK: - Preview Pane

@MainActor
private final class SessionRadarPreviewView: NSView, HTThemeRefreshable {
    var onContinue: ((RadarSessionItem) -> Void)?
    var onContinueInSplit: ((RadarSessionItem) -> Void)?
    var onFocusParentApp: ((RadarSessionItem) -> Void)?

    private var currentItem: RadarSessionItem?

    private let emptyLabel = NSTextField(labelWithString: "Выберите сессию слева")
    private let contentStack = NSStackView()

    private let statusRow = NSStackView()
    private let statusDot = HTStatusDotView(status: .idle, size: 8)
    private let agentChip = NSTextField(labelWithString: "")
    private let statusTextLabel = NSTextField(labelWithString: "")
    private let updatedLabel = NSTextField(labelWithString: "")

    private let titleLabel = NSTextField(wrappingLabelWithString: "")

    private let metaCard = NSView()
    private let sourceValueLabel = NSTextField(labelWithString: "")
    private let projectValueLabel = NSTextField(labelWithString: "")
    private let cwdValueLabel = NSTextField(labelWithString: "")
    private let metaKeyLabels: [NSTextField] = [
        NSTextField(labelWithString: "Источник"),
        NSTextField(labelWithString: "Проект"),
        NSTextField(labelWithString: "Папка"),
    ]

    private let contextSectionLabel = NSTextField(labelWithString: "ПОСЛЕДНИЙ КОНТЕКСТ")
    private let contextCard = NSView()
    private let contextBodyLabel = NSTextField(wrappingLabelWithString: "")

    private let resumeSectionLabel = NSTextField(labelWithString: "КОМАНДА ПРОДОЛЖЕНИЯ")
    private let resumeCard = NSView()
    private let resumeCommandLabel = NSTextField(labelWithString: "")

    private let actionsRow = NSStackView()
    private let primaryActionButton = HTActionButton(title: "Продолжить в HT ↵", role: .accent, cornerRadius: 7, horizontalPadding: 11, verticalPadding: 4)
    private let splitActionButton = HTActionButton(title: "В Split ⌘↵", role: .neutral, cornerRadius: 7, horizontalPadding: 9, verticalPadding: 4)
    private let parentAppButton = HTActionButton(title: "Исходное окно ⌥↵", role: .neutral, cornerRadius: 7, horizontalPadding: 9, verticalPadding: 4)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        setupUI()
        configure(item: nil)
        refreshTheme()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(item: RadarSessionItem?) {
        currentItem = item
        guard let item else {
            emptyLabel.isHidden = false
            contentStack.isHidden = true
            actionsRow.isHidden = true
            return
        }

        emptyLabel.isHidden = true
        contentStack.isHidden = false
        actionsRow.isHidden = false

        statusDot.status = SessionRadarRowCellView.dotStatus(for: item.status)
        agentChip.stringValue = " \(item.agentKind.displayName) "
        statusTextLabel.stringValue = item.status.russianLabel
        updatedLabel.stringValue = SessionRadarTimeFormatter.relativeShort(from: item.lastActivityAt)

        titleLabel.stringValue = item.title
        sourceValueLabel.stringValue = item.origin.fullSourceDescription

        let wsTitle = item.matchedWorkspaceName ?? item.workingDirectory.lastPathComponent
        if let branch = item.branchName, !branch.isEmpty {
            projectValueLabel.stringValue = "\(wsTitle) · \(branch)"
        } else {
            projectValueLabel.stringValue = wsTitle
        }
        cwdValueLabel.stringValue = Self.abbreviateHome(item.workingDirectory.path)
        cwdValueLabel.toolTip = item.workingDirectory.path

        let snippet = item.previewText ?? item.commandSummary ?? item.statusDetail
        if !snippet.isEmpty {
            contextSectionLabel.stringValue = item.previewText != nil ? "ПОСЛЕДНИЙ КОНТЕКСТ" : "СТАТУС / КОМАНДА"
            contextBodyLabel.stringValue = snippet
            contextSectionLabel.isHidden = false
            contextCard.isHidden = false
        } else {
            contextSectionLabel.isHidden = true
            contextCard.isHidden = true
        }

        if let resumeCmd = item.resumeCommand {
            resumeCommandLabel.stringValue = resumeCmd
            resumeCommandLabel.toolTip = resumeCmd
            resumeSectionLabel.isHidden = false
            resumeCard.isHidden = false
        } else {
            resumeSectionLabel.isHidden = true
            resumeCard.isHidden = true
        }

        switch item.origin {
        case .hammertimeBackground:
            primaryActionButton.title = "Перейти ↵"
            parentAppButton.isHidden = true
        case .externalProcess(_, _, let parentAppName, _):
            primaryActionButton.title = item.resumeCommand != nil ? "Подхватить в HT ↵" : "Терминал тут ↵"
            if let parentAppName, !parentAppName.isEmpty {
                parentAppButton.title = "В \(parentAppName) ⌥↵"
                parentAppButton.isHidden = false
            } else {
                parentAppButton.isHidden = true
            }
        case .recentHistory:
            primaryActionButton.title = "Продолжить в HT ↵"
            parentAppButton.isHidden = true
        case .persistentTerminal:
            primaryActionButton.title = item.primaryActionTitle + " ↵"
            parentAppButton.isHidden = true
        }

        refreshTheme()
    }

    func refreshTheme() {
        emptyLabel.textColor = HTColors.textTertiary
        statusDot.refreshTheme()
        agentChip.textColor = HTColors.accent
        agentChip.layer?.backgroundColor = HTColors.accent.withAlphaComponent(0.14).resolvedCGColor(in: agentChip)
        agentChip.layer?.borderColor = HTColors.accent.withAlphaComponent(0.35).resolvedCGColor(in: agentChip)
        statusTextLabel.textColor = HTColors.textSecondary
        updatedLabel.textColor = HTColors.textTertiary
        titleLabel.textColor = HTColors.textPrimary

        metaCard.layer?.backgroundColor = HTColors.islandSurface.withAlphaComponent(0.7).resolvedCGColor(in: metaCard)
        metaCard.layer?.borderColor = HTColors.hairline.resolvedCGColor(in: metaCard)
        for label in metaKeyLabels {
            label.textColor = HTColors.textTertiary
        }
        sourceValueLabel.textColor = HTColors.textPrimary
        projectValueLabel.textColor = HTColors.textPrimary
        cwdValueLabel.textColor = HTColors.textSecondary

        contextSectionLabel.textColor = HTColors.textTertiary
        contextCard.layer?.backgroundColor = HTColors.islandSurface.withAlphaComponent(0.6).resolvedCGColor(in: contextCard)
        contextCard.layer?.borderColor = HTColors.hairline.resolvedCGColor(in: contextCard)
        contextBodyLabel.textColor = HTColors.textPrimary

        resumeSectionLabel.textColor = HTColors.textTertiary
        resumeCard.layer?.backgroundColor = HTColors.canvasFrame.resolvedCGColor(in: resumeCard)
        resumeCard.layer?.borderColor = HTColors.hairline.resolvedCGColor(in: resumeCard)
        resumeCommandLabel.textColor = HTColors.textPrimary

        primaryActionButton.refreshTheme()
        splitActionButton.refreshTheme()
        parentAppButton.refreshTheme()
    }

    private func setupUI() {
        emptyLabel.font = .systemFont(ofSize: 12.5)
        emptyLabel.alignment = .center
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false

        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = 10
        contentStack.translatesAutoresizingMaskIntoConstraints = false

        statusRow.orientation = .horizontal
        statusRow.alignment = .centerY
        statusRow.spacing = 6
        statusRow.translatesAutoresizingMaskIntoConstraints = false

        agentChip.font = .systemFont(ofSize: 10, weight: .semibold)
        agentChip.wantsLayer = true
        agentChip.layer?.cornerRadius = 4
        agentChip.layer?.borderWidth = 1
        agentChip.translatesAutoresizingMaskIntoConstraints = false

        statusTextLabel.font = .systemFont(ofSize: 11, weight: .medium)
        statusTextLabel.translatesAutoresizingMaskIntoConstraints = false

        updatedLabel.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        updatedLabel.translatesAutoresizingMaskIntoConstraints = false

        let statusSpacer = NSView()
        statusSpacer.translatesAutoresizingMaskIntoConstraints = false
        statusSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        statusRow.addArrangedSubview(statusDot)
        statusRow.addArrangedSubview(agentChip)
        statusRow.addArrangedSubview(statusTextLabel)
        statusRow.addArrangedSubview(statusSpacer)
        statusRow.addArrangedSubview(updatedLabel)

        titleLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        titleLabel.maximumNumberOfLines = 2
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        // Meta card
        metaCard.wantsLayer = true
        metaCard.layer?.cornerRadius = 8
        metaCard.layer?.borderWidth = 1
        metaCard.translatesAutoresizingMaskIntoConstraints = false

        let metaGrid = NSStackView()
        metaGrid.orientation = .vertical
        metaGrid.alignment = .leading
        metaGrid.spacing = 5
        metaGrid.translatesAutoresizingMaskIntoConstraints = false

        sourceValueLabel.font = .systemFont(ofSize: 11.5, weight: .medium)
        sourceValueLabel.lineBreakMode = .byTruncatingTail
        projectValueLabel.font = .systemFont(ofSize: 11.5, weight: .medium)
        projectValueLabel.lineBreakMode = .byTruncatingTail
        cwdValueLabel.font = .monospacedSystemFont(ofSize: 10.5, weight: .regular)
        cwdValueLabel.lineBreakMode = .byTruncatingMiddle
        cwdValueLabel.isSelectable = true

        let valueLabels = [sourceValueLabel, projectValueLabel, cwdValueLabel]
        for (keyLabel, valLabel) in zip(metaKeyLabels, valueLabels) {
            keyLabel.font = .systemFont(ofSize: 10.5, weight: .medium)
            keyLabel.translatesAutoresizingMaskIntoConstraints = false
            keyLabel.widthAnchor.constraint(equalToConstant: 60).isActive = true
            valLabel.translatesAutoresizingMaskIntoConstraints = false
            let row = NSStackView(views: [keyLabel, valLabel])
            row.orientation = .horizontal
            row.alignment = .firstBaseline
            row.spacing = 8
            row.translatesAutoresizingMaskIntoConstraints = false
            metaGrid.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: metaGrid.widthAnchor).isActive = true
        }
        metaCard.addSubview(metaGrid)
        NSLayoutConstraint.activate([
            metaGrid.topAnchor.constraint(equalTo: metaCard.topAnchor, constant: 8),
            metaGrid.bottomAnchor.constraint(equalTo: metaCard.bottomAnchor, constant: -8),
            metaGrid.leadingAnchor.constraint(equalTo: metaCard.leadingAnchor, constant: 10),
            metaGrid.trailingAnchor.constraint(equalTo: metaCard.trailingAnchor, constant: -10),
        ])

        // Context card
        contextSectionLabel.font = .systemFont(ofSize: 9.5, weight: .semibold)
        contextSectionLabel.translatesAutoresizingMaskIntoConstraints = false

        contextCard.wantsLayer = true
        contextCard.layer?.cornerRadius = 8
        contextCard.layer?.borderWidth = 1
        contextCard.translatesAutoresizingMaskIntoConstraints = false

        contextBodyLabel.font = .systemFont(ofSize: 11.5, weight: .regular)
        contextBodyLabel.maximumNumberOfLines = 4
        contextBodyLabel.lineBreakMode = .byTruncatingTail
        contextBodyLabel.translatesAutoresizingMaskIntoConstraints = false
        contextCard.addSubview(contextBodyLabel)
        NSLayoutConstraint.activate([
            contextBodyLabel.topAnchor.constraint(equalTo: contextCard.topAnchor, constant: 8),
            contextBodyLabel.bottomAnchor.constraint(equalTo: contextCard.bottomAnchor, constant: -8),
            contextBodyLabel.leadingAnchor.constraint(equalTo: contextCard.leadingAnchor, constant: 10),
            contextBodyLabel.trailingAnchor.constraint(equalTo: contextCard.trailingAnchor, constant: -10),
        ])

        // Resume command card
        resumeSectionLabel.font = .systemFont(ofSize: 9.5, weight: .semibold)
        resumeSectionLabel.translatesAutoresizingMaskIntoConstraints = false

        resumeCard.wantsLayer = true
        resumeCard.layer?.cornerRadius = 7
        resumeCard.layer?.borderWidth = 1
        resumeCard.translatesAutoresizingMaskIntoConstraints = false

        resumeCommandLabel.font = .monospacedSystemFont(ofSize: 11, weight: .medium)
        resumeCommandLabel.lineBreakMode = .byTruncatingMiddle
        resumeCommandLabel.isSelectable = true
        resumeCommandLabel.translatesAutoresizingMaskIntoConstraints = false
        resumeCard.addSubview(resumeCommandLabel)
        NSLayoutConstraint.activate([
            resumeCommandLabel.topAnchor.constraint(equalTo: resumeCard.topAnchor, constant: 7),
            resumeCommandLabel.bottomAnchor.constraint(equalTo: resumeCard.bottomAnchor, constant: -7),
            resumeCommandLabel.leadingAnchor.constraint(equalTo: resumeCard.leadingAnchor, constant: 10),
            resumeCommandLabel.trailingAnchor.constraint(equalTo: resumeCard.trailingAnchor, constant: -10),
        ])

        contentStack.addArrangedSubview(statusRow)
        contentStack.addArrangedSubview(titleLabel)
        contentStack.addArrangedSubview(metaCard)
        contentStack.addArrangedSubview(contextSectionLabel)
        contentStack.addArrangedSubview(contextCard)
        contentStack.addArrangedSubview(resumeSectionLabel)
        contentStack.addArrangedSubview(resumeCard)

        contentStack.setCustomSpacing(4, after: contextSectionLabel)
        contentStack.setCustomSpacing(4, after: resumeSectionLabel)

        primaryActionButton.target = self
        primaryActionButton.action = #selector(primaryTapped)
        splitActionButton.target = self
        splitActionButton.action = #selector(splitTapped)
        parentAppButton.target = self
        parentAppButton.action = #selector(parentAppTapped)

        actionsRow.orientation = .horizontal
        actionsRow.alignment = .centerY
        actionsRow.spacing = 6
        actionsRow.translatesAutoresizingMaskIntoConstraints = false
        actionsRow.addArrangedSubview(primaryActionButton)
        actionsRow.addArrangedSubview(splitActionButton)
        actionsRow.addArrangedSubview(parentAppButton)

        addSubview(emptyLabel)
        addSubview(contentStack)
        addSubview(actionsRow)

        NSLayoutConstraint.activate([
            emptyLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            contentStack.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            contentStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            contentStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            contentStack.bottomAnchor.constraint(lessThanOrEqualTo: actionsRow.topAnchor, constant: -12),

            statusRow.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            titleLabel.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            metaCard.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            contextCard.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            resumeCard.widthAnchor.constraint(equalTo: contentStack.widthAnchor),

            actionsRow.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            actionsRow.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -14),
            actionsRow.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
        ])
    }

    @objc private func primaryTapped() {
        guard let item = currentItem else { return }
        onContinue?(item)
    }

    @objc private func splitTapped() {
        guard let item = currentItem else { return }
        onContinueInSplit?(item)
    }

    @objc private func parentAppTapped() {
        guard let item = currentItem else { return }
        onFocusParentApp?(item)
    }

    private static func abbreviateHome(_ path: String) -> String {
        let home = NSHomeDirectory()
        if path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }
}

private enum SessionRadarTimeFormatter {
    static func relativeShort(from date: Date, now: Date = Date()) -> String {
        let delta = max(0, Int(now.timeIntervalSince(date)))
        if delta < 45 { return "сейчас" }
        let minutes = delta / 60
        if minutes < 60 { return "\(minutes)м" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours)ч" }
        let days = hours / 24
        return "\(days)д"
    }
}
