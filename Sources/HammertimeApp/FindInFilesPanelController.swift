import AppKit
import HammertimeCore

@MainActor
final class FindInFilesPanelController: NSWindowController, NSWindowDelegate, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate, HTThemeRefreshable {
    var onSelectMatch: ((ProjectSearchMatch) -> Void)?

    private let titleLabel = NSTextField(labelWithString: "Find in Files (Cmd+Shift+F)")
    private let countLabel = NSTextField(labelWithString: "")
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
    private let emptyLabel = NSTextField(labelWithString: "Type to search in project files")
    private let scrollView = NSScrollView()
    private let tableView = NSTableView()

    private let searchService = RipgrepSearchService()
    private var rootURL: URL?
    private var ignoredDirectories: [String] = []
    private var results: [ProjectSearchMatch] = []
    private var searchTask: Task<Void, Never>?

    init() {
        let panel = FindInFilesPanel(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 460),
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
        relativeTo parentWindow: NSWindow?,
        rootURL: URL?,
        ignoredDirectories: [String]
    ) {
        let normalizedRoot = rootURL?.standardizedFileURL
        let rootChanged = self.rootURL != normalizedRoot
        self.rootURL = normalizedRoot
        self.ignoredDirectories = ignoredDirectories

        searchField.placeholderString = normalizedRoot == nil
            ? "Open a project folder first..."
            : "Search text or regex in project files..."

        if rootChanged {
            results = []
            tableView.reloadData()
        }

        refreshTheme()
        positionPanel(relativeTo: parentWindow)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(searchField)

        if !searchField.stringValue.isEmpty {
            searchField.selectText(nil)
        }

        scheduleSearch(debounce: false)
    }

    func refreshTheme() {
        titleLabel.textColor = HTColors.textSecondary
        countLabel.textColor = HTColors.textSecondary
        closeButton.applyAppearance()
        searchField.textColor = HTColors.textPrimary
        emptyLabel.textColor = HTColors.textSecondary
        refreshHTThemeHierarchy(in: window?.contentView)
        if !results.isEmpty {
            let selected = tableView.selectedRowIndexes
            tableView.reloadData()
            if !selected.isEmpty {
                tableView.selectRowIndexes(selected, byExtendingSelection: false)
            }
        }
    }

    func closePanel() {
        searchTask?.cancel()
        searchTask = nil
        window?.orderOut(nil)
    }

    func windowDidResignKey(_ notification: Notification) {
        closePanel()
    }

    func controlTextDidChange(_ obj: Notification) {
        scheduleSearch(debounce: true)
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
        results.count
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        HTRoundedSelectionRowView()
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard results.indices.contains(row) else { return nil }
        let match = results[row]
        let id = NSUserInterfaceItemIdentifier("FindInFilesCell")
        let cell = (tableView.makeView(withIdentifier: id, owner: self) as? FindInFilesResultCellView)
            ?? FindInFilesResultCellView(identifier: id)
        cell.configure(match: match)
        return cell
    }

    @objc private func tableDoubleClicked() {
        let row = tableView.clickedRow
        guard results.indices.contains(row) else { return }
        openMatch(at: row)
    }

    private func setupUI(in panel: NSPanel) {
        let container = HTHudPanelContainerView()
        panel.contentView = container

        titleLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        titleLabel.textColor = HTColors.textSecondary
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        countLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        countLabel.textColor = HTColors.textSecondary
        countLabel.alignment = .right
        countLabel.translatesAutoresizingMaskIntoConstraints = false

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

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("FindResultColumn"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.rowHeight = 42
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

        container.addSubview(titleLabel)
        container.addSubview(countLabel)
        container.addSubview(closeButton)
        container.addSubview(searchField)
        container.addSubview(separator)
        container.addSubview(scrollView)
        container.addSubview(emptyLabel)

        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: container.topAnchor, constant: HTDesignTokens.Spacing.sm),
            titleLabel.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 14),

