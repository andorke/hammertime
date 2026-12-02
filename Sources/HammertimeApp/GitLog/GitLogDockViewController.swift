import AppKit
import HammertimeCore

struct GitLogDockSummary: Equatable {
    var isGitRepository: Bool = false
    var branchName: String = ""
    var commitCount: Int = 0
    var activeFilterCount: Int = 0
    var isLoading: Bool = false
    var worktreeCount: Int = 0
    var activeWipCount: Int = 0
}

@MainActor
final class GitLogDockViewController: NSViewController, HTThemeRefreshable {
    var onToggleMaximize: (() -> Void)?
    var onCollapse: (() -> Void)?
    var onGitMutationCompleted: ((URL) -> Void)?
    var onGitError: ((String, String) -> Void)?
    var onSummaryChanged: ((GitLogDockSummary) -> Void)?
    var onOpenExternalDiff: ((URL, String, GitFileDiff) -> Void)?
    var onOpenFileInEditor: ((URL) -> Void)?
    var onCreateWorktreeAtRevision: ((String) -> Void)? {
        didSet {
            tableController.supportsWorktreeActions = (onCreateWorktreeAtRevision != nil)
        }
    }
    var onSelectWorktreeOverlay: ((GitLogOverlayNode) -> Void)?

    private let gitService: GitService

    // 4-pane IntelliJ/Android Studio MainFrame split: Branches | Table | Inspector | Diff Preview
    private let splitViewController = NSSplitViewController()
    private let branchesController = GitLogBranchesViewController()
    private let tableController = GitLogTableViewController()
    private let inspectorController = GitLogInspectorViewController()
    private let diffPreviewController = GitLogDiffPreviewPaneController()

    private lazy var branchesItem: NSSplitViewItem = {
        let item = NSSplitViewItem(viewController: branchesController)
        item.canCollapse = true
        item.minimumThickness = 150
        item.maximumThickness = 320
        item.holdingPriority = NSLayoutConstraint.Priority(260)
        return item
    }()

    private lazy var tableItem: NSSplitViewItem = {
        let item = NSSplitViewItem(viewController: tableController)
        item.canCollapse = false
        item.minimumThickness = 320
        item.holdingPriority = NSLayoutConstraint.Priority(220)
        return item
    }()

    private lazy var inspectorItem: NSSplitViewItem = {
        let item = NSSplitViewItem(viewController: inspectorController)
        item.canCollapse = true
        item.minimumThickness = 220
        item.maximumThickness = 440
        item.holdingPriority = NSLayoutConstraint.Priority(255)
        return item
    }()

    private lazy var diffPreviewItem: NSSplitViewItem = {
        let item = NSSplitViewItem(viewController: diffPreviewController)
        item.canCollapse = true
        item.minimumThickness = 260
        item.holdingPriority = NSLayoutConstraint.Priority(250)
        item.isCollapsed = true
        return item
    }()

    private let emptyOverlayView = NSView()
    private let emptyOverlayLabel = NSTextField(labelWithString: "Open a Git repository to view Git Log Tree")

    // Data & pipeline state
    private var currentRootURL: URL?
    private var isDockVisible = false
    private var isMaximized = false
    private var needsReloadWhenVisible = false
    private var loadGeneration: UInt64 = 0
    private var filterGeneration: UInt64 = 0
    private var selectionGeneration: UInt64 = 0
    private var diffGeneration: UInt64 = 0

    private var loadTask: Task<Void, Never>?
    private var filterTask: Task<Void, Never>?
    private var selectionTask: Task<Void, Never>?
    private var diffTask: Task<Void, Never>?
    private var metadataTask: Task<Void, Never>?

    private var permanentGraph: GitPermanentGraph?
    private var currentInventory: GitLogBranchInventory = .empty
    private var currentUserAliases: [String] = []
    private var currentFilter = GitLogFilter()
    private var collapsedFragmentHeads: Set<Int> = []
    private var overlayNodes: [GitLogOverlayNode] = []
    private var branchAnnotations: [String: GitLogBranchAnnotation] = [:]
    private var selectedHashes: [String] = []
    private var currentSummary = GitLogDockSummary()

    init(gitService: GitService) {
        self.gitService = gitService
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        loadTask?.cancel()
        filterTask?.cancel()
        selectionTask?.cancel()
        diffTask?.cancel()
        metadataTask?.cancel()
    }

