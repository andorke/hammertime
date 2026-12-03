import AppKit
import HammertimeCore

@MainActor
enum GitLogBranchClickMode: String {
    case filter
    case navigate
}

@MainActor
final class GitLogBranchesViewController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate, NSTextFieldDelegate, HTThemeRefreshable {
    var onFilterByBranch: ((String?) -> Void)?
    var onNavigateToBranch: ((GitLogBranchItem) -> Void)?
    var onCheckoutBranch: ((String) -> Void)?
    var onCreateWorktreeFromBranch: ((GitLogBranchItem) -> Void)?

    private static let favoritesDefaultsKey = "hammertime.gitlog.favoriteBranches"

    private let headerBar = NSView()
    private let titleLabel = NSTextField(labelWithString: "Branches")
    private let modeButton = HTHoverButton(symbolName: "line.3.horizontal.decrease.circle", toolTip: "Click mode: Filter Log (click to switch to Navigate)")
    private let groupButton = HTHoverButton(symbolName: "folder", toolTip: "Group branches by directory (/)")
    private let tagsButton = HTHoverButton(symbolName: "tag", toolTip: "Show Tags")
    private let searchField = NSTextField()
    private let separator = HTHairlineView(orientation: .horizontal)
    private let scrollView = NSScrollView()
    private let outlineView = NSOutlineView()

    private var inventory: GitLogBranchInventory = .empty
    private var favorites: Set<String> = []
    private var clickMode: GitLogBranchClickMode = .filter
    private var groupByDirectory = true
    private var showTags = true
    private var searchQuery = ""
    private var activeFilterBranch: String?

    private final class OutlineNode: NSObject {
        enum Kind {
            case section(title: String, count: Int)
            case head(ref: String, hash: String, isDetached: Bool)
            case folder(title: String, fullPath: String)
            case branch(GitLogBranchItem)
        }

        let id: String
        let kind: Kind
        var children: [OutlineNode]

        init(id: String, kind: Kind, children: [OutlineNode] = []) {
            self.id = id
            self.kind = kind
            self.children = children
        }
    }

