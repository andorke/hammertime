import AppKit
import HammertimeCore

@MainActor
enum GitLogRevisionAction {
    case checkoutRevision(String)
    case createBranch(commitHash: String)
    case createTag(commitHash: String)
    case cherryPick(String)
    case revertCommit(String)
    case resetBranch(commitHash: String, mode: GitResetMode)
    case compareRevisions(olderHash: String, newerHash: String)
    case showDiffWithLocal(String)
    case copyHash(String)
    case createWorktree(commitHash: String)
}

@MainActor
final class GitLogTableViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate, NSTextFieldDelegate, HTThemeRefreshable {
    var onFilterChanged: ((GitLogFilter) -> Void)?
    var onSelectionChanged: (([String]) -> Void)?
    var onNeedMetadataForHashes: (([String]) -> Void)?
    var onToggleCollapseEdge: ((Int, Int) -> Void)?
    var onExpandAllBranches: (() -> Void)?
    var onRevisionAction: ((GitLogRevisionAction) -> Void)?
    var onClickOverlayWIP: ((GitLogOverlayNode) -> Void)?
    var onRequestRefresh: (() -> Void)?
    var onToggleBranchesPanel: (() -> Void)?
    var onToggleDiffPreview: (() -> Void)?
    var onToggleMaximize: (() -> Void)?
    var onCloseDock: (() -> Void)?
    var onShowDiffForCurrentSelection: (() -> Void)?
    var supportsWorktreeActions: Bool = false

    private let filterBar = NSView()
    private let searchField = NSTextField()
    private let matchCaseButton = HTPillButton(title: "Aa", fontSize: 10.5, cornerRadius: 4, horizontalPadding: 5, verticalPadding: 1, toolTip: "Match Case")
    private let regexButton = HTPillButton(title: ".*", fontSize: 10.5, cornerRadius: 4, horizontalPadding: 5, verticalPadding: 1, toolTip: "Regex")
    private let branchFilterButton = HTPillButton(title: "Branch ▾", fontSize: 11, cornerRadius: 5, horizontalPadding: 7, verticalPadding: 2)
    private let userFilterButton = HTPillButton(title: "User ▾", fontSize: 11, cornerRadius: 5, horizontalPadding: 7, verticalPadding: 2)
    private let dateFilterButton = HTPillButton(title: "Date ▾", fontSize: 11, cornerRadius: 5, horizontalPadding: 7, verticalPadding: 2)
    private let pathFilterButton = HTPillButton(title: "Paths ▾", fontSize: 11, cornerRadius: 5, horizontalPadding: 7, verticalPadding: 2)
    private let graphModeButton = HTPillButton(title: "Graph ▾", fontSize: 11, cornerRadius: 5, horizontalPadding: 7, verticalPadding: 2)
    private let isoScopeButton = HTPillButton(title: "All ▾", fontSize: 11, cornerRadius: 5, horizontalPadding: 7, verticalPadding: 2, toolTip: "Filter Worktrees vs Local")
    private let clearFiltersButton = HTPillButton(title: "Clear", fontSize: 10.5, cornerRadius: 4, horizontalPadding: 6, verticalPadding: 1)

    // Action buttons on right of toolbar
    private let backButton = HTHoverButton(symbolName: "chevron.left", toolTip: "Back in Navigation History (⌘[)")
    private let forwardButton = HTHoverButton(symbolName: "chevron.right", toolTip: "Forward in Navigation History (⌘])")
    private let branchesToggleButton = HTHoverButton(symbolName: "sidebar.left", toolTip: "Toggle Branches Panel")
    private let refreshButton = HTHoverButton(symbolName: "arrow.clockwise", toolTip: "Refresh Git Log")
    private let cherryPickButton = HTHoverButton(symbolName: "arrow.branch", toolTip: "Cherry-Pick Selected Commit")
    private let focusHeadButton = HTHoverButton(symbolName: "scope", toolTip: "Focus on HEAD")
    private let goToRefButton = HTHoverButton(symbolName: "magnifyingglass.circle", toolTip: "Go to Hash / Branch / Tag")
    private let eyeSettingsButton = HTHoverButton(symbolName: "eye", toolTip: "Presentation Settings")
    private let diffPreviewButton = HTHoverButton(symbolName: "rectangle.split.2x1", toolTip: "Toggle Diff Preview")
    private let maximizeButton = HTHoverButton(symbolName: "arrow.up.left.and.arrow.down.right", toolTip: "Maximize / Restore Git Log")
    private let closeButton = HTHoverButton(symbolName: "chevron.down", toolTip: "Collapse Git Log Dock")

    private let separator = HTHairlineView(orientation: .horizontal)
    private let scrollView = NSScrollView()
    private let tableView = GitLogNavigationTableView()
    private let emptyLabel = NSTextField(labelWithString: "")

    private var commitColumn: NSTableColumn!
    private var authorColumn: NSTableColumn!
    private var dateColumn: NSTableColumn!
    private var hashColumn: NSTableColumn!

    private var generator: GitGraphPrintElementGenerator?
    private var filter = GitLogFilter()
    private var inventory: GitLogBranchInventory = .empty
    private var branchAnnotations: [String: GitLogBranchAnnotation] = [:]
    private var presentationOptions = GitLogLabelPresentationOptions()
    private var showLongEdges = false
    private var preferCommitDate = false
    private var showAuthorColumn = true
    private var showDateColumn = true
    private var showHashColumn = true
    private var selectedBranchColorId: Int? = nil