            closeButton.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            closeButton.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -10),
            closeButton.widthAnchor.constraint(equalToConstant: 22),
            closeButton.heightAnchor.constraint(equalToConstant: 22),

            countLabel.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            countLabel.leadingAnchor.constraint(greaterThanOrEqualTo: titleLabel.trailingAnchor, constant: HTDesignTokens.Spacing.sm),
            countLabel.trailingAnchor.constraint(equalTo: closeButton.leadingAnchor, constant: -6),

            searchField.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 6),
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

    private func scheduleSearch(debounce: Bool) {
        searchTask?.cancel()

        guard let rootURL else {
            results = []
            countLabel.stringValue = ""
            emptyLabel.stringValue = "Open a project folder first"
            emptyLabel.isHidden = false
            tableView.reloadData()
            return
        }

        let query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            results = []
            countLabel.stringValue = ""
            emptyLabel.stringValue = "Type to search in project files"
            emptyLabel.isHidden = false
            tableView.reloadData()
            return
        }

        let ignored = ignoredDirectories
        let service = searchService
        countLabel.stringValue = "Searching..."

        searchTask = Task { [weak self] in
            if debounce {
                try? await Task.sleep(for: .milliseconds(150))
            }
            guard !Task.isCancelled, let self else { return }

            do {
                let matches = try await service.search(
                    query: query,
                    in: rootURL,
                    ignoredDirectories: ignored
                )
                guard !Task.isCancelled else { return }
                self.results = matches
                self.countLabel.stringValue = matches.isEmpty ? "0 matches" : "\(matches.count) matches"
                self.emptyLabel.stringValue = "No matches found"
                self.emptyLabel.isHidden = !matches.isEmpty
                self.tableView.reloadData()
                if !matches.isEmpty {
                    self.tableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
                    self.tableView.scrollRowToVisible(0)
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                self.results = []
                self.countLabel.stringValue = ""
                self.emptyLabel.stringValue = error.localizedDescription
                self.emptyLabel.isHidden = false
                self.tableView.reloadData()
            }
        }
    }

    private func moveSelection(delta: Int) {
        guard !results.isEmpty else { return }
        let current = tableView.selectedRow
        let next = current < 0 ? 0 : max(0, min(results.count - 1, current + delta))
        tableView.selectRowIndexes(IndexSet(integer: next), byExtendingSelection: false)
        tableView.scrollRowToVisible(next)
    }

    private func confirmSelection() {
        let row = tableView.selectedRow
        let targetRow = row >= 0 ? row : 0
        guard results.indices.contains(targetRow) else { return }
        openMatch(at: targetRow)
    }

    private func openMatch(at row: Int) {
        let match = results[row]
        closePanel()
        onSelectMatch?(match)
    }
    @objc private func closeButtonTapped() {
        closePanel()
    }
}

@MainActor
private final class FindInFilesPanel: NSPanel {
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
private final class FindInFilesResultCellView: NSView, HTThemeRefreshable {
    private let locationLabel = NSTextField(labelWithString: "")
    private let snippetLabel = NSTextField(labelWithString: "")

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier

        locationLabel.font = .systemFont(ofSize: 11.5, weight: .medium)
        locationLabel.textColor = HTColors.textPrimary
        locationLabel.lineBreakMode = .byTruncatingMiddle
        locationLabel.translatesAutoresizingMaskIntoConstraints = false
        locationLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        snippetLabel.font = .monospacedSystemFont(ofSize: 11.5, weight: .regular)
        snippetLabel.textColor = HTColors.textSecondary
        snippetLabel.lineBreakMode = .byTruncatingTail
        snippetLabel.translatesAutoresizingMaskIntoConstraints = false
        snippetLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        addSubview(locationLabel)
        addSubview(snippetLabel)

        NSLayoutConstraint.activate([
            locationLabel.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            locationLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            locationLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),

            snippetLabel.topAnchor.constraint(equalTo: locationLabel.bottomAnchor, constant: 2),
            snippetLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            snippetLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(match: ProjectSearchMatch) {
        locationLabel.stringValue = "\(match.relativePath):\(match.line)"
        snippetLabel.stringValue = match.lineText.trimmingCharacters(in: .whitespacesAndNewlines)
        refreshTheme()
    }

    func refreshTheme() {
        locationLabel.textColor = HTColors.textPrimary
        snippetLabel.textColor = HTColors.textSecondary
    }
}