    private var rootNodes: [OutlineNode] = []

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 210, height: 300))
        root.wantsLayer = true
        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        favorites = Set(HammertimeAppDelegate.sharedUIStateStore.cachedLoad().favoriteGitBranches)
        setupUI()
        refreshTheme()
    }

    func reloadSharedUIPreferences() {
        let next = Set(HammertimeAppDelegate.sharedUIStateStore.cachedLoad().favoriteGitBranches)
        if next != favorites {
            favorites = next
            rebuildTree()
        }
    }

    private func setupUI() {
        headerBar.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = HTTypography.sectionHeader
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        modeButton.translatesAutoresizingMaskIntoConstraints = false
        modeButton.target = self
        modeButton.action = #selector(toggleClickMode)

        groupButton.translatesAutoresizingMaskIntoConstraints = false
        groupButton.target = self
        groupButton.action = #selector(toggleGrouping)

        tagsButton.translatesAutoresizingMaskIntoConstraints = false
        tagsButton.target = self
        tagsButton.action = #selector(toggleShowTags)

        headerBar.addSubview(titleLabel)
        headerBar.addSubview(modeButton)
        headerBar.addSubview(groupButton)
        headerBar.addSubview(tagsButton)

        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.placeholderString = "Filter branches…"
        searchField.font = HTTypography.caption
        searchField.isBordered = true
        searchField.isBezeled = true
        searchField.bezelStyle = .roundedBezel
        searchField.focusRingType = .none
        searchField.delegate = self

        separator.translatesAutoresizingMaskIntoConstraints = false

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("BranchCol"))
        col.resizingMask = .autoresizingMask
        outlineView.addTableColumn(col)
        outlineView.outlineTableColumn = col
        outlineView.headerView = nil
        outlineView.rowHeight = 22
        outlineView.intercellSpacing = NSSize(width: 0, height: 1)
        outlineView.indentationPerLevel = 12
        outlineView.backgroundColor = .clear
        outlineView.selectionHighlightStyle = .regular
        outlineView.dataSource = self
        outlineView.delegate = self
        outlineView.target = self
        outlineView.action = #selector(outlineClicked)
        outlineView.doubleAction = #selector(outlineDoubleClicked)

        let menu = NSMenu()
        menu.delegate = self
        outlineView.menu = menu

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.documentView = outlineView

        view.addSubview(headerBar)
        view.addSubview(searchField)
        view.addSubview(separator)
        view.addSubview(scrollView)

        NSLayoutConstraint.activate([
            headerBar.topAnchor.constraint(equalTo: view.topAnchor),
            headerBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            headerBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            headerBar.heightAnchor.constraint(equalToConstant: 28),

            titleLabel.leadingAnchor.constraint(equalTo: headerBar.leadingAnchor, constant: 10),
            titleLabel.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),

            tagsButton.trailingAnchor.constraint(equalTo: headerBar.trailingAnchor, constant: -6),
            tagsButton.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            tagsButton.widthAnchor.constraint(equalToConstant: 22),
            tagsButton.heightAnchor.constraint(equalToConstant: 22),

            groupButton.trailingAnchor.constraint(equalTo: tagsButton.leadingAnchor, constant: -2),
            groupButton.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            groupButton.widthAnchor.constraint(equalToConstant: 22),
            groupButton.heightAnchor.constraint(equalToConstant: 22),

            modeButton.trailingAnchor.constraint(equalTo: groupButton.leadingAnchor, constant: -2),
            modeButton.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            modeButton.widthAnchor.constraint(equalToConstant: 22),
            modeButton.heightAnchor.constraint(equalToConstant: 22),

            searchField.topAnchor.constraint(equalTo: headerBar.bottomAnchor, constant: 2),
            searchField.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            searchField.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            searchField.heightAnchor.constraint(equalToConstant: 22),

            separator.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 6),
            separator.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            scrollView.topAnchor.constraint(equalTo: separator.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        updateToolbarButtons()
    }

    func update(inventory: GitLogBranchInventory, activeFilterBranch: String?) {
        self.inventory = inventory
        self.activeFilterBranch = activeFilterBranch
        rebuildTree()
    }

    func refreshTheme() {
        view.layer?.backgroundColor = HTColors.islandSurface.resolvedCGColor(in: view)
        titleLabel.textColor = HTColors.textSecondary
        separator.refreshTheme()
        updateToolbarButtons()
        outlineView.reloadData()
    }

    private func updateToolbarButtons() {
        modeButton.isActiveState = (clickMode == .filter)
        modeButton.toolTip = clickMode == .filter
            ? "Click mode: Filter Log by Branch (click to switch to Navigate)"
            : "Click mode: Navigate to Branch in Full Graph (click to switch to Filter)"
        groupButton.isActiveState = groupByDirectory
        tagsButton.isActiveState = showTags
    }

    @objc private func toggleClickMode() {
        clickMode = (clickMode == .filter) ? .navigate : .filter
        updateToolbarButtons()
    }

    @objc private func toggleGrouping() {
        groupByDirectory.toggle()
        updateToolbarButtons()
        rebuildTree()
    }

    @objc private func toggleShowTags() {
        showTags.toggle()
        updateToolbarButtons()
        rebuildTree()
    }

    func controlTextDidChange(_ obj: Notification) {
        searchQuery = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        rebuildTree()
    }

    private func rebuildTree() {
        var sections: [OutlineNode] = []
        let query = searchQuery.lowercased()

        func matches(_ item: GitLogBranchItem) -> Bool {
            query.isEmpty || item.name.lowercased().contains(query)
        }

        if let headHash = inventory.headHash {
            let headName = inventory.headRef ?? "HEAD"
            if query.isEmpty || headName.lowercased().contains(query) || "head".contains(query) {
                sections.append(
                    OutlineNode(
                        id: "head",
                        kind: .head(ref: headName, hash: headHash, isDetached: inventory.isDetachedHead)
                    )
                )
            }
        }

        let allItems = inventory.localBranches + inventory.remoteBranches + (showTags ? inventory.tags : [])
        let favItems = allItems.filter { favorites.contains($0.fullName) && matches($0) }
        if !favItems.isEmpty {
            sections.append(
                OutlineNode(
                    id: "section:favorites",
                    kind: .section(title: "Favorites", count: favItems.count),
                    children: favItems.map { OutlineNode(id: "fav:\($0.id)", kind: .branch($0)) }
                )
            )
        }

        let locals = inventory.localBranches.filter(matches)
        if !locals.isEmpty {
            let tree = GitLogParser.buildBranchTree(from: locals, groupByDirectory: groupByDirectory)
            sections.append(
                OutlineNode(
                    id: "section:local",
                    kind: .section(title: "Local", count: locals.count),
                    children: tree.map(convertNode)
                )
            )
        }

        let remotes = inventory.remoteBranches.filter(matches)
        if !remotes.isEmpty {
            let tree = GitLogParser.buildBranchTree(from: remotes, groupByDirectory: groupByDirectory)
            sections.append(
                OutlineNode(
                    id: "section:remote",
                    kind: .section(title: "Remote", count: remotes.count),
                    children: tree.map(convertNode)
                )
            )
        }

        if showTags {
            let tags = inventory.tags.filter(matches)
            if !tags.isEmpty {
                let tree = GitLogParser.buildBranchTree(from: tags, groupByDirectory: groupByDirectory)
                sections.append(
                    OutlineNode(
                        id: "section:tags",
                        kind: .section(title: "Tags", count: tags.count),
                        children: tree.map(convertNode)
                    )
                )
            }
        }

        rootNodes = sections
        outlineView.reloadData()
        for node in rootNodes {
            if case .section(let title, _) = node.kind, title == "Favorites" || title == "Local" || !query.isEmpty {
                outlineView.expandItem(node, expandChildren: !query.isEmpty)
            }
        }
    }

    private func convertNode(_ node: GitLogBranchTreeNode) -> OutlineNode {
        if let item = node.item {
            return OutlineNode(id: node.id, kind: .branch(item))
        }
        return OutlineNode(
            id: node.id,
            kind: .folder(title: node.title, fullPath: node.fullPath),
            children: node.children.map(convertNode)
        )
    }

    @objc private func outlineClicked() {
        let row = outlineView.clickedRow
        guard row >= 0, let node = outlineView.item(atRow: row) as? OutlineNode else { return }
        switch node.kind {
        case .section, .folder:
            if outlineView.isItemExpanded(node) {
                outlineView.collapseItem(node)
            } else {
                outlineView.expandItem(node)
            }
        case .head, .branch:
            handleActivation(node: node, forcedMode: nil)
        }
    }

    @objc private func outlineDoubleClicked() {
        let row = outlineView.clickedRow
        guard row >= 0, let node = outlineView.item(atRow: row) as? OutlineNode else { return }
        switch node.kind {
        case .section, .folder:
            break
        case .head, .branch:
            handleActivation(node: node, forcedMode: .navigate)
        }
    }

    private func handleActivation(node: OutlineNode, forcedMode: GitLogBranchClickMode?) {
        let mode = forcedMode ?? clickMode
        switch node.kind {
        case .head(let ref, let hash, _):
            if mode == .filter {
                let next: String? = (activeFilterBranch == "HEAD") ? nil : "HEAD"
                activeFilterBranch = next
                onFilterByBranch?(next)
            } else {
                onNavigateToBranch?(GitLogBranchItem(name: ref, fullName: "HEAD", kind: .head, commitHash: hash, isCurrent: true))
            }
        case .branch(let item):
            if mode == .filter {
                let next: String? = (activeFilterBranch == item.name) ? nil : item.name
                activeFilterBranch = next
                onFilterByBranch?(next)
            } else {
                onNavigateToBranch?(item)
            }
        case .section, .folder:
            break
        }
    }

    // MARK: - NSOutlineViewDataSource / Delegate

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        if let node = item as? OutlineNode {
            return node.children.count
        }
        return rootNodes.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        if let node = item as? OutlineNode {
            return node.children[index]
        }
        return rootNodes[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let node = item as? OutlineNode else { return false }
        return !node.children.isEmpty
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? OutlineNode else { return nil }
        let id = NSUserInterfaceItemIdentifier("BranchCell")
        let cell = (outlineView.makeView(withIdentifier: id, owner: self) as? NSTableCellView) ?? {
            let v = NSTableCellView()
            v.identifier = id
            let iv = NSImageView()
            iv.translatesAutoresizingMaskIntoConstraints = false
            let tf = NSTextField(labelWithString: "")
            tf.translatesAutoresizingMaskIntoConstraints = false
            tf.lineBreakMode = .byTruncatingTail
            v.addSubview(iv)
            v.addSubview(tf)
            v.imageView = iv
            v.textField = tf
            NSLayoutConstraint.activate([
                iv.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 4),
                iv.centerYAnchor.constraint(equalTo: v.centerYAnchor),
                iv.widthAnchor.constraint(equalToConstant: 13),
                iv.heightAnchor.constraint(equalToConstant: 13),
                tf.leadingAnchor.constraint(equalTo: iv.trailingAnchor, constant: 5),
                tf.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -4),
                tf.centerYAnchor.constraint(equalTo: v.centerYAnchor),
            ])
            return v
        }()

        switch node.kind {
        case .section(let title, let count):
            cell.imageView?.image = nil
            cell.textField?.stringValue = "\(title) (\(count))"
            cell.textField?.font = HTTypography.micro
            cell.textField?.textColor = HTColors.textTertiary

        case .head(let ref, _, let isDetached):
            cell.imageView?.image = NSImage(systemSymbolName: "location.fill", accessibilityDescription: nil)
            cell.imageView?.contentTintColor = HTColors.accent
            cell.textField?.stringValue = isDetached ? "HEAD (detached)" : "HEAD (\(ref))"
            cell.textField?.font = HTTypography.bodyMedium
            cell.textField?.textColor = activeFilterBranch == "HEAD" ? HTColors.accent : HTColors.textPrimary

        case .folder(let title, _):
            cell.imageView?.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
            cell.imageView?.contentTintColor = HTColors.textSecondary
            cell.textField?.stringValue = title
            cell.textField?.font = HTTypography.control
            cell.textField?.textColor = HTColors.textSecondary

        case .branch(let item):
            let symbol: String
            let tint: NSColor
            switch item.kind {
            case .tag:
                symbol = "tag"
                tint = HTColors.signalAttention
            case .remoteBranch:
                symbol = "cloud"
                tint = HTColors.textSecondary
            default:
                symbol = item.isCurrent ? "checkmark.circle.fill" : "arrow.triangle.branch"
                tint = item.isCurrent ? HTColors.accent : HTColors.textSecondary
            }
            cell.imageView?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            cell.imageView?.contentTintColor = tint
            let shortTitle = groupByDirectory ? (item.name.split(separator: "/").last.map(String.init) ?? item.name) : item.name
            let star = favorites.contains(item.fullName) ? " ★" : ""
            cell.textField?.stringValue = shortTitle + star
            cell.textField?.font = item.isCurrent ? HTTypography.bodyMedium : HTTypography.control
            cell.textField?.textColor = (activeFilterBranch == item.name || item.isCurrent) ? HTColors.accent : HTColors.textPrimary
        }

        return cell
    }

    // MARK: - Context Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = outlineView.clickedRow
        guard row >= 0, let node = outlineView.item(atRow: row) as? OutlineNode else { return }

        guard case .branch(let item) = node.kind else { return }

        let filterItem = NSMenuItem(title: "Filter Log by \"\(item.name)\"", action: #selector(ctxFilterBranch(_:)), keyEquivalent: "")
        filterItem.representedObject = item
        filterItem.target = self
        menu.addItem(filterItem)

        let navItem = NSMenuItem(title: "Navigate to \"\(item.name)\"", action: #selector(ctxNavigateBranch(_:)), keyEquivalent: "")
        navItem.representedObject = item
        navItem.target = self
        menu.addItem(navItem)

        menu.addItem(.separator())

        if item.kind == .localBranch {
            let coItem = NSMenuItem(title: "Checkout Branch", action: #selector(ctxCheckoutBranch(_:)), keyEquivalent: "")
            coItem.representedObject = item
            coItem.target = self
            menu.addItem(coItem)
        }

        let favTitle = favorites.contains(item.fullName) ? "Remove from Favorites" : "Add to Favorites"
        let favItem = NSMenuItem(title: favTitle, action: #selector(ctxToggleFavorite(_:)), keyEquivalent: "")
        favItem.representedObject = item
        favItem.target = self
        menu.addItem(favItem)

        if onCreateWorktreeFromBranch != nil {
            menu.addItem(.separator())
            let wtItem = NSMenuItem(title: "New Worktree from Branch…", action: #selector(ctxCreateWorktree(_:)), keyEquivalent: "")
            wtItem.representedObject = item
            wtItem.target = self
            menu.addItem(wtItem)
        }

        menu.addItem(.separator())
        let copyItem = NSMenuItem(title: "Copy Name", action: #selector(ctxCopyName(_:)), keyEquivalent: "")
        copyItem.representedObject = item
        copyItem.target = self
        menu.addItem(copyItem)
    }

    @objc private func ctxFilterBranch(_ sender: NSMenuItem) {
        guard let item = sender.representedObject as? GitLogBranchItem else { return }
        activeFilterBranch = item.name
        onFilterByBranch?(item.name)
    }

    @objc private func ctxNavigateBranch(_ sender: NSMenuItem) {
        guard let item = sender.representedObject as? GitLogBranchItem else { return }
        onNavigateToBranch?(item)
    }

    @objc private func ctxCheckoutBranch(_ sender: NSMenuItem) {
        guard let item = sender.representedObject as? GitLogBranchItem else { return }
        onCheckoutBranch?(item.name)
    }

    @objc private func ctxToggleFavorite(_ sender: NSMenuItem) {
        guard let item = sender.representedObject as? GitLogBranchItem else { return }
        if favorites.contains(item.fullName) {
            favorites.remove(item.fullName)
        } else {
            favorites.insert(item.fullName)
        }
        let encoded = Array(favorites).sorted()
        _ = try? HammertimeAppDelegate.sharedUIStateStore.update { state in
            state.favoriteGitBranches = encoded
        }
        rebuildTree()
    }

    @objc private func ctxCreateWorktree(_ sender: NSMenuItem) {
        guard let item = sender.representedObject as? GitLogBranchItem else { return }
        onCreateWorktreeFromBranch?(item)
    }

    @objc private func ctxCopyName(_ sender: NSMenuItem) {
        guard let item = sender.representedObject as? GitLogBranchItem else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(item.name, forType: .string)
    }
}