    // Navigation history (Back / Forward)
    private var navHistory: [String] = []
    private var navHistoryIndex: Int = -1
    private var isNavigatingHistory = false

    // Lazy metadata request throttle
    private var requestedMetadataHashes: Set<String> = []
    private var textFilterDebounce: DispatchWorkItem?
    private let relativeDateFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        return f
    }()

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 700, height: 320))
        root.wantsLayer = true
        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        setupFilterBar()
        setupTable()
        refreshTheme()
    }

    private func setupFilterBar() {
        filterBar.translatesAutoresizingMaskIntoConstraints = false

        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.placeholderString = "Text or hash (⌘L)"
        searchField.font = HTTypography.caption
        searchField.isBordered = true
        searchField.isBezeled = true
        searchField.bezelStyle = .roundedBezel
        searchField.focusRingType = .none
        searchField.delegate = self

        matchCaseButton.target = self
        matchCaseButton.action = #selector(toggleMatchCase)
        regexButton.target = self
        regexButton.action = #selector(toggleRegex)

        branchFilterButton.target = self
        branchFilterButton.action = #selector(showBranchFilterMenu(_:))
        userFilterButton.target = self
        userFilterButton.action = #selector(showUserFilterMenu(_:))
        dateFilterButton.target = self
        dateFilterButton.action = #selector(showDateFilterMenu(_:))
        pathFilterButton.target = self
        pathFilterButton.action = #selector(promptPathFilter)
        graphModeButton.target = self
        graphModeButton.action = #selector(showGraphModeMenu(_:))
        isoScopeButton.target = self
        isoScopeButton.action = #selector(showIsolationScopeMenu(_:))
        isoScopeButton.isHidden = true
        clearFiltersButton.target = self
        clearFiltersButton.action = #selector(clearAllFilters)
        clearFiltersButton.isHidden = true

        backButton.target = self
        backButton.action = #selector(navigateBack)
        forwardButton.target = self
        forwardButton.action = #selector(navigateForward)
        branchesToggleButton.target = self
        branchesToggleButton.action = #selector(toggleBranchesTapped)
        refreshButton.target = self
        refreshButton.action = #selector(refreshTapped)
        cherryPickButton.target = self
        cherryPickButton.action = #selector(cherryPickToolbarTapped)
        focusHeadButton.target = self
        focusHeadButton.action = #selector(focusHeadTapped)
        goToRefButton.target = self
        goToRefButton.action = #selector(promptGoToRef)
        eyeSettingsButton.target = self
        eyeSettingsButton.action = #selector(showPresentationMenu(_:))
        diffPreviewButton.target = self
        diffPreviewButton.action = #selector(toggleDiffPreviewTapped)
        maximizeButton.target = self
        maximizeButton.action = #selector(toggleMaximizeTapped)
        closeButton.target = self
        closeButton.action = #selector(closeDockTapped)

        let leftStack = NSStackView(views: [
            branchesToggleButton,
            searchField,
            matchCaseButton,
            regexButton,
            branchFilterButton,
            userFilterButton,
            dateFilterButton,
            pathFilterButton,
            graphModeButton,
            isoScopeButton,
            clearFiltersButton,
        ])
        leftStack.orientation = .horizontal
        leftStack.alignment = .centerY
        leftStack.spacing = 4
        leftStack.translatesAutoresizingMaskIntoConstraints = false

        let rightStack = NSStackView(views: [
            backButton,
            forwardButton,
            cherryPickButton,
            focusHeadButton,
            goToRefButton,
            refreshButton,
            eyeSettingsButton,
            diffPreviewButton,
            maximizeButton,
            closeButton,
        ])
        rightStack.orientation = .horizontal
        rightStack.alignment = .centerY
        rightStack.spacing = 2
        rightStack.translatesAutoresizingMaskIntoConstraints = false

        for btn in [branchesToggleButton, backButton, forwardButton, cherryPickButton, focusHeadButton, goToRefButton, refreshButton, eyeSettingsButton, diffPreviewButton, maximizeButton, closeButton] {
            btn.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                btn.widthAnchor.constraint(equalToConstant: 22),
                btn.heightAnchor.constraint(equalToConstant: 22),
            ])
        }

        filterBar.addSubview(leftStack)
        filterBar.addSubview(rightStack)
        separator.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(filterBar)
        view.addSubview(separator)

        NSLayoutConstraint.activate([
            filterBar.topAnchor.constraint(equalTo: view.topAnchor),
            filterBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            filterBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            filterBar.heightAnchor.constraint(equalToConstant: 32),

            searchField.widthAnchor.constraint(greaterThanOrEqualToConstant: 120),
            searchField.widthAnchor.constraint(lessThanOrEqualToConstant: 185),
            searchField.heightAnchor.constraint(equalToConstant: 22),

            leftStack.leadingAnchor.constraint(equalTo: filterBar.leadingAnchor, constant: 6),
            leftStack.centerYAnchor.constraint(equalTo: filterBar.centerYAnchor),
            leftStack.trailingAnchor.constraint(lessThanOrEqualTo: rightStack.leadingAnchor, constant: -6),

            rightStack.trailingAnchor.constraint(equalTo: filterBar.trailingAnchor, constant: -6),
            rightStack.centerYAnchor.constraint(equalTo: filterBar.centerYAnchor),

            separator.topAnchor.constraint(equalTo: filterBar.bottomAnchor),
            separator.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])

        updateFilterButtonTitles()
        updateNavButtons()
    }

    private func setupTable() {
        commitColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("Commit"))
        commitColumn.title = "Commit"
        commitColumn.minWidth = 220
        commitColumn.width = 460
        commitColumn.resizingMask = [.autoresizingMask, .userResizingMask]

        authorColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("Author"))
        authorColumn.title = "Author"
        authorColumn.minWidth = 70
        authorColumn.width = 115
        authorColumn.resizingMask = .userResizingMask

        dateColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("Date"))
        dateColumn.title = "Date"
        dateColumn.minWidth = 65
        dateColumn.width = 86
        dateColumn.resizingMask = .userResizingMask

        hashColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("Hash"))
        hashColumn.title = "Hash"
        hashColumn.minWidth = 58
        hashColumn.width = 66
        hashColumn.resizingMask = .userResizingMask

        tableView.addTableColumn(commitColumn)
        tableView.addTableColumn(authorColumn)
        tableView.addTableColumn(dateColumn)
        tableView.addTableColumn(hashColumn)
        tableView.rowHeight = GitLogGeometry.defaultRowHeight
        tableView.intercellSpacing = NSSize(width: 0, height: 0)
        tableView.allowsMultipleSelection = true
        tableView.allowsEmptySelection = true
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.backgroundColor = .clear
        tableView.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        tableView.dataSource = self
        tableView.delegate = self

        tableView.onGoToParent = { [weak self] in self?.navigateToParent() }
        tableView.onGoToChild = { [weak self] in self?.navigateToChild() }
        tableView.onFocusSearch = { [weak self] in self?.focusSearchField() }
        tableView.onReturnKey = { [weak self] in self?.onShowDiffForCurrentSelection?() }
        tableView.onNavigateBack = { [weak self] in self?.navigateBack() }
        tableView.onNavigateForward = { [weak self] in self?.navigateForward() }

        let contextMenu = NSMenu()
        contextMenu.delegate = self
        tableView.menu = contextMenu

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.documentView = tableView

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(scrollViewBoundsChanged),
            name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView
        )
        scrollView.contentView.postsBoundsChangedNotifications = true

        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyLabel.font = HTTypography.body
        emptyLabel.alignment = .center
        emptyLabel.isHidden = true

        view.addSubview(scrollView)
        view.addSubview(emptyLabel)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: separator.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            emptyLabel.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
        ])
    }

    // MARK: - Public Updates

    func update(
        visibleGraph: GitVisibleGraph,
        inventory: GitLogBranchInventory,
        filter: GitLogFilter,
        branchAnnotations: [String: GitLogBranchAnnotation],
        emptyMessage: String? = nil,
        preserveSelectedHashes: [String]? = nil
    ) {
        self.inventory = inventory
        self.filter = filter
        self.branchAnnotations = branchAnnotations
        self.generator = GitGraphPrintElementGenerator(visibleGraph: visibleGraph, showLongEdges: showLongEdges)
        self.requestedMetadataHashes.removeAll(keepingCapacity: true)

        isoScopeButton.isHidden = branchAnnotations.isEmpty && filter.isolationScope == .all
        updateFilterButtonTitles()
        tableView.reloadData()

        if visibleGraph.rowCount == 0 {
            emptyLabel.stringValue = emptyMessage ?? (filter.isEmpty ? "No commits in this repository." : "No commits match the active filters.")
            emptyLabel.isHidden = false
        } else {
            emptyLabel.isHidden = true
            if let preserve = preserveSelectedHashes, !preserve.isEmpty {
                let rows = preserve.compactMap { visibleGraph.rowIndex(forCommitHash: $0) }
                if !rows.isEmpty {
                    tableView.selectRowIndexes(IndexSet(rows), byExtendingSelection: false)
                }
            } else if tableView.selectedRowIndexes.isEmpty {
                let initialRow = visibleGraph.headRowIndex() ?? 0
                if initialRow < visibleGraph.rowCount {
                    tableView.selectRowIndexes(IndexSet(integer: initialRow), byExtendingSelection: false)
                }
            }
            requestVisibleMissingMetadata()
        }
    }

    func setPanelToggles(branchesVisible: Bool, diffPreviewVisible: Bool, isMaximized: Bool) {
        branchesToggleButton.isActiveState = branchesVisible
        diffPreviewButton.isActiveState = diffPreviewVisible
        maximizeButton.isActiveState = isMaximized
    }

    func focusTable() {
        view.window?.makeFirstResponder(tableView)
    }

    func focusSearchField() {
        view.window?.makeFirstResponder(searchField)
        searchField.selectText(nil)
    }

    func selectAndScroll(toCommitHash hash: String) -> Bool {
        guard let vis = generator?.visibleGraph else { return false }
        if let row = vis.rowIndex(forCommitHash: hash) {
            selectRow(row, recordHistory: true)
            return true
        }
        // Prefix lookup
        let lowered = hash.lowercased()
        for row in 0..<vis.rowCount {
            if let c = vis.commit(atRow: row), c.hash.lowercased().hasPrefix(lowered) {
                selectRow(row, recordHistory: true)
                return true
            }
        }
        return false
    }

    func refreshVisibleRowsForMetadataUpdate(visibleGraph: GitVisibleGraph) {
        self.generator = GitGraphPrintElementGenerator(visibleGraph: visibleGraph, showLongEdges: showLongEdges)
        let visibleRange = tableView.rows(in: tableView.visibleRect)
        if visibleRange.length > 0 {
            let rowSet = IndexSet(integersIn: visibleRange.location..<(visibleRange.location + visibleRange.length))
            let colSet = IndexSet(integersIn: 0..<tableView.numberOfColumns)
            tableView.reloadData(forRowIndexes: rowSet, columnIndexes: colSet)
        }
    }

    func refreshTheme() {
        view.layer?.backgroundColor = HTColors.islandSurface.resolvedCGColor(in: view)
        separator.refreshTheme()
        emptyLabel.textColor = HTColors.textTertiary
        for btn in [matchCaseButton, regexButton, branchFilterButton, userFilterButton, dateFilterButton, pathFilterButton, graphModeButton, isoScopeButton, clearFiltersButton] {
            btn.refreshTheme()
        }
        tableView.reloadData()
    }

    // MARK: - Navigation

    private func selectRow(_ row: Int, recordHistory: Bool) {
        guard let vis = generator?.visibleGraph, row >= 0, row < vis.rowCount else { return }
        if recordHistory, let hash = vis.commit(atRow: row)?.hash {
            pushHistory(hash: hash)
        }
        tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        tableView.scrollRowToVisible(row)
        notifySelectionChanged()
    }

    private func pushHistory(hash: String) {
        guard !isNavigatingHistory else { return }
        if navHistoryIndex >= 0 && navHistoryIndex < navHistory.count && navHistory[navHistoryIndex] == hash {
            return
        }
        if navHistoryIndex + 1 < navHistory.count {
            navHistory.removeSubrange((navHistoryIndex + 1)..<navHistory.count)
        }
        navHistory.append(hash)
        if navHistory.count > 100 {
            navHistory.removeFirst()
        }
        navHistoryIndex = navHistory.count - 1
        updateNavButtons()
    }

    @objc private func navigateBack() {
        guard navHistoryIndex > 0 else { return }
        navHistoryIndex -= 1
        let target = navHistory[navHistoryIndex]
        isNavigatingHistory = true
        _ = selectAndScroll(toCommitHash: target)
        isNavigatingHistory = false
        updateNavButtons()
    }

    @objc private func navigateForward() {
        guard navHistoryIndex + 1 < navHistory.count else { return }
        navHistoryIndex += 1
        let target = navHistory[navHistoryIndex]
        isNavigatingHistory = true
        _ = selectAndScroll(toCommitHash: target)
        isNavigatingHistory = false
        updateNavButtons()
    }

    private func updateNavButtons() {
        backButton.isEnabled = navHistoryIndex > 0
        forwardButton.isEnabled = navHistoryIndex + 1 < navHistory.count
    }

    private func navigateToParent() {
        let row = tableView.selectedRow
        guard row >= 0, let parent = generator?.visibleGraph.parentRow(of: row) else { return }
        selectRow(parent, recordHistory: true)
    }

    private func navigateToChild() {
        let row = tableView.selectedRow
        guard row >= 0, let child = generator?.visibleGraph.childRow(of: row) else { return }
        selectRow(child, recordHistory: true)
    }

    @objc private func focusHeadTapped() {
        guard let headRow = generator?.visibleGraph.headRowIndex() else { return }
        selectRow(headRow, recordHistory: true)
    }

    @objc private func promptGoToRef() {
        guard let input = HammertimeNamePrompt.run(
            title: "Go to Hash, Branch, or Tag",
            subtitle: "Enter a full/short commit SHA, branch name, or tag:",
            placeholder: "e.g. HEAD, main, a94c2e1",
            confirmTitle: "Go",
            relativeTo: view.window
        ), let vis = generator?.visibleGraph else { return }
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let permIdx = vis.permanentGraph.nodeIndex(forRefName: trimmed),
           let row = vis.permanentIndexToRow[permIdx] {
            selectRow(row, recordHistory: true)
        } else {
            _ = selectAndScroll(toCommitHash: trimmed)
        }
    }

    // MARK: - Filters & Presentation Actions

    func controlTextDidChange(_ obj: Notification) {
        textFilterDebounce?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.filter.text = self.searchField.stringValue
            self.emitFilterChanged()
        }
        textFilterDebounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14, execute: work)
    }

    @objc private func toggleMatchCase() {
        filter.matchCase.toggle()
        emitFilterChanged()
    }

    @objc private func toggleRegex() {
        filter.isRegex.toggle()
        emitFilterChanged()
    }

    @objc private func clearAllFilters() {
        filter.text = ""
        filter.branch = nil
        filter.user = nil
        filter.dateRange = .all
        filter.paths = []
        filter.isolationScope = .all
        searchField.stringValue = ""
        emitFilterChanged()
    }

    @objc private func showBranchFilterMenu(_ sender: NSView) {
        let menu = NSMenu()
        let allItem = NSMenuItem(title: "All Branches", action: #selector(pickBranchFilter(_:)), keyEquivalent: "")
        allItem.target = self
        allItem.representedObject = nil
        allItem.state = filter.branch == nil ? .on : .off
        menu.addItem(allItem)

        let headItem = NSMenuItem(title: "HEAD", action: #selector(pickBranchFilter(_:)), keyEquivalent: "")
        headItem.target = self
        headItem.representedObject = "HEAD"
        headItem.state = filter.branch == "HEAD" ? .on : .off
        menu.addItem(headItem)

        if !inventory.localBranches.isEmpty {
            menu.addItem(.separator())
            for branch in inventory.localBranches.prefix(25) {
                let item = NSMenuItem(title: branch.name, action: #selector(pickBranchFilter(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = branch.name
                item.state = filter.branch == branch.name ? .on : .off
                menu.addItem(item)
            }
        }

        menu.addItem(.separator())
        let rangeItem = NSMenuItem(title: "Custom Branch or Range (A..B)…", action: #selector(promptCustomBranchFilter), keyEquivalent: "")
        rangeItem.target = self
        menu.addItem(rangeItem)

        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 2), in: sender)
    }

    @objc private func pickBranchFilter(_ sender: NSMenuItem) {
        filter.branch = sender.representedObject as? String
        emitFilterChanged()
    }

    @objc private func promptCustomBranchFilter() {
        guard let value = HammertimeNamePrompt.run(
            title: "Filter by Branch or Range",
            subtitle: "Enter a branch name or revision range (e.g. main..feature/foo):",
            placeholder: "main..HEAD",
            confirmTitle: "Apply",
            initialValue: filter.branch ?? "",
            allowEmpty: true,
            relativeTo: view.window
        ) else { return }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        filter.branch = trimmed.isEmpty ? nil : trimmed
        emitFilterChanged()
    }

    @objc private func showUserFilterMenu(_ sender: NSView) {
        let menu = NSMenu()
        let allItem = NSMenuItem(title: "All Users", action: #selector(pickUserFilter(_:)), keyEquivalent: "")
        allItem.target = self
        allItem.representedObject = nil
        allItem.state = filter.user == nil ? .on : .off
        menu.addItem(allItem)

        let meItem = NSMenuItem(title: "me", action: #selector(pickUserFilter(_:)), keyEquivalent: "")
        meItem.target = self
        meItem.representedObject = "me"
        meItem.state = filter.user == "me" ? .on : .off
        menu.addItem(meItem)

        if let commits = generator?.visibleGraph.permanentGraph.commits {
            var authors: [String] = []
            var seen = Set<String>()
            for c in commits.prefix(2000) where !c.authorName.isEmpty {
                if seen.insert(c.authorName).inserted {
                    authors.append(c.authorName)
                    if authors.count >= 15 { break }
                }
            }
            if !authors.isEmpty {
                menu.addItem(.separator())
                for author in authors {
                    let item = NSMenuItem(title: author, action: #selector(pickUserFilter(_:)), keyEquivalent: "")
                    item.target = self
                    item.representedObject = author
                    item.state = filter.user == author ? .on : .off
                    menu.addItem(item)
                }
            }
        }

        menu.addItem(.separator())
        let customItem = NSMenuItem(title: "Select User…", action: #selector(promptCustomUserFilter), keyEquivalent: "")
        customItem.target = self
        menu.addItem(customItem)

        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 2), in: sender)
    }

    @objc private func pickUserFilter(_ sender: NSMenuItem) {
        filter.user = sender.representedObject as? String
        emitFilterChanged()
    }

    @objc private func promptCustomUserFilter() {
        guard let value = HammertimeNamePrompt.run(
            title: "Filter by Author",
            subtitle: "Enter author name, email, or \"me\":",
            placeholder: "me",
            confirmTitle: "Apply",
            initialValue: filter.user ?? "",
            allowEmpty: true,
            relativeTo: view.window
        ) else { return }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        filter.user = trimmed.isEmpty ? nil : trimmed
        emitFilterChanged()
    }

    @objc private func showDateFilterMenu(_ sender: NSView) {
        let menu = NSMenu()
        let presets: [(String, GitLogDateRange)] = [
            ("All Dates", .all),
            ("Last 24 Hours", .last24Hours),
            ("Last 7 Days", .last7Days),
            ("Last 30 Days", .last30Days),
        ]
        for (idx, (title, range)) in presets.enumerated() {
            let item = NSMenuItem(title: title, action: #selector(pickDatePreset(_:)), keyEquivalent: "")
            item.target = self
            item.tag = idx
            item.state = filter.dateRange == range ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 2), in: sender)
    }

    @objc private func pickDatePreset(_ sender: NSMenuItem) {
        switch sender.tag {
        case 1: filter.dateRange = .last24Hours
        case 2: filter.dateRange = .last7Days
        case 3: filter.dateRange = .last30Days
        default: filter.dateRange = .all
        }
        emitFilterChanged()
    }

    @objc private func promptPathFilter() {
        guard let value = HammertimeNamePrompt.run(
            title: "Filter by Paths",
            subtitle: "Enter comma-separated relative file or directory paths (empty clears filter):",
            placeholder: "Sources/HammertimeCore, Package.swift",
            confirmTitle: "Apply",
            initialValue: filter.paths.joined(separator: ", "),
            allowEmpty: true,
            relativeTo: view.window
        ) else { return }
        let paths = value
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        filter.paths = paths
        emitFilterChanged()
    }

    @objc private func showGraphModeMenu(_ sender: NSView) {
        let menu = NSMenu()
        for mode in GitLogGraphMode.allCases {
            let item = NSMenuItem(title: mode.displayName, action: #selector(pickGraphMode(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
            item.state = filter.graphMode == mode ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let expandItem = NSMenuItem(title: "Expand All Linear Branches", action: #selector(expandAllTapped), keyEquivalent: "")
        expandItem.target = self
        menu.addItem(expandItem)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 2), in: sender)
    }

    @objc private func pickGraphMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = GitLogGraphMode(rawValue: raw) else { return }
        filter.graphMode = mode
        emitFilterChanged()
    }

    @objc private func showIsolationScopeMenu(_ sender: NSView) {
        let menu = NSMenu()
        let items: [(String, GitLogIsolationScope)] = [
            ("All (WT + Local)", .all),
            ("Worktrees Only (WT)", .worktreesOnly),
            ("Local Only (Без WT)", .localOnly),
        ]
        for (title, scope) in items {
            let mi = NSMenuItem(title: title, action: #selector(pickIsolationScope(_:)), keyEquivalent: "")
            mi.target = self
            mi.representedObject = scope.rawValue
            mi.state = filter.isolationScope == scope ? .on : .off
            menu.addItem(mi)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 2), in: sender)
    }

    @objc private func pickIsolationScope(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let scope = GitLogIsolationScope(rawValue: raw) else { return }
        filter.isolationScope = scope
        emitFilterChanged()
    }

    @objc private func expandAllTapped() {
        onExpandAllBranches?()
    }

    @objc private func showPresentationMenu(_ sender: NSView) {
        let menu = NSMenu()

        func addToggle(_ title: String, state: Bool, action: Selector) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.state = state ? .on : .off
            menu.addItem(item)
        }

        addToggle("Compact References View", state: presentationOptions.compactReferences, action: #selector(toggleCompactRefs))
        addToggle("Show Tag Names", state: presentationOptions.showTagNames, action: #selector(toggleShowTagNames))
        addToggle("Align Labels on the Right", state: presentationOptions.alignLabelsRight, action: #selector(toggleAlignLabelsRight))
        addToggle("Show Long Edges", state: showLongEdges, action: #selector(toggleShowLongEdges))
        addToggle("Prefer Commit Date", state: preferCommitDate, action: #selector(togglePreferCommitDate))
        menu.addItem(.separator())
        addToggle("Show Author Column", state: showAuthorColumn, action: #selector(toggleAuthorCol))
        addToggle("Show Date Column", state: showDateColumn, action: #selector(toggleDateCol))
        addToggle("Show Hash Column", state: showHashColumn, action: #selector(toggleHashCol))

        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 2), in: sender)
    }

    @objc private func toggleCompactRefs() { presentationOptions.compactReferences.toggle(); tableView.reloadData() }
    @objc private func toggleShowTagNames() { presentationOptions.showTagNames.toggle(); tableView.reloadData() }
    @objc private func toggleAlignLabelsRight() { presentationOptions.alignLabelsRight.toggle(); tableView.reloadData() }
    @objc private func toggleShowLongEdges() {
        showLongEdges.toggle()
        if let vis = generator?.visibleGraph {
            generator = GitGraphPrintElementGenerator(visibleGraph: vis, showLongEdges: showLongEdges)
            tableView.reloadData()
        }
    }
    @objc private func togglePreferCommitDate() { preferCommitDate.toggle(); tableView.reloadData() }
    @objc private func toggleAuthorCol() { showAuthorColumn.toggle(); authorColumn.isHidden = !showAuthorColumn }
    @objc private func toggleDateCol() { showDateColumn.toggle(); dateColumn.isHidden = !showDateColumn }
    @objc private func toggleHashCol() { showHashColumn.toggle(); hashColumn.isHidden = !showHashColumn }

    @objc private func toggleBranchesTapped() { onToggleBranchesPanel?() }
    @objc private func refreshTapped() { onRequestRefresh?() }
    @objc private func toggleDiffPreviewTapped() { onToggleDiffPreview?() }
    @objc private func toggleMaximizeTapped() { onToggleMaximize?() }
    @objc private func closeDockTapped() { onCloseDock?() }

    @objc private func cherryPickToolbarTapped() {
        guard let firstHash = selectedCommitHashes().first else { return }
        onRevisionAction?(.cherryPick(firstHash))
    }

    private func emitFilterChanged() {
        updateFilterButtonTitles()
        onFilterChanged?(filter)
    }

    private func updateFilterButtonTitles() {
        matchCaseButton.isActiveState = filter.matchCase
        regexButton.isActiveState = filter.isRegex

        branchFilterButton.title = filter.branch.map { "Branch: \($0.prefix(14)) ▾" } ?? "Branch ▾"
        branchFilterButton.isActiveState = filter.branch != nil

        userFilterButton.title = filter.user.map { "User: \($0.prefix(12)) ▾" } ?? "User ▾"
        userFilterButton.isActiveState = filter.user != nil

        dateFilterButton.title = "\(filter.dateRange.displayName) ▾"
        dateFilterButton.isActiveState = filter.dateRange != .all

        pathFilterButton.title = filter.paths.isEmpty ? "Paths ▾" : "Paths (\(filter.paths.count)) ▾"
        pathFilterButton.isActiveState = !filter.paths.isEmpty

        graphModeButton.title = filter.graphMode == .normal ? "Graph ▾" : "\(filter.graphMode.displayName) ▾"
        graphModeButton.isActiveState = filter.graphMode != .normal

        switch filter.isolationScope {
        case .all: isoScopeButton.title = "All ▾"
        case .worktreesOnly: isoScopeButton.title = "WT ▾"
        case .localOnly: isoScopeButton.title = "Local ▾"
        }
        isoScopeButton.isActiveState = filter.isolationScope != .all

        clearFiltersButton.isHidden = filter.isEmpty
    }

    // MARK: - NSTableViewDataSource / Delegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        generator?.visibleGraph.rowCount ?? 0
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let generator, let tableColumn else { return nil }
        let graphRow = generator.graphRow(at: row, selectedBranchColorId: selectedBranchColorId)

        if tableColumn === commitColumn {
            let id = NSUserInterfaceItemIdentifier("GitLogCommitCell")
            let cell = (tableView.makeView(withIdentifier: id, owner: self) as? GitLogCommitCellView)
                ?? GitLogCommitCellView(frame: .zero)
            cell.identifier = id
            let refGroups = graphRow.commit.map {
                GitLogParser.groupRefBadges(from: $0.refs, showTagNames: presentationOptions.showTagNames)
            } ?? []
            let annotation = graphRow.commit?.refs.compactMap { branchAnnotations[$0.name] }.first

            cell.configure(
                row: graphRow,
                refGroups: refGroups,
                branchAnnotation: annotation,
                presentationOptions: presentationOptions,
                recommendedLaneCount: generator.recommendedLaneCount,
                highlightQuery: filter.text,
                highlightIsRegex: filter.isRegex,
                highlightMatchCase: filter.matchCase,
                isSelected: tableView.selectedRowIndexes.contains(row)
            )
            cell.onHitTarget = { [weak self] target in
                switch target {
                case .jumpArrow(let targetRow):
                    self?.selectRow(targetRow, recordHistory: true)
                case .edge(let upRow, let downRow):
                    self?.onToggleCollapseEdge?(upRow, downRow)
                case .node(let r):
                    self?.selectRow(r, recordHistory: true)
                }
            }
            cell.onClickOverlayWIP = { [weak self] overlay in
                self?.onClickOverlayWIP?(overlay)
            }
            return cell
        }

        let id = NSUserInterfaceItemIdentifier("GitLogTextCell:\(tableColumn.identifier.rawValue)")
        let cell = (tableView.makeView(withIdentifier: id, owner: self) as? NSTableCellView) ?? {
            let v = NSTableCellView()
            v.identifier = id
            let tf = NSTextField(labelWithString: "")
            tf.translatesAutoresizingMaskIntoConstraints = false
            tf.lineBreakMode = .byTruncatingTail
            v.addSubview(tf)
            v.textField = tf
            NSLayoutConstraint.activate([
                tf.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 6),
                tf.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -6),
                tf.centerYAnchor.constraint(equalTo: v.centerYAnchor),
            ])
            return v
        }()

        if let overlay = graphRow.overlayNode {
            if tableColumn === authorColumn {
                cell.textField?.stringValue = overlay.agentName ?? (overlay.isWorktree ? "Worktree" : "Local")
                cell.textField?.font = HTTypography.caption
                cell.textField?.textColor = HTColors.textSecondary
            } else if tableColumn === dateColumn {
                cell.textField?.stringValue = "live"
                cell.textField?.font = HTTypography.caption
                cell.textField?.textColor = HTColors.signalLive
            } else if tableColumn === hashColumn {
                cell.textField?.stringValue = overlay.isWorktree ? "wt·wip" : "local"
                cell.textField?.font = HTTypography.monoCaption
                cell.textField?.textColor = HTColors.accent
            }
            return cell
        }

        guard let commit = graphRow.commit else { return cell }

        if tableColumn === authorColumn {
            cell.textField?.stringValue = commit.authorName
            cell.textField?.font = HTTypography.caption
            cell.textField?.textColor = HTColors.textSecondary
        } else if tableColumn === dateColumn {
            let ts = preferCommitDate ? commit.commitTimestamp : commit.authorTimestamp
            let text = ts > 0 ? relativeDateFormatter.localizedString(for: Date(timeIntervalSince1970: TimeInterval(ts)), relativeTo: Date()) : ""
            cell.textField?.stringValue = text
            cell.textField?.font = HTTypography.tabularDigits(size: 11, weight: .regular)
            cell.textField?.textColor = HTColors.textTertiary
        } else if tableColumn === hashColumn {
            cell.textField?.stringValue = commit.shortHash
            cell.textField?.font = HTTypography.monoCaption
            cell.textField?.textColor = HTColors.textTertiary
        }

        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        notifySelectionChanged()
    }

    private func notifySelectionChanged() {
        let hashes = selectedCommitHashes()
        if let firstRow = tableView.selectedRowIndexes.first,
           let vis = generator?.visibleGraph,
           firstRow < vis.rowCount {
            let nextColor = vis.rowEntries[firstRow].colorId
            if nextColor != selectedBranchColorId {
                selectedBranchColorId = nextColor
                let visRange = tableView.rows(in: tableView.visibleRect)
                if visRange.length > 0 {
                    tableView.reloadData(
                        forRowIndexes: IndexSet(integersIn: visRange.location..<(visRange.location + visRange.length)),
                        columnIndexes: IndexSet(integer: 0)
                    )
                }
            }
            if let hash = vis.commit(atRow: firstRow)?.hash {
                pushHistory(hash: hash)
            }
        }
        cherryPickButton.isEnabled = !hashes.isEmpty
        onSelectionChanged?(hashes)
    }

    private func selectedCommitHashes() -> [String] {
        guard let vis = generator?.visibleGraph else { return [] }
        return tableView.selectedRowIndexes.compactMap { vis.commit(atRow: $0)?.hash }
    }

    @objc private func scrollViewBoundsChanged() {
        requestVisibleMissingMetadata()
    }

    private func requestVisibleMissingMetadata() {
        guard let vis = generator?.visibleGraph, vis.rowCount > 0 else { return }
        let visibleRange = tableView.rows(in: tableView.visibleRect)
        guard visibleRange.length > 0 else { return }
        let start = max(0, visibleRange.location - 20)
        let end = min(vis.rowCount - 1, visibleRange.location + visibleRange.length + 40)
        var missing: [String] = []
        for r in start...end {
            if let commit = vis.commit(atRow: r), !commit.isMetadataLoaded, !requestedMetadataHashes.contains(commit.hash) {
                requestedMetadataHashes.insert(commit.hash)
                missing.append(commit.hash)
            }
        }
        if !missing.isEmpty {
            onNeedMetadataForHashes?(missing)
        }
    }

    // MARK: - Context Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let vis = generator?.visibleGraph else { return }

        let clicked = tableView.clickedRow
        let targetRows: IndexSet
        if clicked >= 0 && tableView.selectedRowIndexes.contains(clicked) {
            targetRows = tableView.selectedRowIndexes
        } else if clicked >= 0 {
            targetRows = IndexSet(integer: clicked)
        } else {
            targetRows = tableView.selectedRowIndexes
        }

        let targetHashes = targetRows.compactMap { vis.commit(atRow: $0)?.hash }
        guard let primaryHash = targetHashes.first else { return }

        func addItem(_ title: String, action: Selector, object: Any? = primaryHash) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = object
            menu.addItem(item)
        }

        if targetHashes.count == 2 {
            // In date-order table, larger row index is older commit
            addItem("Compare Revisions", action: #selector(ctxCompareRevisions(_:)), object: [targetHashes[1], targetHashes[0]])
            menu.addItem(.separator())
        }

        addItem("Checkout Revision", action: #selector(ctxCheckoutRevision(_:)))
        addItem("New Branch from Commit…", action: #selector(ctxCreateBranch(_:)))
        addItem("New Tag…", action: #selector(ctxCreateTag(_:)))

        if supportsWorktreeActions {
            menu.addItem(.separator())
            addItem("New Worktree from Commit…", action: #selector(ctxCreateWorktree(_:)))
        }

        menu.addItem(.separator())
        addItem("Cherry-Pick", action: #selector(ctxCherryPick(_:)))
        addItem("Revert Commit", action: #selector(ctxRevertCommit(_:)))

        let resetMenu = NSMenu()
        for mode in GitResetMode.allCases {
            let item = NSMenuItem(title: mode.displayName, action: #selector(ctxResetBranch(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = [primaryHash, mode.rawValue]
            resetMenu.addItem(item)
        }
        let resetParent = NSMenuItem(title: "Reset Current Branch to Here", action: nil, keyEquivalent: "")
        resetParent.submenu = resetMenu
        menu.addItem(resetParent)

        menu.addItem(.separator())
        addItem("Show Diff with Local", action: #selector(ctxShowDiffWithLocal(_:)))
        addItem("Copy Revision Number", action: #selector(ctxCopyHash(_:)))
        menu.addItem(.separator())
        addItem("Go to Parent (→)", action: #selector(ctxGoToParent))
        addItem("Go to Child (←)", action: #selector(ctxGoToChild))
    }

    @objc private func ctxCheckoutRevision(_ sender: NSMenuItem) {
        guard let hash = sender.representedObject as? String else { return }
        onRevisionAction?(.checkoutRevision(hash))
    }

    @objc private func ctxCreateBranch(_ sender: NSMenuItem) {
        guard let hash = sender.representedObject as? String else { return }
        onRevisionAction?(.createBranch(commitHash: hash))
    }

    @objc private func ctxCreateTag(_ sender: NSMenuItem) {
        guard let hash = sender.representedObject as? String else { return }
        onRevisionAction?(.createTag(commitHash: hash))
    }

    @objc private func ctxCreateWorktree(_ sender: NSMenuItem) {
        guard let hash = sender.representedObject as? String else { return }
        onRevisionAction?(.createWorktree(commitHash: hash))
    }

    @objc private func ctxCherryPick(_ sender: NSMenuItem) {
        guard let hash = sender.representedObject as? String else { return }
        onRevisionAction?(.cherryPick(hash))
    }

    @objc private func ctxRevertCommit(_ sender: NSMenuItem) {
        guard let hash = sender.representedObject as? String else { return }
        onRevisionAction?(.revertCommit(hash))
    }

    @objc private func ctxResetBranch(_ sender: NSMenuItem) {
        guard let pair = sender.representedObject as? [String],
              pair.count == 2,
              let mode = GitResetMode(rawValue: pair[1]) else { return }
        onRevisionAction?(.resetBranch(commitHash: pair[0], mode: mode))
    }

    @objc private func ctxCompareRevisions(_ sender: NSMenuItem) {
        guard let pair = sender.representedObject as? [String], pair.count == 2 else { return }
        onRevisionAction?(.compareRevisions(olderHash: pair[0], newerHash: pair[1]))
    }

    @objc private func ctxShowDiffWithLocal(_ sender: NSMenuItem) {
        guard let hash = sender.representedObject as? String else { return }
        onRevisionAction?(.showDiffWithLocal(hash))
    }

    @objc private func ctxCopyHash(_ sender: NSMenuItem) {
        guard let hash = sender.representedObject as? String else { return }
        onRevisionAction?(.copyHash(hash))
    }

    @objc private func ctxGoToParent() { navigateToParent() }
    @objc private func ctxGoToChild() { navigateToChild() }
}

@MainActor
private final class GitLogNavigationTableView: NSTableView {
    var onGoToParent: (() -> Void)?
    var onGoToChild: (() -> Void)?
    var onFocusSearch: (() -> Void)?
    var onReturnKey: (() -> Void)?
    var onNavigateBack: (() -> Void)?
    var onNavigateForward: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if mods.isEmpty {
            switch event.keyCode {
            case 124: // Right arrow -> Go to Parent
                onGoToParent?()
                return
            case 123: // Left arrow -> Go to Child
                onGoToChild?()
                return
            case 36, 76: // Return / Enter
                onReturnKey?()
                return
            default:
                break
            }
        }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self else { return super.performKeyEquivalent(with: event) }
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if mods == .command && chars == "l" {
            onFocusSearch?()
            return true
        }
        if mods == .command && chars == "[" {
            onNavigateBack?()
            return true
        }
        if mods == .command && chars == "]" {
            onNavigateForward?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