    func reloadSharedUIPreferences() {
        branchesController.reloadSharedUIPreferences()
    }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 1000, height: 320))
        root.wantsLayer = true
        view = root

        let customSplit = HTSplitView()
        customSplit.isVertical = true
        customSplit.dividerStyle = .thin
        splitViewController.splitView = customSplit
        splitViewController.addSplitViewItem(branchesItem)
        splitViewController.addSplitViewItem(tableItem)
        splitViewController.addSplitViewItem(inspectorItem)
        splitViewController.addSplitViewItem(diffPreviewItem)

        addChild(splitViewController)
        let splitView = splitViewController.view
        splitView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(splitView)

        emptyOverlayView.translatesAutoresizingMaskIntoConstraints = false
        emptyOverlayView.wantsLayer = true
        emptyOverlayView.isHidden = true
        emptyOverlayLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyOverlayLabel.font = HTTypography.control
        emptyOverlayLabel.alignment = .center
        emptyOverlayView.addSubview(emptyOverlayLabel)
        view.addSubview(emptyOverlayView)

        NSLayoutConstraint.activate([
            splitView.topAnchor.constraint(equalTo: view.topAnchor),
            splitView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            splitView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            splitView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            emptyOverlayView.topAnchor.constraint(equalTo: view.topAnchor),
            emptyOverlayView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            emptyOverlayView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            emptyOverlayView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            emptyOverlayLabel.centerXAnchor.constraint(equalTo: emptyOverlayView.centerXAnchor),
            emptyOverlayLabel.centerYAnchor.constraint(equalTo: emptyOverlayView.centerYAnchor),
        ])

        wireCallbacks()
        applyInitialPaneWidths()
        refreshTheme()
    }

    private func applyInitialPaneWidths() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let width = self.splitViewController.splitView.bounds.width
            guard width > 500 else { return }
            self.splitViewController.splitView.setPosition(195, ofDividerAt: 0)
            let inspectorX = max(460, width - 290)
            self.splitViewController.splitView.setPosition(inspectorX, ofDividerAt: 1)
        }
    }

    // MARK: - Public API

    func setWorkspaceRoot(_ rootURL: URL?, gitStatus: GitRepositoryStatus?) {
        let changedRoot = currentRootURL?.standardizedFileURL != rootURL?.standardizedFileURL
        currentRootURL = rootURL

        let isRepo = gitStatus != nil
        currentSummary.isGitRepository = isRepo
        if let head = gitStatus?.branch.head, !head.isEmpty {
            currentSummary.branchName = head
        }

        if rootURL == nil || !isRepo {
            cancelAllTasks()
            permanentGraph = nil
            currentInventory = .empty
            selectedHashes = []
            collapsedFragmentHeads = []
            showEmptyState(rootURL == nil ? "Open a workspace folder to inspect Git history" : "Not a Git repository")
            tableController.update(
                visibleGraph: GitVisibleGraph.build(from: GitPermanentGraph(commits: [])),
                inventory: .empty,
                filter: currentFilter,
                branchAnnotations: [:],
                emptyMessage: rootURL == nil ? "Open a workspace folder to inspect Git history" : "Not a Git repository"
            )
            branchesController.update(inventory: .empty, activeFilterBranch: nil)
            inspectorController.showEmpty()
            diffPreviewController.showPlaceholder("Select a changed file to preview its diff")
            currentSummary.commitCount = 0
            currentSummary.isLoading = false
            emitSummary()
            return
        }

        emptyOverlayView.isHidden = true
        if changedRoot {
            currentFilter = GitLogFilter()
            selectedHashes = []
            collapsedFragmentHeads = []
            permanentGraph = nil
            if isDockVisible {
                reloadRepository(force: true)
            } else {
                needsReloadWhenVisible = true
                emitSummary()
            }
        } else {
            emitSummary()
        }
    }

    func setDockVisible(_ visible: Bool, isMaximized: Bool) {
        self.isDockVisible = visible
        self.isMaximized = isMaximized
        syncToolbarChromeState()
        if visible && (needsReloadWhenVisible || permanentGraph == nil) {
            reloadRepository(force: false)
        }
    }

    func notifyGitRepositoryChanged(for rootURL: URL) {
        guard currentRootURL?.standardizedFileURL == rootURL.standardizedFileURL else { return }
        if isDockVisible {
            reloadRepository(force: true)
        } else {
            needsReloadWhenVisible = true
        }
    }

    func updateOverlays(
        _ overlays: [GitLogOverlayNode],
        branchAnnotations: [String: GitLogBranchAnnotation]
    ) {
        let changed = self.overlayNodes != overlays || self.branchAnnotations != branchAnnotations
        self.overlayNodes = overlays
        self.branchAnnotations = branchAnnotations
        currentSummary.worktreeCount = branchAnnotations.values.filter(\.isWorktree).count
        currentSummary.activeWipCount = overlays.count
        emitSummary()

        guard changed else { return }
        if permanentGraph != nil {
            rebuildVisibleGraph()
        }
    }

    func focusSearchField() {
        tableController.focusSearchField()
    }

    func refreshTheme() {
        view.layer?.backgroundColor = HTColors.mainBackground.resolvedCGColor(in: view)
        emptyOverlayView.layer?.backgroundColor = HTColors.mainBackground.resolvedCGColor(in: emptyOverlayView)
        emptyOverlayLabel.textColor = HTColors.textSecondary
        branchesController.refreshTheme()
        tableController.refreshTheme()
        inspectorController.refreshTheme()
        diffPreviewController.refreshTheme()
    }

    // MARK: - Wiring

    private func wireCallbacks() {
        branchesController.onFilterByBranch = { [weak self] branch in
            guard let self else { return }
            self.currentFilter.branch = branch
            self.branchesController.update(inventory: self.currentInventory, activeFilterBranch: branch)
            self.rebuildVisibleGraph()
        }

        branchesController.onNavigateToBranch = { [weak self] item in
            guard let self else { return }
            if !item.commitHash.isEmpty, self.tableController.selectAndScroll(toCommitHash: item.commitHash) {
                return
            }
            if let perm = self.permanentGraph,
               let idx = perm.nodeIndex(forRefName: item.name) {
                let hash = perm.commits[idx].hash
                _ = self.tableController.selectAndScroll(toCommitHash: hash)
            }
        }

        branchesController.onCheckoutBranch = { [weak self] branch in
            self?.runRevisionAction(.checkoutRevision(branch))
        }

        branchesController.onCreateWorktreeFromBranch = { [weak self] item in
            let rev = item.commitHash.isEmpty ? item.name : item.commitHash
            self?.onCreateWorktreeAtRevision?(rev)
        }
        tableController.supportsWorktreeActions = (onCreateWorktreeAtRevision != nil)

        tableController.onFilterChanged = { [weak self] newFilter in
            guard let self else { return }
            self.currentFilter = newFilter
            self.branchesController.update(
                inventory: self.currentInventory,
                activeFilterBranch: newFilter.branch
            )
            self.rebuildVisibleGraph()
        }

        tableController.onSelectionChanged = { [weak self] hashes in
            self?.handleSelectionChanged(hashes)
        }

        tableController.onNeedMetadataForHashes = { [weak self] hashes in
            self?.loadMissingMetadata(hashes: hashes)
        }

        tableController.onToggleCollapseEdge = { [weak self] headPermIndex, _ in
            guard let self else { return }
            if self.collapsedFragmentHeads.contains(headPermIndex) {
                self.collapsedFragmentHeads.remove(headPermIndex)
            } else {
                self.collapsedFragmentHeads.insert(headPermIndex)
            }
            self.rebuildVisibleGraph()
        }

        tableController.onExpandAllBranches = { [weak self] in
            guard let self else { return }
            self.collapsedFragmentHeads.removeAll()
            self.rebuildVisibleGraph()
        }

        tableController.onRevisionAction = { [weak self] action in
            self?.runRevisionAction(action)
        }

        tableController.onClickOverlayWIP = { [weak self] overlay in
            self?.onSelectWorktreeOverlay?(overlay)
        }

        tableController.onToggleBranchesPanel = { [weak self] in
            guard let self else { return }
            self.branchesItem.isCollapsed.toggle()
            self.syncToolbarChromeState()
        }

        tableController.onToggleDiffPreview = { [weak self] in
            guard let self else { return }
            self.diffPreviewItem.isCollapsed.toggle()
            self.syncToolbarChromeState()
        }

        tableController.onShowDiffForCurrentSelection = { [weak self] in
            guard let self else { return }
            if self.diffPreviewItem.isCollapsed {
                self.diffPreviewItem.isCollapsed = false
                self.syncToolbarChromeState()
            }
        }

        tableController.onToggleMaximize = { [weak self] in
            self?.onToggleMaximize?()
        }

        tableController.onCloseDock = { [weak self] in
            self?.onCollapse?()
        }

        tableController.onRequestRefresh = { [weak self] in
            self?.reloadRepository(force: true)
        }

        inspectorController.onSelectFile = { [weak self] fileChange in
            guard let self, let commitHash = self.selectedHashes.first else { return }
            self.loadFileDiff(fileChange: fileChange, commitHash: commitHash, openExternal: false)
        }

        inspectorController.onNavigateToHash = { [weak self] parentHash in
            _ = self?.tableController.selectAndScroll(toCommitHash: parentHash)
        }

        diffPreviewController.onOpenInMainTab = { [weak self] url, title, diff in
            self?.onOpenExternalDiff?(url, title, diff)
        }

        diffPreviewController.onOpenSourceFile = { [weak self] url in
            self?.onOpenFileInEditor?(url)
        }
    }

    private func syncToolbarChromeState() {
        tableController.setPanelToggles(
            branchesVisible: !branchesItem.isCollapsed,
            diffPreviewVisible: !diffPreviewItem.isCollapsed,
            isMaximized: isMaximized
        )
    }

    // MARK: - Two-Phase Asynchronous Loading

    func reloadRepository(force: Bool) {
        guard let rootURL = currentRootURL else { return }
        if !force, permanentGraph != nil, !needsReloadWhenVisible { return }
        needsReloadWhenVisible = false

        loadTask?.cancel()
        loadGeneration &+= 1
        let gen = loadGeneration
        let service = gitService

        currentSummary.isLoading = true
        emitSummary()

        loadTask = Task { [weak self] in
            do {
                // Phase 1: Fast first block (1000 commits, no --tags) + branch inventory + user aliases
                async let firstBlockTask = service.readLogFirstBlock(in: rootURL, limit: 1_000)
                async let inventoryTask = service.readBranchInventory(in: rootURL)
                async let aliasesTask = service.currentUserAliases(in: rootURL)

                let (firstBlock, inventory, aliases) = try await (firstBlockTask, inventoryTask, aliasesTask)
                try Task.checkCancellation()

                let phase1Graph = await Task.detached(priority: .userInitiated) {
                    GitPermanentGraph(commits: firstBlock.commits)
                }.value
                try Task.checkCancellation()

                await MainActor.run {
                    guard let self, self.loadGeneration == gen else { return }
                    self.emptyOverlayView.isHidden = true
                    self.permanentGraph = phase1Graph
                    self.currentInventory = inventory
                    self.currentUserAliases = aliases
                    self.currentSummary.isGitRepository = true
                    if let headName = inventory.headRef, !headName.isEmpty {
                        self.currentSummary.branchName = headName
                    }
                    self.currentSummary.commitCount = phase1Graph.commits.count
                    self.branchesController.update(
                        inventory: inventory,
                        activeFilterBranch: self.currentFilter.branch
                    )
                    self.rebuildVisibleGraph()
                }

                // Phase 2: Full history with --tags when repo may exceed first block or has tags
                if firstBlock.commits.count >= 1_000 || !inventory.tags.isEmpty {
                    let fullCommits = try await service.readLogFullGraph(in: rootURL)
                    try Task.checkCancellation()
                    let fullGraph = await Task.detached(priority: .utility) {
                        GitPermanentGraph(commits: fullCommits)
                    }.value
                    try Task.checkCancellation()

                    await MainActor.run {
                        guard let self, self.loadGeneration == gen else { return }
                        self.permanentGraph = fullGraph
                        self.currentSummary.commitCount = fullGraph.commits.count
                        self.currentSummary.isLoading = false
                        self.rebuildVisibleGraph()
                    }
                } else {
                    await MainActor.run {
                        guard let self, self.loadGeneration == gen else { return }
                        self.currentSummary.isLoading = false
                        self.emitSummary()
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                await MainActor.run {
                    guard let self, self.loadGeneration == gen else { return }
                    self.currentSummary.isLoading = false
                    self.showEmptyState("Unable to read Git Log: \(error.localizedDescription)")
                    self.emitSummary()
                }
            }
        }
    }

    private func loadMissingMetadata(hashes: [String]) {
        guard let rootURL = currentRootURL, !hashes.isEmpty else { return }
        let service = gitService
        metadataTask?.cancel()
        metadataTask = Task { [weak self] in
            guard let updates = try? await service.readCommitMetadata(in: rootURL, hashes: hashes),
                  !updates.isEmpty,
                  !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, let perm = self.permanentGraph else { return }
                let map = Dictionary(updates.map { ($0.hash, $0) }, uniquingKeysWith: { _, latest in latest })
                self.permanentGraph = perm.withUpdatedMetadata(map)
                self.rebuildVisibleGraph()
            }
        }
    }

    // MARK: - Visible Graph Filtering

    private func rebuildVisibleGraph() {
        guard let perm = permanentGraph, let rootURL = currentRootURL else { return }
        filterTask?.cancel()
        filterGeneration &+= 1
        let gen = filterGeneration
        var resolvedFilter = currentFilter
        if resolvedFilter.user?.lowercased() == "me", let primaryAlias = currentUserAliases.first {
            resolvedFilter.user = primaryAlias
        }
        let filterSnapshot = resolvedFilter
        let uiFilter = currentFilter
        let collapsed = collapsedFragmentHeads
        let overlays = overlayNodes
        let annotations = branchAnnotations
        let service = gitService
        let preserved = selectedHashes

        currentSummary.activeFilterCount = activeFilterCount(uiFilter)
        emitSummary()

        let needsPathFilter = !filterSnapshot.paths.isEmpty

        filterTask = Task { [weak self] in
            var gitMatchingHashes: Set<String>? = nil
            if needsPathFilter {
                do {
                    gitMatchingHashes = try await service.matchingCommitHashes(
                        in: rootURL,
                        paths: filterSnapshot.paths,
                        branch: filterSnapshot.branch
                    )
                } catch is CancellationError {
                    return
                } catch {
                    gitMatchingHashes = []
                }
            }

            let visible = await Task.detached(priority: .userInitiated) {
                GitVisibleGraph.build(
                    from: perm,
                    filter: filterSnapshot,
                    matchingCommitHashes: gitMatchingHashes,
                    collapsedFragmentHeads: collapsed,
                    overlayNodes: overlays,
                    branchAnnotations: annotations
                )
            }.value

            guard !Task.isCancelled else { return }

            await MainActor.run {
                guard let self, self.filterGeneration == gen else { return }
                self.tableController.update(
                    visibleGraph: visible,
                    inventory: self.currentInventory,
                    filter: uiFilter,
                    branchAnnotations: annotations,
                    preserveSelectedHashes: preserved.isEmpty ? nil : preserved
                )
                self.syncToolbarChromeState()
                self.emitSummary()

                if visible.rowCount == 0 {
                    self.inspectorController.showEmpty(message: "No commits match the active filter")
                    self.diffPreviewController.showPlaceholder("No commits match the active filter")
                }
            }
        }
    }

    // MARK: - Commit Selection & Details

    private func handleSelectionChanged(_ hashes: [String]) {
        guard let rootURL = currentRootURL else { return }
        selectedHashes = hashes

        if hashes.isEmpty {
            inspectorController.showEmpty()
            return
        }

        // Virtual overlay nodes aren't real git hashes
        if hashes.count == 1, let overlay = overlayNodes.first(where: { $0.id == hashes[0] }) {
            onSelectWorktreeOverlay?(overlay)
            let nowTs = Int64(Date().timeIntervalSince1970)
            let details = GitLogCommitDetails(
                hash: overlay.id,
                parentHashes: [overlay.parentCommitHash],
                subject: overlay.title,
                body: "Active working tree overlay (\(overlay.isWorktree ? "Worktree" : "Local")) on branch \(overlay.branchName).",
                authorName: overlay.agentName ?? "Working Tree",
                authorEmail: "",
                authorTimestamp: nowTs,
                committerName: overlay.agentName ?? "Working Tree",
                committerEmail: "",
                commitTimestamp: nowTs,
                files: []
            )
            inspectorController.showSingleCommit(details: details, refs: [], containingBranches: [overlay.branchName])
            diffPreviewController.showPlaceholder("Active working-tree overlay — inspect live changes in Git sidebar")
            return
        }

        let overlayIDs = Set(overlayNodes.map(\.id))
        let realHashes = hashes.filter { !overlayIDs.contains($0) }
        guard !realHashes.isEmpty else { return }

        selectionTask?.cancel()
        selectionGeneration &+= 1
        let gen = selectionGeneration
        let service = gitService
        let perm = permanentGraph

        inspectorController.showLoading(commitCount: realHashes.count)

        selectionTask = Task { [weak self] in
            do {
                if realHashes.count == 1 {
                    let hash = realHashes[0]
                    guard let detail = try await service.readCommitDetails(in: rootURL, hash: hash) else {
                        await MainActor.run {
                            guard let self, self.selectionGeneration == gen else { return }
                            self.inspectorController.showEmpty(message: "Commit details unavailable")
                        }
                        return
                    }
                    try Task.checkCancellation()
                    let refs = perm?.commits.first(where: { $0.hash == hash })?.refs ?? []
                    let containing = perm?.containingBranches(forCommitHash: hash) ?? []
                    await MainActor.run {
                        guard let self, self.selectionGeneration == gen else { return }
                        self.inspectorController.showSingleCommit(
                            details: detail,
                            refs: refs,
                            containingBranches: containing
                        )
                        if !self.diffPreviewItem.isCollapsed, let firstFile = detail.files.first {
                            self.loadFileDiff(fileChange: firstFile, commitHash: detail.hash, openExternal: false)
                        }
                    }
                } else {
                    let files = try await service.readMultiCommitChanges(in: rootURL, hashes: realHashes)
                    try Task.checkCancellation()
                    await MainActor.run {
                        guard let self, self.selectionGeneration == gen else { return }
                        self.inspectorController.showMultiCommit(hashes: realHashes, files: files)
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                await MainActor.run {
                    guard let self, self.selectionGeneration == gen else { return }
                    self.inspectorController.showEmpty(message: "Failed to load commit details: \(error.localizedDescription)")
                }
            }
        }
    }

    private func loadFileDiff(fileChange: GitLogChangedFile, commitHash: String, openExternal: Bool) {
        guard let rootURL = currentRootURL else { return }
        diffTask?.cancel()
        diffGeneration &+= 1
        let gen = diffGeneration
        let service = gitService

        diffTask = Task { [weak self] in
            do {
                let rawDiff = try await service.readCommitFileDiff(in: rootURL, hash: commitHash, path: fileChange.path)
                try Task.checkCancellation()
                let parsedDiff = GitDiffParser.parseSingle(rawDiff)
                await MainActor.run {
                    guard let self, self.diffGeneration == gen else { return }
                    let fileURL = rootURL.appendingPathComponent(fileChange.path)
                    let fileName = fileURL.lastPathComponent
                    let shortHash = String(commitHash.prefix(7))
                    let title = "\(fileName) @ \(shortHash)"
                    guard let diff = parsedDiff else {
                        self.diffPreviewController.showPlaceholder("No textual diff for \(fileName)")
                        return
                    }
                    if openExternal {
                        self.onOpenExternalDiff?(fileURL, title, diff)
                    } else {
                        if self.diffPreviewItem.isCollapsed {
                            self.diffPreviewItem.isCollapsed = false
                            self.syncToolbarChromeState()
                        }
                        self.diffPreviewController.showDiff(
                            workspaceRootURL: rootURL,
                            fileURL: fileURL,
                            title: title,
                            diff: diff
                        )
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                await MainActor.run {
                    guard let self, self.diffGeneration == gen else { return }
                    self.diffPreviewController.showPlaceholder("Failed to load diff: \(error.localizedDescription)")
                }
            }
        }
    }

    // MARK: - Revision Actions

    private func runRevisionAction(_ action: GitLogRevisionAction) {
        guard let rootURL = currentRootURL else { return }

        switch action {
        case .copyHash(let hash):
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(hash, forType: .string)
            return

        case .createWorktree(let hash):
            onCreateWorktreeAtRevision?(hash)
            return

        case .checkoutRevision(let rev):
            executeGitMutation(title: "Checkout \(rev)") {
                try await self.gitService.checkoutRevision(in: rootURL, revision: rev)
            }

        case .createBranch(let hash):
            guard let name = HammertimeNamePrompt.run(
                title: "New Branch from \(String(hash.prefix(7)))",
                subtitle: "Create and switch to a new branch at this commit:",
                placeholder: "feature/my-branch",
                confirmTitle: "Create Branch",
                relativeTo: view.window
            ) else { return }
            executeGitMutation(title: "Create Branch \(name)") {
                try await self.gitService.createBranchFromCommit(in: rootURL, name: name, commitHash: hash, checkout: true)
            }

        case .createTag(let hash):
            guard let name = HammertimeNamePrompt.run(
                title: "New Tag at \(String(hash.prefix(7)))",
                subtitle: "Enter tag name:",
                placeholder: "v1.0.0",
                confirmTitle: "Create Tag",
                relativeTo: view.window
            ) else { return }
            executeGitMutation(title: "Create Tag \(name)") {
                try await self.gitService.createTag(in: rootURL, name: name, commitHash: hash)
            }

        case .cherryPick(let hash):
            executeGitMutation(title: "Cherry-Pick \(String(hash.prefix(7)))") {
                try await self.gitService.cherryPick(in: rootURL, commitHash: hash)
            }

        case .revertCommit(let hash):
            guard confirmDestructiveAction(
                title: "Revert Commit \(String(hash.prefix(7)))?",
                message: "This will create a new commit that undoes the changes from \(String(hash.prefix(7))).",
                confirmTitle: "Revert"
            ) else { return }
            executeGitMutation(title: "Revert \(String(hash.prefix(7)))") {
                try await self.gitService.revertCommit(in: rootURL, commitHash: hash)
            }

        case .resetBranch(let hash, let mode):
            let title: String
            let message: String
            let confirmTitle: String
            let isCritical: Bool
            switch mode {
            case .soft:
                title = "Reset Current Branch (Soft) to \(String(hash.prefix(7)))?"
                message = "Moves HEAD to \(String(hash.prefix(7))) and keeps all later changes staged."
                confirmTitle = "Reset Soft"
                isCritical = false
            case .mixed:
                title = "Reset Current Branch (Mixed) to \(String(hash.prefix(7)))?"
                message = "Moves HEAD to \(String(hash.prefix(7))) and unstages changes in the working tree."
                confirmTitle = "Reset Mixed"
                isCritical = false
            case .hard:
                title = "Hard Reset to \(String(hash.prefix(7)))?"
                message = "WARNING: This permanently discards ALL uncommitted changes in your working directory and index!"
                confirmTitle = "Reset Hard"
                isCritical = true
            }
            guard confirmDestructiveAction(title: title, message: message, confirmTitle: confirmTitle, isCritical: isCritical) else {
                return
            }
            executeGitMutation(title: "Reset \(mode.gitFlag)") {
                try await self.gitService.resetBranch(in: rootURL, to: hash, mode: mode)
            }

        case .showDiffWithLocal(let hash):
            loadRawDiff(
                title: "Compare \(String(hash.prefix(7))) ↔ Local",
                fileName: "Working Tree vs \(String(hash.prefix(7)))"
            ) {
                try await self.gitService.diffCommitWithLocal(in: rootURL, commitHash: hash)
            }

        case .compareRevisions(let olderHash, let newerHash):
            loadRawDiff(
                title: "Compare \(String(olderHash.prefix(7))) .. \(String(newerHash.prefix(7)))",
                fileName: "\(String(olderHash.prefix(7)))..\(String(newerHash.prefix(7)))"
            ) {
                try await self.gitService.diffBetweenCommits(in: rootURL, olderHash: olderHash, newerHash: newerHash)
            }
        }
    }

    private func loadRawDiff(
        title: String,
        fileName: String,
        operation: @escaping @Sendable () async throws -> String
    ) {
        guard let rootURL = currentRootURL else { return }
        Task { [weak self] in
            do {
                let rawDiff = try await operation()
                let parsed = GitDiffParser.parseSingle(rawDiff)
                await MainActor.run {
                    guard let self else { return }
                    if self.diffPreviewItem.isCollapsed {
                        self.diffPreviewItem.isCollapsed = false
                        self.syncToolbarChromeState()
                    }
                    if let diff = parsed {
                        self.diffPreviewController.showDiff(
                            workspaceRootURL: rootURL,
                            fileURL: rootURL.appendingPathComponent(fileName),
                            title: title,
                            diff: diff
                        )
                    } else {
                        self.diffPreviewController.showPlaceholder("No differences found for \(title)")
                    }
                }
            } catch {
                await MainActor.run {
                    self?.onGitError?(title, error.localizedDescription)
                }
            }
        }
    }

    private func executeGitMutation(
        title: String,
        operation: @escaping @Sendable () async throws -> Void
    ) {
        guard let rootURL = currentRootURL else { return }
        Task { [weak self] in
            do {
                try await operation()
                await MainActor.run {
                    guard let self else { return }
                    self.reloadRepository(force: true)
                    self.onGitMutationCompleted?(rootURL)
                }
            } catch {
                await MainActor.run {
                    self?.onGitError?(title, error.localizedDescription)
                }
            }
        }
    }

    private func confirmDestructiveAction(
        title: String,
        message: String,
        confirmTitle: String,
        isCritical: Bool = false
    ) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = isCritical ? .critical : .warning
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: confirmTitle)
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        alert.hideAppIcon()
        return alert.runModal() == .alertFirstButtonReturn
    }

    // MARK: - Helpers

    private func showEmptyState(_ text: String) {
        emptyOverlayLabel.stringValue = text
        emptyOverlayView.isHidden = false
    }

    private func cancelAllTasks() {
        loadTask?.cancel()
        filterTask?.cancel()
        selectionTask?.cancel()
        diffTask?.cancel()
        metadataTask?.cancel()
    }

    private func activeFilterCount(_ filter: GitLogFilter) -> Int {
        var count = 0
        if !filter.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { count += 1 }
        if filter.branch != nil { count += 1 }
        if filter.user != nil { count += 1 }
        if filter.dateRange != .all { count += 1 }
        if !filter.paths.isEmpty { count += 1 }
        if filter.graphMode != .normal { count += 1 }
        if filter.isolationScope != .all { count += 1 }
        return count
    }

    private func emitSummary() {
        onSummaryChanged?(currentSummary)
    }
}

// MARK: - Read-only Diff Preview 4th Pane

@MainActor
private final class GitLogDiffPreviewPaneController: NSViewController, HTThemeRefreshable {
    var onOpenInMainTab: ((URL, String, GitFileDiff) -> Void)?
    var onOpenSourceFile: ((URL) -> Void)?

    private let headerView = NSView()
    private let titleLabel = NSTextField(labelWithString: "Diff Preview")
    private let openTabButton = HTPillButton(title: "Open in Stage", fontSize: 10.5, cornerRadius: 4, horizontalPadding: 7, verticalPadding: 1)
    private let divider = HTHairlineView()
    private let diffView = DiffContentView()
    private let placeholderLabel = NSTextField(labelWithString: "Select a changed file to preview its diff")

    private let previewTabID = UUID()
    private var currentFileURL: URL?
    private var currentTitle: String = ""
    private var currentDiff: GitFileDiff?

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 320))
        root.wantsLayer = true
        view = root

        headerView.translatesAutoresizingMaskIntoConstraints = false
        headerView.wantsLayer = true
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = HTTypography.bodyMedium
        titleLabel.lineBreakMode = .byTruncatingMiddle
        openTabButton.target = self
        openTabButton.action = #selector(openInTabTapped)
        openTabButton.isHidden = true
        headerView.addSubview(titleLabel)
        headerView.addSubview(openTabButton)

        divider.translatesAutoresizingMaskIntoConstraints = false
        diffView.translatesAutoresizingMaskIntoConstraints = false
        diffView.isHidden = true
        diffView.onOpenFileAtLine = { [weak self] url, _ in
            self?.onOpenSourceFile?(url)
        }

        placeholderLabel.translatesAutoresizingMaskIntoConstraints = false
        placeholderLabel.font = HTTypography.caption
        placeholderLabel.alignment = .center
        placeholderLabel.maximumNumberOfLines = 3

        view.addSubview(headerView)
        view.addSubview(divider)
        view.addSubview(diffView)
        view.addSubview(placeholderLabel)

        NSLayoutConstraint.activate([
            headerView.topAnchor.constraint(equalTo: view.topAnchor),
            headerView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            headerView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            headerView.heightAnchor.constraint(equalToConstant: 30),

            titleLabel.leadingAnchor.constraint(equalTo: headerView.leadingAnchor, constant: 10),
            titleLabel.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: openTabButton.leadingAnchor, constant: -8),

            openTabButton.trailingAnchor.constraint(equalTo: headerView.trailingAnchor, constant: -8),
            openTabButton.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

            divider.topAnchor.constraint(equalTo: headerView.bottomAnchor),
            divider.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            divider.heightAnchor.constraint(equalToConstant: 1),

            diffView.topAnchor.constraint(equalTo: divider.bottomAnchor),
            diffView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            diffView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            diffView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            placeholderLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            placeholderLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: 14),
            placeholderLabel.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 16),
            placeholderLabel.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -16),
        ])

        refreshTheme()
    }

    func showPlaceholder(_ text: String) {
        currentFileURL = nil
        currentDiff = nil
        titleLabel.stringValue = "Diff Preview"
        openTabButton.isHidden = true
        diffView.isHidden = true
        placeholderLabel.stringValue = text
        placeholderLabel.isHidden = false
    }

    func showDiff(workspaceRootURL: URL, fileURL: URL, title: String, diff: GitFileDiff) {
        currentFileURL = fileURL
        currentTitle = title
        currentDiff = diff
        titleLabel.stringValue = title
        openTabButton.isHidden = false
        placeholderLabel.isHidden = true
        diffView.isHidden = false
        diffView.update(
            tabID: previewTabID,
            workspaceRootURL: workspaceRootURL,
            fileURL: fileURL,
            fileName: title,
            diff: diff,
            staged: false,
            isUntracked: false,
            isReadOnly: true,
            fileReviewComments: [],
            totalWorkspaceReviewCommentCount: 0,
            availableTerminals: [],
            preferredTerminalTabID: nil
        )
    }

    @objc private func openInTabTapped() {
        guard let url = currentFileURL, let diff = currentDiff else { return }
        onOpenInMainTab?(url, currentTitle, diff)
    }

    func refreshTheme() {
        view.layer?.backgroundColor = HTColors.mainBackground.resolvedCGColor(in: view)
        headerView.layer?.backgroundColor = HTColors.tabBarBackground.resolvedCGColor(in: headerView)
        titleLabel.textColor = HTColors.textPrimary
        placeholderLabel.textColor = HTColors.textSecondary
        diffView.refreshTheme()
    }
}
