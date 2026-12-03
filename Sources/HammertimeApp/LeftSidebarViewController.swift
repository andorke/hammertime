import AppKit
import HammertimeCore

@MainActor
final class LeftSidebarViewController: NSViewController {
    var onFocusSection: ((SidebarSection) -> Void)?

    var onSelectProject: ((UUID) -> Void)?
    var onNewProject: (() -> Void)?
    var onRenameProject: (() -> Void)?
    var onDeleteProject: (() -> Void)?
    var onOpenWorkspaceFolder: (() -> Void)?
    var onSectionRatiosChanged: (([SidebarSection: Double]) -> Void)?

    var onSelectWorkspace: ((UUID) -> Void)?
    var onToggleWorkspaceCollapse: ((UUID) -> Void)?
    var onCloseWorkspace: ((UUID) -> Void)?
    var onNewTerminalInWorkspace: ((UUID) -> Void)?
    var onNewWorktreeInWorkspace: ((UUID) -> Void)?
    var onLaunchAgentInWorkspace: ((UUID, AgentPreset) -> Void)?
    var onFocusTerminalWork: ((UUID, UUID) -> Void)?
    var onSplitTerminalWork: ((UUID, UUID) -> Void)?
    var onCloseTerminalWork: ((UUID, UUID) -> Void)?
    var onRenameTerminalWork: ((UUID, UUID, String?) -> Void)?
    var onPromoteTerminalToWorktree: ((UUID, UUID) -> Void)?
    var onMergeTerminalWorktree: ((UUID, UUID) -> Void)?
    var onContinueRadarSession: ((RadarSessionItem) -> Void)?
    var onOpenSessionRadar: (() -> Void)?

    let workspacePodsController = WorkspacePodsListViewController()
    private let sidebarIsland = HTIslandView(surfaceStep: .islandSurface, cornerRadius: HTDesignTokens.Radius.island, showsBorder: true)

    var onOpenDiff: ((URL, Bool) -> Void)?
    var onOpenDiffInSplit: ((URL, Bool) -> Void)?
    var onOpenDiffInStage: ((URL, Bool) -> Void)?
    var onOpenFile: ((URL) -> Void)?
    var onOpenFileInStage: ((URL) -> Void)?
    var openTerminalTargetsProvider: (() -> [(tabID: UUID, title: String)])?
    var onSendFileToTerminal: ((URL, UUID) -> Void)?
    var onStagePath: ((String) -> Void)?
    var onUnstagePath: ((String) -> Void)?
    var onDiscardPath: ((String, Bool) -> Void)?
    var onCommit: ((String, Bool) -> Void)?
    var onSwitchBranch: ((String) -> Void)?
    var onNewBranch: (() -> Void)?
    var onFetch: (() -> Void)?
    var onPull: (() -> Void)?
    var onPush: (() -> Void)?
    var onForcePush: (() -> Void)?
    var onStageAll: (() -> Void)?
    var onUnstageAll: (() -> Void)?
    var onStashChanges: (() -> Void)?
    var onPopStash: ((String?) -> Void)?
    var onApplyStash: ((String) -> Void)?
    var onDropStash: ((String) -> Void)?
    var onOpenGitConsole: (() -> Void)?

    private let headerBar = HTTitlebarDragView()
    private let projectTitleLabel = SidebarHeaderTitleLabel(labelText: "Hammertime")
    private let openProjectButton = HTHoverButton(
        symbolName: "ellipsis",
        lucideName: "ellipsis-vertical",
        iconSize: 14,
        pointSize: 13,
        weight: .medium,
        cornerRadius: HTDesignTokens.Radius.s,
        toolTip: "Project Menu"
    )
    private let topDivider = HTHairlineView(orientation: .horizontal)

    private let sectionsSplitView = HTSplitView()

    private let workspacesSectionView = SidebarSectionContainerView(
        title: "Workspaces",
        addSymbolName: "folder.badge.plus",
        addLucideName: "folder-plus",
        addToolTip: "Open Workspace Folder... (Cmd+O)"
    )
    private let workspacesScrollView = NSScrollView()
    private let workspacesTableView = NSTableView()

    private let terminalsSectionView = SidebarSectionContainerView(title: "Terminals")
    private let terminalsScrollView = NSScrollView()
    private let terminalsTableView = NSTableView()
    private let terminalsEmptyLabel = NSTextField(labelWithString: "No terminals running")

    private let gitSectionView = SidebarSectionContainerView(title: "Git")
    private let branchButton = SidebarBranchButton()
    private let pullButton = HTHoverButton(
        symbolName: "arrow.down",
        lucideName: "arrow-down",
        iconSize: 12,
        pointSize: 11.5,
        weight: .medium,
        cornerRadius: HTDesignTokens.Radius.xs,
        toolTip: "Pull"
    )
    private let pushButton = HTHoverButton(
        symbolName: "arrow.up",
        lucideName: "arrow-up",
        iconSize: 12,
        pointSize: 11.5,
        weight: .medium,
        cornerRadius: HTDesignTokens.Radius.xs,
        toolTip: "Push"
    )
    private let gitMoreButton = HTHoverButton(
        symbolName: "ellipsis.circle",
        lucideName: "ellipsis",
        iconSize: 12,
        pointSize: 11.5,
        weight: .medium,
        cornerRadius: HTDesignTokens.Radius.xs,
        toolTip: "More Git Actions"
    )
    private let commitFieldContainer = SidebarInputContainerView()
    private let commitField = NSTextField()
    private let commitButton = HTPillButton(
        title: "Commit",
        fontSize: 11.5,
        weight: .medium,
        cornerRadius: HTDesignTokens.Radius.s,
        horizontalPadding: 10,
        verticalPadding: 3,
        toolTip: "Commit Staged Changes (Cmd+K)"
    )
    private let amendCheckbox = NSButton(checkboxWithTitle: "Amend", target: nil, action: nil)
    private let gitEmptyLabel = NSTextField(wrappingLabelWithString: "No Git repository")
    private let gitScrollView = NSScrollView()
    private let gitTableView = NSTableView()
    private let gitContextMenu = NSMenu()

    private var projects: [HammertimeProject] = []
    private var activeProjectID: UUID?
    private var activeProjectName: String = "Hammertime"
    private var workspaces: [WorkspaceContext] = []
    private var workspaceSnapshots: [WorkspaceRowSnapshot] = []
    private var activeWorkspaceID: UUID?
    private var activeWorkspaceRootURL: URL?
    private var terminalWorks: [TerminalWorkItem] = []
    private var terminalRows: [TerminalSidebarRow] = []
    private var collapsedTerminalTabIDs: Set<UUID> = []
    private var showAgentStatus: Bool = false
    private static let collapsedGitSectionsKey = "hammertime.sidebar.collapsedGitSections"
    private static let collapsedSidebarSectionsKey = "hammertime.sidebar.collapsedSidebarSections"

    private var gitRows: [GitSidebarRow] = []
    private var collapsedGitSections: Set<GitSidebarSectionKind> = {
        let raw = HammertimeAppDelegate.sharedUIStateStore.cachedLoad().collapsedGitSections
        return Set(raw.compactMap { GitSidebarSectionKind(rawValue: $0) })
    }()
    private var collapsedSidebarSections: Set<SidebarSection> = {
        let raw = HammertimeAppDelegate.sharedUIStateStore.cachedLoad().collapsedSidebarSections
        return Set(raw.compactMap { SidebarSection(rawValue: $0)?.normalizedActiveSection })
    }()
    private var currentGitStatus: GitRepositoryStatus?
    private var gitStashes: [GitStashEntry] = []
    private var isGitRemoteBusy = false
    private var availableBranches: [String] = []
    private var selectedBranchName: String = ""
    private var isReloadingTables = false
    private var suppressNextClickAction: (tableID: ObjectIdentifier, row: Int)?

    private let canonicalSectionOrder: [SidebarSection] = SidebarSection.activeCases
    private var visibleSections: Set<SidebarSection> = Set(SidebarSection.activeCases)
    private var sectionHeightRatios: [SidebarSection: CGFloat] = [
        .workspaces: 0.56,
        .git: 0.44,
    ]
    private var visibleSectionWeights: [SidebarSection: CGFloat] = [
        .workspaces: 0.56,
        .git: 0.44,
    ]
    private var didApplyInitialSplitPositions = false
    private var isApplyingSplitLayout = false
    private var workspacesMinHeightConstraint: NSLayoutConstraint?
    private var terminalsMinHeightConstraint: NSLayoutConstraint?
    private var gitMinHeightConstraint: NSLayoutConstraint?

    override func loadView() {
        let root = NSView(frame: .zero)
        root.wantsLayer = true
        view = root

        setupHeaderBar()
        setupWorkspacesSection()
        setupGitSection()

        sectionsSplitView.isVertical = false
        sectionsSplitView.dividerStyle = .thin
        sectionsSplitView.delegate = self
        sectionsSplitView.translatesAutoresizingMaskIntoConstraints = false
        sectionsSplitView.addArrangedSubview(workspacesSectionView)
        sectionsSplitView.addArrangedSubview(gitSectionView)

        sidebarIsland.addSubview(sectionsSplitView)
        view.addSubview(sidebarIsland)

        let wsMin = workspacesSectionView.heightAnchor.constraint(
            greaterThanOrEqualToConstant: collapsedSidebarSections.contains(.workspaces) ? 28 : 80
        )
        wsMin.priority = NSLayoutConstraint.Priority(750)
        let gitMin = gitSectionView.heightAnchor.constraint(
            greaterThanOrEqualToConstant: collapsedSidebarSections.contains(.git) ? 28 : 90
        )
        gitMin.priority = NSLayoutConstraint.Priority(750)
        workspacesMinHeightConstraint = wsMin
        gitMinHeightConstraint = gitMin

        workspacesSectionView.setCollapsed(collapsedSidebarSections.contains(.workspaces), summary: nil)
        gitSectionView.setCollapsed(collapsedSidebarSections.contains(.git), summary: nil)

        NSLayoutConstraint.activate([
            sidebarIsland.topAnchor.constraint(equalTo: view.topAnchor),
            sidebarIsland.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 4),
            sidebarIsland.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -4),
            sidebarIsland.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -4),

            sectionsSplitView.topAnchor.constraint(equalTo: sidebarIsland.topAnchor),
            sectionsSplitView.leadingAnchor.constraint(equalTo: sidebarIsland.leadingAnchor),
            sectionsSplitView.trailingAnchor.constraint(equalTo: sidebarIsland.trailingAnchor),
            sectionsSplitView.bottomAnchor.constraint(equalTo: sidebarIsland.bottomAnchor),

            wsMin,
            gitMin,
        ])
        refreshTheme()
    }

    func refreshTheme() {
        view.layer?.backgroundColor = HTColors.canvasFrame.resolvedCGColor(in: view)
        sidebarIsland.refreshTheme()
        workspacePodsController.refreshTheme()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        guard !didApplyInitialSplitPositions else { return }
        let totalHeight = sectionsSplitView.bounds.height
        guard totalHeight > 220 else { return }
        didApplyInitialSplitPositions = true
        applySectionDividerPositions()
    }

    func update(
        appState: AppWorkspaceState,
        projects: [HammertimeProject],
        activeProjectID: UUID?,
        activeProjectName: String,
        gitStatus: GitRepositoryStatus?,
        gitStatuses: [UUID: GitRepositoryStatus] = [:],
        branches: [String],
        stashes: [GitStashEntry] = [],
        isGitRemoteBusy: Bool = false,
        showAgentStatus: Bool = false,
        agents: [AgentPreset] = HammertimeConfig.defaultAgents,
        radarSnapshot: SessionRadarSnapshot = SessionRadarSnapshot()
    ) {
        loadViewIfNeeded()

        self.projects = projects
        self.activeProjectID = activeProjectID
        self.activeProjectName = activeProjectName
        self.projectTitleLabel.stringValue = activeProjectName

        self.workspaces = appState.workspaces
        self.activeWorkspaceID = appState.activeWorkspaceID
        self.activeWorkspaceRootURL = appState.activeWorkspace?.rootURL
        self.terminalWorks = appState.allTerminalWorks()
        self.showAgentStatus = showAgentStatus

        let normalizedVisible = Set(appState.visibleSections.map(\.normalizedActiveSection))
        applyVisibleSections(normalizedVisible.isEmpty ? Set(SidebarSection.activeCases) : normalizedVisible)

        let normalizedFocus = appState.focusedSection?.normalizedActiveSection
        workspacesSectionView.setFocused(normalizedFocus == .workspaces)
        gitSectionView.setFocused(normalizedFocus == .git)

        workspacePodsController.update(
            appState: appState,
            gitStatuses: gitStatuses,
            agents: agents,
            showAgentStatus: showAgentStatus,
            radarSnapshot: radarSnapshot
        )

        updateGitUI(
            rootURL: activeWorkspaceRootURL,
            gitStatus: gitStatus,
            branches: branches,
            stashes: stashes,
            isRemoteBusy: isGitRemoteBusy
        )
        updateSidebarSectionCollapseVisuals()
    }

    func updateRadarSnapshot(_ radarSnapshot: SessionRadarSnapshot, workspaces: [WorkspaceContext]) {
        guard isViewLoaded else { return }
        workspacePodsController.updateRadarSnapshot(radarSnapshot, workspaces: workspaces)
    }

    private func rebuildTerminalRows() {
        guard showAgentStatus else {
            terminalRows = terminalWorks.map { .terminal($0, isExpanded: false) }
            return
        }
        let validTabIDs = Set(terminalWorks.map(\.tabID))
        collapsedTerminalTabIDs.formIntersection(validTabIDs)

        var rows: [TerminalSidebarRow] = []
        for item in terminalWorks {
            let subagents = item.session.agentState.subagents
            let isExpanded = !subagents.isEmpty && !collapsedTerminalTabIDs.contains(item.tabID)
            rows.append(.terminal(item, isExpanded: isExpanded))
            if isExpanded {
                for subagent in subagents {
                    rows.append(.subagent(parentTabID: item.tabID, workspaceID: item.workspaceID, subagent: subagent))
                }
            }
        }
        terminalRows = rows
    }

    private func toggleTerminalSubagentsExpanded(tabID: UUID) {
        if collapsedTerminalTabIDs.contains(tabID) {
            collapsedTerminalTabIDs.remove(tabID)
        } else {
            collapsedTerminalTabIDs.insert(tabID)
        }
        rebuildTerminalRows()
        isReloadingTables = true
        terminalsTableView.reloadData()
        isReloadingTables = false
    }

    func focusCommitInput(amend: Bool = false) {
        loadViewIfNeeded()
        if amend {
            amendCheckbox.state = .on
            updateCommitControls()
        }
        view.window?.makeFirstResponder(commitField)
    }

    func submitCommitFromShortcut() {
        let amend = amendCheckbox.state == .on
        guard let gitStatus = currentGitStatus, amend || !gitStatus.stagedEntries.isEmpty else {
            NSSound.beep()
            return
        }
        let message = commitField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !amend && message.isEmpty {
            focusCommitInput()
            return
        }
        onCommit?(message, amend)
    }

    func clearCommitMessage() {
        commitField.stringValue = ""
        amendCheckbox.state = .off
        updateCommitControls()
    }

    func applySectionHeightRatios(_ ratios: [SidebarSection: Double]) {
        for section in canonicalSectionOrder {
            if let value = ratios[section], value.isFinite, value > 0 {
                sectionHeightRatios[section] = CGFloat(value)
            }
        }
        let order = visibleSectionOrder
        let sum = order.reduce(CGFloat(0)) { $0 + (sectionHeightRatios[$1] ?? 0.33) }
        visibleSectionWeights.removeAll()
        if sum > 0.01 {
            for section in order {
                visibleSectionWeights[section] = (sectionHeightRatios[section] ?? 0.33) / sum
            }
        } else if !order.isEmpty {
            let equal = 1.0 / CGFloat(order.count)
            for section in order {
                visibleSectionWeights[section] = equal
            }
        }
        if isViewLoaded && didApplyInitialSplitPositions {
            applySectionDividerPositions()
        }
    }

    private func setupHeaderBar() {
        headerBar.backgroundColor = nil
        headerBar.translatesAutoresizingMaskIntoConstraints = false

        projectTitleLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
        projectTitleLabel.textColor = HTColors.textPrimary
        projectTitleLabel.alignment = .center
        projectTitleLabel.lineBreakMode = .byTruncatingTail
        projectTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        projectTitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        openProjectButton.target = self
        openProjectButton.action = #selector(openProjectButtonTapped)
        openProjectButton.setContentHuggingPriority(.required, for: .horizontal)
        openProjectButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        headerBar.addSubview(projectTitleLabel)
        headerBar.addSubview(openProjectButton)

        let centerX = projectTitleLabel.centerXAnchor.constraint(equalTo: headerBar.centerXAnchor)
        centerX.priority = .defaultHigh

        NSLayoutConstraint.activate([
            centerX,
            projectTitleLabel.leadingAnchor.constraint(greaterThanOrEqualTo: headerBar.leadingAnchor, constant: 38),
            projectTitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: openProjectButton.leadingAnchor, constant: -6),
            projectTitleLabel.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),

            openProjectButton.trailingAnchor.constraint(equalTo: headerBar.trailingAnchor, constant: -10),
            openProjectButton.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            openProjectButton.widthAnchor.constraint(equalToConstant: 26),
            openProjectButton.heightAnchor.constraint(equalToConstant: 26),
        ])
    }

    private var visibleSectionOrder: [SidebarSection] {
        canonicalSectionOrder.filter { visibleSections.contains($0) }
    }

    private func minHeightConstraint(for section: SidebarSection) -> NSLayoutConstraint? {
        switch section {
        case .workspaces: return workspacesMinHeightConstraint
        case .terminals: return terminalsMinHeightConstraint
        case .git: return gitMinHeightConstraint
        }
    }

    private func currentVisibleFractions(for order: [SidebarSection]) -> [SidebarSection: CGFloat] {
        guard !order.isEmpty else { return [:] }
        if didApplyInitialSplitPositions, sectionsSplitView.bounds.height > 120 {
            let heights = order.map { max(0, sectionView(for: $0).bounds.height) }
            let total = heights.reduce(0, +)
            if total > 40 {
                var result: [SidebarSection: CGFloat] = [:]
                for (section, height) in zip(order, heights) {
                    result[section] = height / total
                }
                return result
            }
        }

        let sum = order.reduce(CGFloat(0)) { $0 + (visibleSectionWeights[$1] ?? sectionHeightRatios[$1] ?? 0.33) }
        var result: [SidebarSection: CGFloat] = [:]
        if sum > 0.01 {
            for section in order {
                result[section] = (visibleSectionWeights[section] ?? sectionHeightRatios[section] ?? 0.33) / sum
            }
        } else {
            let equal = 1.0 / CGFloat(order.count)
            for section in order {
                result[section] = equal
            }
        }
        return result
    }

    private func applyVisibleSections(_ newVisibleSections: Set<SidebarSection>) {
        let oldOrder = visibleSectionOrder
        let newOrder = canonicalSectionOrder.filter { newVisibleSections.contains($0) }
        let expectedViews = newOrder.map { sectionView(for: $0) }
        let subviewsMatch = sectionsSplitView.arrangedSubviews.count == expectedViews.count
            && zip(sectionsSplitView.arrangedSubviews, expectedViews).allSatisfy { $0 === $1 }

        guard visibleSections != newVisibleSections || !subviewsMatch else { return }

        if visibleSections != newVisibleSections {
            var nextWeights = currentVisibleFractions(for: oldOrder)

            let hiddenSections = oldOrder.filter { !newVisibleSections.contains($0) }
            for section in hiddenSections {
                let freed = nextWeights.removeValue(forKey: section) ?? 0
                if oldOrder.count >= 2, freed > 0.05 {
                    sectionHeightRatios[section] = min(max(freed, 0.12), 0.70)
                }
                let idx = canonicalSectionOrder.firstIndex(of: section) ?? 0
                let receiver = newOrder.last(where: { (canonicalSectionOrder.firstIndex(of: $0) ?? 0) < idx })
                    ?? newOrder.first
                if let receiver {
                    nextWeights[receiver, default: 0] += freed
                }
            }

            let shownSections = newOrder.filter { !oldOrder.contains($0) }
            for section in shownSections {
                let desired = min(max(sectionHeightRatios[section] ?? 0.27, 0.15), 0.55)
                if nextWeights.isEmpty {
                    nextWeights[section] = 1.0
                } else {
                    let idx = canonicalSectionOrder.firstIndex(of: section) ?? 0
                    let donor = nextWeights.keys
                        .filter { (canonicalSectionOrder.firstIndex(of: $0) ?? 0) < idx }
                        .max(by: { (canonicalSectionOrder.firstIndex(of: $0) ?? 0) < (canonicalSectionOrder.firstIndex(of: $1) ?? 0) })

                    if let donor, let donorWeight = nextWeights[donor], donorWeight - desired >= 0.15 {
                        nextWeights[donor] = donorWeight - desired
                        nextWeights[section] = desired
                    } else {
                        let scale = max(0.1, 1.0 - desired)
                        for key in Array(nextWeights.keys) {
                            nextWeights[key] = (nextWeights[key] ?? 0) * scale
                        }
                        nextWeights[section] = desired
                    }
                }
            }

            let weightSum = newOrder.reduce(CGFloat(0)) { $0 + (nextWeights[$1] ?? 0) }
            visibleSectionWeights.removeAll()
            if weightSum > 0.01 {
                for section in newOrder {
                    visibleSectionWeights[section] = (nextWeights[section] ?? 0) / weightSum
                }
            } else if !newOrder.isEmpty {
                let equal = 1.0 / CGFloat(newOrder.count)
                for section in newOrder {
                    visibleSectionWeights[section] = equal
                }
            }
        }

        visibleSections = newVisibleSections

        isApplyingSplitLayout = true
        for section in canonicalSectionOrder where !newVisibleSections.contains(section) {
            minHeightConstraint(for: section)?.isActive = false
            let v = sectionView(for: section)
            if sectionsSplitView.arrangedSubviews.contains(where: { $0 === v }) {
                sectionsSplitView.removeArrangedSubview(v)
            }
            if v.superview != nil {
                v.removeFromSuperview()
            }
        }

        for (index, section) in newOrder.enumerated() {
            let v = sectionView(for: section)
            v.isHidden = false
            let currentIndex = sectionsSplitView.arrangedSubviews.firstIndex(where: { $0 === v })
            if currentIndex != index {
                if currentIndex != nil {
                    sectionsSplitView.removeArrangedSubview(v)
                    v.removeFromSuperview()
                }
                sectionsSplitView.insertArrangedSubview(v, at: min(index, sectionsSplitView.arrangedSubviews.count))
            }
            minHeightConstraint(for: section)?.isActive = true
        }

        sectionsSplitView.adjustSubviews()
        isApplyingSplitLayout = false

        if didApplyInitialSplitPositions {
            applySectionDividerPositions()
        }
    }

    private func applySectionDividerPositions() {
        let totalHeight = sectionsSplitView.bounds.height
        guard totalHeight > 120 else { return }

        let visibleOrder = visibleSectionOrder
        guard visibleOrder.count >= 2 else { return }

        let dividerThickness = sectionsSplitView.dividerThickness
        let availableHeight = max(0, totalHeight - CGFloat(visibleOrder.count - 1) * dividerThickness)
        let targetHeights = computeSectionHeights(for: visibleOrder, availableHeight: availableHeight)

        isApplyingSplitLayout = true
        defer { isApplyingSplitLayout = false }

        var position: CGFloat = 0
        for index in 0..<(visibleOrder.count - 1) {
            position += targetHeights[visibleOrder[index]] ?? 0
            sectionsSplitView.setPosition(position, ofDividerAt: index)
            position += dividerThickness
        }
    }

    private func minHeight(for section: SidebarSection) -> CGFloat {
        if collapsedSidebarSections.contains(section) {
            return 28
        }
        switch section {
        case .workspaces: return 56
        case .terminals: return 56
        case .git: return 90
        }
    }

    func reloadSharedUIPreferences() {
        let shared = HammertimeAppDelegate.sharedUIStateStore.cachedLoad()
        let nextGit = Set(shared.collapsedGitSections.compactMap { GitSidebarSectionKind(rawValue: $0) })
        let nextSidebar = Set(shared.collapsedSidebarSections.compactMap { SidebarSection(rawValue: $0)?.normalizedActiveSection })
        if nextGit != collapsedGitSections {
            collapsedGitSections = nextGit
            rebuildGitRows()
        }
        if nextSidebar != collapsedSidebarSections {
            collapsedSidebarSections = nextSidebar
            updateSidebarSectionCollapseVisuals()
            sectionsSplitView.layoutSubtreeIfNeeded()
            applySectionDividerPositions()
        }
        workspacePodsController.reloadSharedUIPreferences()
    }

    private func toggleSidebarSectionCollapsed(_ section: SidebarSection) {
        if collapsedSidebarSections.contains(section) {
            collapsedSidebarSections.remove(section)
        } else {
            collapsedSidebarSections.insert(section)
        }
        let encoded = collapsedSidebarSections.map(\.rawValue).sorted()
        _ = try? HammertimeAppDelegate.sharedUIStateStore.update { state in
            state.collapsedSidebarSections = encoded
        }
        updateSidebarSectionCollapseVisuals()
        sectionsSplitView.layoutSubtreeIfNeeded()
        applySectionDividerPositions()
    }

    private func updateSidebarSectionCollapseVisuals() {
        let wsCollapsed = collapsedSidebarSections.contains(.workspaces)
        let gitCollapsed = collapsedSidebarSections.contains(.git)

        let wsSummary: String? = workspaces.isEmpty ? nil : "\(workspaces.count)"
        let gitSummary: String? = {
            guard let status = currentGitStatus else { return nil }
            let changes = status.entries.count
            let stashCount = gitStashes.count
            if changes > 0 && stashCount > 0 {
                return "\(changes) · \(stashCount) stash"
            } else if changes > 0 {
                return "\(changes)"
            } else if stashCount > 0 {
                return "\(stashCount) stash"
            }
            return status.branch.head
        }()

        workspacesSectionView.setCollapsed(wsCollapsed, summary: wsSummary)
        gitSectionView.setCollapsed(gitCollapsed, summary: gitSummary)
        workspacesMinHeightConstraint?.constant = wsCollapsed ? 28 : 80
        gitMinHeightConstraint?.constant = gitCollapsed ? 28 : 90
    }

    private func sectionView(for section: SidebarSection) -> NSView {
        switch section {
        case .workspaces: return workspacesSectionView
        case .terminals: return terminalsSectionView
        case .git: return gitSectionView
        }
    }

    private func computeSectionHeights(for visibleOrder: [SidebarSection], availableHeight: CGFloat) -> [SidebarSection: CGFloat] {
        guard !visibleOrder.isEmpty else { return [:] }
        if visibleOrder.count == 1 {
            return [visibleOrder[0]: availableHeight]
        }

        let collapsedSet = visibleOrder.filter { collapsedSidebarSections.contains($0) }
        let expandedOrder = visibleOrder.filter { !collapsedSidebarSections.contains($0) }

        if !collapsedSet.isEmpty && expandedOrder.isEmpty {
            var heights: [SidebarSection: CGFloat] = [:]
            let collapsedHeight: CGFloat = 28
            var used: CGFloat = 0
            for (idx, sec) in visibleOrder.enumerated() {
                if idx == visibleOrder.count - 1 {
                    heights[sec] = max(collapsedHeight, availableHeight - used)
                } else {
                    heights[sec] = collapsedHeight
                    used += collapsedHeight
                }
            }
            return heights
        }

        if !collapsedSet.isEmpty && !expandedOrder.isEmpty {
            var heights: [SidebarSection: CGFloat] = [:]
            let collapsedHeight: CGFloat = 28
            for sec in collapsedSet {
                heights[sec] = collapsedHeight
            }
            let remaining = max(0, availableHeight - collapsedHeight * CGFloat(collapsedSet.count))
            let expandedWeights = expandedOrder.reduce(CGFloat(0)) { $0 + (visibleSectionWeights[$1] ?? sectionHeightRatios[$1] ?? 0.5) }
            let safeExpandedSum = expandedWeights > 0.01 ? expandedWeights : CGFloat(expandedOrder.count)
            var allocated: CGFloat = 0
            for (idx, sec) in expandedOrder.enumerated() {
                if idx == expandedOrder.count - 1 {
                    heights[sec] = max(0, remaining - allocated)
                } else {
                    let w = expandedWeights > 0.01 ? (visibleSectionWeights[sec] ?? sectionHeightRatios[sec] ?? 0.5) : 1
                    let h = max(minHeight(for: sec), floor(remaining * (w / safeExpandedSum)))
                    heights[sec] = h
                    allocated += h
                }
            }
            return heights
        }

        let ratioSum = visibleOrder.reduce(CGFloat(0)) { $0 + (visibleSectionWeights[$1] ?? sectionHeightRatios[$1] ?? 0.33) }
        let safeSum = ratioSum > 0.01 ? ratioSum : CGFloat(visibleOrder.count)

        let totalMin = visibleOrder.reduce(CGFloat(0)) { $0 + minHeight(for: $1) }
        var heights: [SidebarSection: CGFloat] = [:]

        if availableHeight <= totalMin {
            let safeMin = max(totalMin, 1)
            var used: CGFloat = 0
            for (idx, section) in visibleOrder.enumerated() {
                if idx == visibleOrder.count - 1 {
                    heights[section] = max(0, availableHeight - used)
                } else {
                    let h = floor(availableHeight * (minHeight(for: section) / safeMin))
                    heights[section] = h
                    used += h
                }
            }
            return heights
        }

        for section in visibleOrder {
            let weight = ratioSum > 0.01 ? (visibleSectionWeights[section] ?? sectionHeightRatios[section] ?? 0.33) : 1
            heights[section] = max(minHeight(for: section), floor(availableHeight * (weight / safeSum)))
        }

        var currentSum = visibleOrder.reduce(CGFloat(0)) { $0 + (heights[$1] ?? 0) }
        if currentSum > availableHeight {
            var excess = currentSum - availableHeight
            for section in visibleOrder {
                guard excess > 0 else { break }
                let minH = minHeight(for: section)
                let current = heights[section] ?? minH
                let reducible = max(0, current - minH)
                let delta = min(reducible, excess)
                heights[section] = current - delta
                excess -= delta
            }
            currentSum = visibleOrder.reduce(CGFloat(0)) { $0 + (heights[$1] ?? 0) }
        }

        if let last = visibleOrder.last, currentSum < availableHeight {
            heights[last] = (heights[last] ?? 0) + (availableHeight - currentSum)
        }
        return heights
    }

    private func setupWorkspacesSection() {
        workspacesSectionView.onAddTapped = { [weak self] in
            self?.onFocusSection?(.workspaces)
            self?.onOpenWorkspaceFolder?()
        }
        workspacesSectionView.onSectionClicked = { [weak self] in
            self?.onFocusSection?(.workspaces)
        }
        workspacesSectionView.onToggleCollapse = { [weak self] in
            self?.onFocusSection?(.workspaces)
            self?.toggleSidebarSectionCollapsed(.workspaces)
        }

        workspacePodsController.onSelectWorkspace = { [weak self] id in
            self?.onFocusSection?(.workspaces)
            self?.onSelectWorkspace?(id)
        }
        workspacePodsController.onToggleWorkspaceCollapse = { [weak self] id in
            self?.onToggleWorkspaceCollapse?(id)
        }
        workspacePodsController.onCloseWorkspace = { [weak self] id in
            self?.onCloseWorkspace?(id)
        }
        workspacePodsController.onNewTerminalInWorkspace = { [weak self] id in
            self?.onNewTerminalInWorkspace?(id)
        }
        workspacePodsController.onLaunchAgentInWorkspace = { [weak self] id, preset in
            self?.onLaunchAgentInWorkspace?(id, preset)
        }
        workspacePodsController.onNewWorktreeInWorkspace = { [weak self] id in
            self?.onNewWorktreeInWorkspace?(id)
        }
        workspacePodsController.onFocusTerminalWork = { [weak self] wsID, tabID in
            self?.onFocusSection?(.workspaces)
            self?.onFocusTerminalWork?(wsID, tabID)
        }
        workspacePodsController.onContinueRadarSession = { [weak self] item in
            self?.onContinueRadarSession?(item)
        }
        workspacePodsController.onOpenSessionRadar = { [weak self] in
            self?.onOpenSessionRadar?()
        }
        workspacePodsController.onSplitTerminalWork = { [weak self] wsID, tabID in
            self?.onSplitTerminalWork?(wsID, tabID)
        }
        workspacePodsController.onCloseTerminalWork = { [weak self] wsID, tabID in
            self?.onCloseTerminalWork?(wsID, tabID)
        }
        workspacePodsController.onRenameTerminalWork = { [weak self] wsID, tabID, name in
            self?.onRenameTerminalWork?(wsID, tabID, name)
        }
        workspacePodsController.onPromoteTerminalToWorktree = { [weak self] wsID, tabID in
            self?.onPromoteTerminalToWorktree?(wsID, tabID)
        }
        workspacePodsController.onMergeTerminalWorktree = { [weak self] wsID, tabID in
            self?.onMergeTerminalWorktree?(wsID, tabID)
        }

        addChild(workspacePodsController)
        let podsView = workspacePodsController.view
        podsView.translatesAutoresizingMaskIntoConstraints = false

        let body = workspacesSectionView.contentView
        body.addSubview(podsView)
        NSLayoutConstraint.activate([
            podsView.topAnchor.constraint(equalTo: body.topAnchor),
            podsView.leadingAnchor.constraint(equalTo: body.leadingAnchor),
            podsView.trailingAnchor.constraint(equalTo: body.trailingAnchor),
            podsView.bottomAnchor.constraint(equalTo: body.bottomAnchor),
        ])
    }

    private func setupTerminalsSection() {
        terminalsSectionView.onSectionClicked = { [weak self] in
            self?.onFocusSection?(.terminals)
        }
        terminalsSectionView.onRefreshTheme = { [weak self] in
            self?.terminalsEmptyLabel.textColor = HTColors.textTertiary
        }

        configureSidebarTable(
            terminalsTableView,
            scrollView: terminalsScrollView,
            columnID: "TerminalsColumn",
            rowHeight: 30,
            action: #selector(terminalsTableClicked)
        )

        terminalsEmptyLabel.font = .systemFont(ofSize: 11.5)
        terminalsEmptyLabel.textColor = HTColors.textTertiary
        terminalsEmptyLabel.alignment = .center
        terminalsEmptyLabel.translatesAutoresizingMaskIntoConstraints = false

        let body = terminalsSectionView.contentView
        body.addSubview(terminalsScrollView)
        body.addSubview(terminalsEmptyLabel)
        NSLayoutConstraint.activate([
            terminalsScrollView.topAnchor.constraint(equalTo: body.topAnchor),
            terminalsScrollView.leadingAnchor.constraint(equalTo: body.leadingAnchor),
            terminalsScrollView.trailingAnchor.constraint(equalTo: body.trailingAnchor),
            terminalsScrollView.bottomAnchor.constraint(equalTo: body.bottomAnchor),

            terminalsEmptyLabel.centerXAnchor.constraint(equalTo: body.centerXAnchor),
            terminalsEmptyLabel.centerYAnchor.constraint(equalTo: body.centerYAnchor),
        ])
    }

    private func setupGitSection() {
        gitSectionView.onSectionClicked = { [weak self] in
            self?.onFocusSection?(.git)
        }
        gitSectionView.onToggleCollapse = { [weak self] in
            self?.onFocusSection?(.git)
            self?.toggleSidebarSectionCollapsed(.git)
        }
        gitSectionView.onRefreshTheme = { [weak self] in
            guard let self else { return }
            self.commitField.textColor = HTColors.textPrimary
            self.applyAmendCheckboxAppearance()
            self.gitEmptyLabel.textColor = HTColors.textTertiary
            let ahead = self.currentGitStatus?.branch.ahead ?? 0
            let behind = self.currentGitStatus?.branch.behind ?? 0
            self.pullButton.normalTintColor = behind > 0 ? HTColors.accentBlue : nil
            self.pushButton.normalTintColor = ahead > 0 ? HTColors.accentBlue : nil
        }

        branchButton.target = self
        branchButton.action = #selector(branchButtonTapped)
        branchButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        pullButton.target = self
        pullButton.action = #selector(pullButtonTapped)
        pullButton.setContentHuggingPriority(.required, for: .horizontal)
        pullButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        pushButton.target = self
        pushButton.action = #selector(pushButtonTapped)
        pushButton.setContentHuggingPriority(.required, for: .horizontal)
        pushButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        gitMoreButton.target = self
        gitMoreButton.action = #selector(gitMoreButtonTapped)
        gitMoreButton.setContentHuggingPriority(.required, for: .horizontal)
        gitMoreButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        commitField.placeholderString = "Commit message (Cmd+K)"
        commitField.font = .systemFont(ofSize: 12)
        commitField.textColor = HTColors.textPrimary
        commitField.focusRingType = .none
        commitField.isBezeled = false
        commitField.drawsBackground = false
        commitField.translatesAutoresizingMaskIntoConstraints = false
        commitField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        commitFieldContainer.addSubview(commitField)

        commitButton.target = self
        commitButton.action = #selector(commitTapped)
        commitButton.setContentHuggingPriority(.required, for: .horizontal)

        amendCheckbox.target = self
        amendCheckbox.action = #selector(amendCheckboxToggled)
        amendCheckbox.controlSize = .small
        amendCheckbox.font = .systemFont(ofSize: 11)
        amendCheckbox.translatesAutoresizingMaskIntoConstraints = false
        applyAmendCheckboxAppearance()

        configureSidebarTable(
            gitTableView,
            scrollView: gitScrollView,
            columnID: "GitColumn",
            rowHeight: 24,
            action: #selector(gitTableClicked)
        )
        gitContextMenu.autoenablesItems = false
        gitContextMenu.delegate = self
        gitTableView.menu = gitContextMenu
        gitTableView.setDraggingSourceOperationMask([.copy], forLocal: true)
        gitTableView.setDraggingSourceOperationMask([.copy], forLocal: false)

        gitEmptyLabel.font = .systemFont(ofSize: 11.5)
        gitEmptyLabel.textColor = HTColors.textTertiary
        gitEmptyLabel.alignment = .center
        gitEmptyLabel.translatesAutoresizingMaskIntoConstraints = false
        gitEmptyLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let body = gitSectionView.contentView
        body.addSubview(branchButton)
        body.addSubview(pullButton)
        body.addSubview(pushButton)
        body.addSubview(gitMoreButton)
        body.addSubview(commitFieldContainer)
        body.addSubview(commitButton)
        body.addSubview(amendCheckbox)
        body.addSubview(gitScrollView)
        body.addSubview(gitEmptyLabel)

        NSLayoutConstraint.activate([
            branchButton.topAnchor.constraint(equalTo: body.topAnchor, constant: 2),
            branchButton.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: HTDesignTokens.Spacing.sm),
            branchButton.trailingAnchor.constraint(lessThanOrEqualTo: pullButton.leadingAnchor, constant: -4),
            branchButton.heightAnchor.constraint(equalToConstant: 24),

            pullButton.centerYAnchor.constraint(equalTo: branchButton.centerYAnchor),
            pullButton.trailingAnchor.constraint(equalTo: pushButton.leadingAnchor, constant: -2),
            pullButton.widthAnchor.constraint(equalToConstant: 22),
            pullButton.heightAnchor.constraint(equalToConstant: 22),

            pushButton.centerYAnchor.constraint(equalTo: branchButton.centerYAnchor),
            pushButton.trailingAnchor.constraint(equalTo: gitMoreButton.leadingAnchor, constant: -2),
            pushButton.widthAnchor.constraint(equalToConstant: 22),
            pushButton.heightAnchor.constraint(equalToConstant: 22),

            gitMoreButton.centerYAnchor.constraint(equalTo: branchButton.centerYAnchor),
            gitMoreButton.trailingAnchor.constraint(equalTo: body.trailingAnchor, constant: -HTDesignTokens.Spacing.sm),
            gitMoreButton.widthAnchor.constraint(equalToConstant: 22),
            gitMoreButton.heightAnchor.constraint(equalToConstant: 22),

            commitFieldContainer.topAnchor.constraint(equalTo: branchButton.bottomAnchor, constant: 6),
            commitFieldContainer.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: HTDesignTokens.Spacing.sm),
            commitFieldContainer.trailingAnchor.constraint(equalTo: commitButton.leadingAnchor, constant: -6),
            commitFieldContainer.heightAnchor.constraint(equalToConstant: 26),

            commitField.leadingAnchor.constraint(equalTo: commitFieldContainer.leadingAnchor, constant: HTDesignTokens.Spacing.s),
            commitField.trailingAnchor.constraint(equalTo: commitFieldContainer.trailingAnchor, constant: -HTDesignTokens.Spacing.s),
            commitField.centerYAnchor.constraint(equalTo: commitFieldContainer.centerYAnchor),

            commitButton.centerYAnchor.constraint(equalTo: commitFieldContainer.centerYAnchor),
            commitButton.trailingAnchor.constraint(equalTo: body.trailingAnchor, constant: -HTDesignTokens.Spacing.sm),
            commitButton.heightAnchor.constraint(equalToConstant: 26),

            amendCheckbox.topAnchor.constraint(equalTo: commitFieldContainer.bottomAnchor, constant: 4),
            amendCheckbox.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: HTDesignTokens.Spacing.sm),

            gitScrollView.topAnchor.constraint(equalTo: amendCheckbox.bottomAnchor, constant: 4),
            gitScrollView.leadingAnchor.constraint(equalTo: body.leadingAnchor),
            gitScrollView.trailingAnchor.constraint(equalTo: body.trailingAnchor),
            gitScrollView.bottomAnchor.constraint(equalTo: body.bottomAnchor),

            gitEmptyLabel.centerYAnchor.constraint(equalTo: body.centerYAnchor),
            gitEmptyLabel.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: 14),
            gitEmptyLabel.trailingAnchor.constraint(equalTo: body.trailingAnchor, constant: -14),
        ])
    }

    private func configureSidebarTable(
        _ tableView: NSTableView,
        scrollView: NSScrollView,
        columnID: String,
        rowHeight: CGFloat,
        action: Selector
    ) {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(columnID))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.rowHeight = rowHeight
        tableView.backgroundColor = .clear
        tableView.intercellSpacing = NSSize(width: 0, height: 1)
        tableView.style = .plain
        tableView.selectionHighlightStyle = .regular
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.action = action

        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    private func updateGitUI(
        rootURL: URL?,
        gitStatus: GitRepositoryStatus?,
        branches: [String],
        stashes: [GitStashEntry],
        isRemoteBusy: Bool
    ) {
        let hasRepo = rootURL != nil && gitStatus != nil
        currentGitStatus = gitStatus
        gitStashes = hasRepo ? stashes : []
        isGitRemoteBusy = isRemoteBusy

        branchButton.isHidden = !hasRepo
        pullButton.isHidden = !hasRepo
        pushButton.isHidden = !hasRepo
        gitMoreButton.isHidden = !hasRepo
        commitFieldContainer.isHidden = !hasRepo
        commitButton.isHidden = !hasRepo
        amendCheckbox.isHidden = !hasRepo
        gitScrollView.isHidden = !hasRepo
        gitEmptyLabel.isHidden = hasRepo

        guard let gitStatus else {
            availableBranches = []
            selectedBranchName = ""
            if !gitRows.isEmpty {
                gitRows = []
                isReloadingTables = true
                gitTableView.reloadData()
                isReloadingTables = false
            }
            return
        }

        let currentBranch = gitStatus.branch.head ?? "(detached)"
        let ahead = gitStatus.branch.ahead
        let behind = gitStatus.branch.behind
        selectedBranchName = currentBranch
        if branches.isEmpty {
            availableBranches = [currentBranch]
        } else if branches.contains(currentBranch) {
            availableBranches = branches
        } else {
            availableBranches = [currentBranch] + branches
        }
        branchButton.setBranchName(currentBranch, ahead: ahead, behind: behind)

        pullButton.isEnabled = !isRemoteBusy
        pushButton.isEnabled = !isRemoteBusy
        pullButton.toolTip = behind > 0 ? "Pull (↓\(behind))" : "Pull"
        pushButton.toolTip = ahead > 0 ? "Push (↑\(ahead))" : "Push"
        pullButton.normalTintColor = behind > 0 ? HTColors.accentBlue : nil
        pushButton.normalTintColor = ahead > 0 ? HTColors.accentBlue : nil

        rebuildGitRows()
        updateSidebarSectionCollapseVisuals()
    }

    private func toggleGitSection(_ kind: GitSidebarSectionKind) {
        if collapsedGitSections.contains(kind) {
            collapsedGitSections.remove(kind)
        } else {
            collapsedGitSections.insert(kind)
        }
        let encoded = collapsedGitSections.map(\.rawValue).sorted()
        _ = try? HammertimeAppDelegate.sharedUIStateStore.update { state in
            state.collapsedGitSections = encoded
        }
        rebuildGitRows()
    }

    private func rebuildGitRows() {
        guard let gitStatus = currentGitStatus else {
            if !gitRows.isEmpty {
                gitRows = []
                isReloadingTables = true
                gitTableView.reloadData()
                isReloadingTables = false
            }
            updateCommitControls()
            return
        }

        var rows: [GitSidebarRow] = []
        let staged = gitStatus.stagedEntries
        let unstagedAndUntracked = gitStatus.entries.filter { $0.isUnstaged || $0.isUntracked }

        if !staged.isEmpty {
            let collapsed = collapsedGitSections.contains(.staged)
            rows.append(.sectionHeader(kind: .staged, title: "Staged", count: staged.count, isCollapsed: collapsed))
            if !collapsed {
                rows.append(contentsOf: staged.map { .entry($0, staged: true) })
            }
        }
        if !unstagedAndUntracked.isEmpty {
            let collapsed = collapsedGitSections.contains(.changes)
            rows.append(.sectionHeader(kind: .changes, title: "Changes", count: unstagedAndUntracked.count, isCollapsed: collapsed))
            if !collapsed {
                rows.append(contentsOf: unstagedAndUntracked.map { .entry($0, staged: false) })
            }
        }
        if rows.isEmpty {
            rows.append(.info("Working tree clean"))
        }
        if !gitStashes.isEmpty {
            let collapsed = collapsedGitSections.contains(.stashes)
            rows.append(.sectionHeader(kind: .stashes, title: "Stashes", count: gitStashes.count, isCollapsed: collapsed))
            if !collapsed {
                rows.append(contentsOf: gitStashes.map { .stash($0) })
            }
        }

        let rowsChanged = gitRows != rows
        gitRows = rows
        updateCommitControls()
        if rowsChanged {
            isReloadingTables = true
            gitTableView.reloadData()
            isReloadingTables = false
        }
    }

    @objc private func openProjectButtonTapped() {
        presentProjectMenu(from: openProjectButton)
    }

    func presentProjectMenu(from anchorView: NSView) {
        let menu = NSMenu()
        menu.autoenablesItems = false

        var displayedProjects = Array(projects.prefix(10))
        if let activeProjectID,
           !displayedProjects.contains(where: { $0.id == activeProjectID }),
           let activeProject = projects.first(where: { $0.id == activeProjectID }) {
            displayedProjects[displayedProjects.count - 1] = activeProject
        }

        for project in displayedProjects {
            let item = NSMenuItem(
                title: project.name,
                action: #selector(projectMenuSelected(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = project.id
            item.state = (project.id == activeProjectID) ? .on : .off
            menu.addItem(item)
        }

        if !projects.isEmpty {
            menu.addItem(.separator())
        }

        let newProjectItem = NSMenuItem(
            title: "New Project...",
            action: #selector(newProjectMenuTapped),
            keyEquivalent: ""
        )
        newProjectItem.target = self
        menu.addItem(newProjectItem)

        let addWorkspaceItem = NSMenuItem(
            title: "Add Workspace Folder...",
            action: #selector(openWorkspaceTapped),
            keyEquivalent: ""
        )
        addWorkspaceItem.target = self
        menu.addItem(addWorkspaceItem)

        let renameItem = NSMenuItem(
            title: "Rename Project...",
            action: #selector(renameProjectMenuTapped),
            keyEquivalent: ""
        )
        renameItem.target = self
        menu.addItem(renameItem)

        let deleteItem = NSMenuItem(
            title: "Delete Project",
            action: #selector(deleteProjectMenuTapped),
            keyEquivalent: ""
        )
        deleteItem.target = self
        deleteItem.isEnabled = projects.count > 1
        menu.addItem(deleteItem)

        let anchor = NSPoint(x: 0, y: anchorView.bounds.height + 4)
        menu.popUp(positioning: nil, at: anchor, in: anchorView)
    }

    @objc private func projectMenuSelected(_ sender: NSMenuItem) {
        guard let projectID = sender.representedObject as? UUID else { return }
        onSelectProject?(projectID)
    }

    @objc private func newProjectMenuTapped() {
        onNewProject?()
    }

    @objc private func openWorkspaceTapped() {
        onOpenWorkspaceFolder?()
    }

    @objc private func renameProjectMenuTapped() {
        onRenameProject?()
    }

    @objc private func deleteProjectMenuTapped() {
        onDeleteProject?()
    }

    private func consumeSuppressedClick(for tableView: NSTableView, row: Int) -> Bool {
        guard let suppressed = suppressNextClickAction,
              suppressed.tableID == ObjectIdentifier(tableView),
              suppressed.row == row
        else {
            return false
        }
        suppressNextClickAction = nil
        return true
    }

    private func recordSelectionHandled(for tableView: NSTableView, row: Int) {
        let token = (tableID: ObjectIdentifier(tableView), row: row)
        suppressNextClickAction = token
        DispatchQueue.main.async { [weak self] in
            guard let self,
                  let current = self.suppressNextClickAction,
                  current.tableID == token.tableID,
                  current.row == token.row
            else {
                return
            }
            self.suppressNextClickAction = nil
        }
    }

    @objc private func workspacesTableClicked() {
        let row = workspacesTableView.clickedRow
        guard !consumeSuppressedClick(for: workspacesTableView, row: row) else { return }
        onFocusSection?(.workspaces)
        guard workspaces.indices.contains(row) else { return }
        onSelectWorkspace?(workspaces[row].id)
    }

    @objc private func terminalsTableClicked() {
        let row = terminalsTableView.clickedRow
        guard !consumeSuppressedClick(for: terminalsTableView, row: row) else { return }
        onFocusSection?(.terminals)
        guard terminalRows.indices.contains(row) else { return }
        switch terminalRows[row] {
        case .terminal(let item, _):
            onFocusTerminalWork?(item.workspaceID, item.tabID)
        case .subagent(let parentTabID, let workspaceID, _):
            onFocusTerminalWork?(workspaceID, parentTabID)
        }
    }

    @objc private func gitTableClicked() {
        let row = gitTableView.clickedRow
        guard !consumeSuppressedClick(for: gitTableView, row: row) else { return }
        onFocusSection?(.git)
        guard gitRows.indices.contains(row),
              case .entry(let entry, let staged) = gitRows[row],
              let rootURL = activeWorkspaceRootURL
        else {
            return
        }
        let fileURL = rootURL.appendingPathComponent(entry.path).standardizedFileURL
        if NSEvent.modifierFlags.contains(.option) {
            onOpenDiffInStage?(fileURL, staged)
        } else {
            onOpenDiff?(fileURL, staged)
        }
    }

    private func applyAmendCheckboxAppearance() {
        amendCheckbox.attributedTitle = NSAttributedString(
            string: "Amend",
            attributes: [
                .font: NSFont.systemFont(ofSize: 11),
                .foregroundColor: HTColors.textSecondary,
            ]
        )
    }

    private func updateCommitControls() {
        let amend = amendCheckbox.state == .on
        commitField.placeholderString = amend ? "New message (empty keeps previous)" : "Commit message (Cmd+K)"
        let title = amend ? "Amend" : "Commit"
        if commitButton.title != title {
            commitButton.title = title
            commitButton.refreshTheme()
            commitButton.invalidateIntrinsicContentSize()
        }
        commitButton.toolTip = amend ? "Amend Last Commit (Cmd+K)" : "Commit Staged Changes (Cmd+K)"
        let hasStaged = !(currentGitStatus?.stagedEntries.isEmpty ?? true)
        commitButton.isEnabled = amend || hasStaged
    }

    @objc private func amendCheckboxToggled() {
        onFocusSection?(.git)
        updateCommitControls()
    }

    @objc private func commitTapped() {
        onFocusSection?(.git)
        let amend = amendCheckbox.state == .on
        guard let gitStatus = currentGitStatus, amend || !gitStatus.stagedEntries.isEmpty else { return }
        let message = commitField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !amend && message.isEmpty { return }
        onCommit?(message, amend)
    }

    @objc private func branchButtonTapped() {
        onFocusSection?(.git)
        let menu = NSMenu()
        for branch in availableBranches {
            let item = NSMenuItem(title: branch, action: #selector(branchMenuItemTapped(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = branch
            if branch == selectedBranchName {
                item.state = .on
            }
            menu.addItem(item)
        }
        if !availableBranches.isEmpty {
            menu.addItem(.separator())
        }
        let newBranchItem = NSMenuItem(
            title: "New Branch...",
            action: #selector(newBranchMenuItemTapped),
            keyEquivalent: ""
        )
        newBranchItem.target = self
        menu.addItem(newBranchItem)

        let anchor = NSPoint(x: 0, y: branchButton.bounds.height + 4)
        menu.popUp(positioning: nil, at: anchor, in: branchButton)
    }

    @objc private func branchMenuItemTapped(_ sender: NSMenuItem) {
        guard let branch = sender.representedObject as? String else { return }
        onSwitchBranch?(branch)
    }

    @objc private func newBranchMenuItemTapped() {
        onNewBranch?()
    }

    @objc private func pullButtonTapped() {
        onFocusSection?(.git)
        onPull?()
    }

    @objc private func pushButtonTapped() {
        onFocusSection?(.git)
        onPush?()
    }

    @objc private func gitMoreButtonTapped() {
        onFocusSection?(.git)
        let menu = NSMenu()
        menu.autoenablesItems = false

        let hasUnstagedOrUntracked = currentGitStatus?.entries.contains { $0.isUnstaged || $0.isUntracked } ?? false
        let hasStaged = !(currentGitStatus?.stagedEntries.isEmpty ?? true)
        let hasAnyChanges = !(currentGitStatus?.entries.isEmpty ?? true)

        let fetchItem = NSMenuItem(title: "Fetch", action: #selector(gitFetchMenuTapped), keyEquivalent: "")
        fetchItem.target = self
        fetchItem.isEnabled = !isGitRemoteBusy
        menu.addItem(fetchItem)

        let forcePushItem = NSMenuItem(title: "Force Push...", action: #selector(gitForcePushMenuTapped), keyEquivalent: "")
        forcePushItem.target = self
        forcePushItem.isEnabled = !isGitRemoteBusy
        menu.addItem(forcePushItem)

        menu.addItem(.separator())

        let stageAllItem = NSMenuItem(title: "Stage All", action: #selector(gitStageAllMenuTapped), keyEquivalent: "")
        stageAllItem.target = self
        stageAllItem.isEnabled = hasUnstagedOrUntracked
        menu.addItem(stageAllItem)

        let unstageAllItem = NSMenuItem(title: "Unstage All", action: #selector(gitUnstageAllMenuTapped), keyEquivalent: "")
        unstageAllItem.target = self
        unstageAllItem.isEnabled = hasStaged
        menu.addItem(unstageAllItem)

        menu.addItem(.separator())

        let stashItem = NSMenuItem(title: "Stash Changes...", action: #selector(gitStashChangesMenuTapped), keyEquivalent: "")
        stashItem.target = self
        stashItem.isEnabled = hasAnyChanges
        menu.addItem(stashItem)

        let popStashItem = NSMenuItem(title: "Pop Latest Stash", action: #selector(gitPopLatestStashMenuTapped), keyEquivalent: "")
        popStashItem.target = self
        popStashItem.isEnabled = !gitStashes.isEmpty
        menu.addItem(popStashItem)

        menu.addItem(.separator())

        let consoleItem = NSMenuItem(title: "Git Console...", action: #selector(gitConsoleMenuTapped), keyEquivalent: "")
        consoleItem.target = self
        consoleItem.isEnabled = true
        menu.addItem(consoleItem)

        let anchor = NSPoint(x: 0, y: gitMoreButton.bounds.height + 4)
        menu.popUp(positioning: nil, at: anchor, in: gitMoreButton)
    }

    @objc private func gitConsoleMenuTapped() {
        onOpenGitConsole?()
    }

    @objc private func gitFetchMenuTapped() {
        onFetch?()
    }

    @objc private func gitForcePushMenuTapped() {
        onForcePush?()
    }

    @objc private func gitStageAllMenuTapped() {
        onStageAll?()
    }

    @objc private func gitUnstageAllMenuTapped() {
        onUnstageAll?()
    }

    @objc private func gitStashChangesMenuTapped() {
        onStashChanges?()
    }

    @objc private func gitPopLatestStashMenuTapped() {
        onPopStash?(nil)
    }

    @objc private func contextOpenDiffTapped(_ sender: NSMenuItem) {
        guard let payload = sender.representedObject as? GitEntryContextPayload else { return }
        onOpenDiff?(payload.fileURL, payload.staged)
    }

    @objc private func contextOpenDiffInSplitTapped(_ sender: NSMenuItem) {
        guard let payload = sender.representedObject as? GitEntryContextPayload else { return }
        onOpenDiffInSplit?(payload.fileURL, payload.staged)
    }

    @objc private func contextOpenDiffInStageTapped(_ sender: NSMenuItem) {
        guard let payload = sender.representedObject as? GitEntryContextPayload else { return }
        onOpenDiffInStage?(payload.fileURL, payload.staged)
    }

    @objc private func contextOpenFileTapped(_ sender: NSMenuItem) {
        guard let fileURL = sender.representedObject as? URL else { return }
        onOpenFile?(fileURL)
    }

    @objc private func contextOpenFileInStageTapped(_ sender: NSMenuItem) {
        guard let fileURL = sender.representedObject as? URL else { return }
        onOpenFileInStage?(fileURL)
    }

    @objc private func contextSendToTerminalTapped(_ sender: NSMenuItem) {
        guard let payload = sender.representedObject as? GitSendToTerminalPayload else { return }
        onSendFileToTerminal?(payload.fileURL, payload.targetTerminalTabID)
    }

    @objc private func contextToggleStageTapped(_ sender: NSMenuItem) {
        guard let payload = sender.representedObject as? GitEntryContextPayload else { return }
        if payload.staged {
            onUnstagePath?(payload.entry.path)
        } else {
            onStagePath?(payload.entry.path)
        }
    }

    @objc private func contextDiscardTapped(_ sender: NSMenuItem) {
        guard let payload = sender.representedObject as? GitEntryContextPayload else { return }
        let entry = payload.entry
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Discard changes to \"\(entry.path)\"?"
        alert.informativeText = entry.isUntracked
            ? "This untracked file will be permanently deleted from disk."
            : "Your uncommitted changes to this file will be permanently lost."
        alert.addButton(withTitle: "Discard")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        alert.hideAppIcon()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        onDiscardPath?(entry.path, entry.isUntracked)
    }

    @objc private func contextPopStashTapped(_ sender: NSMenuItem) {
        guard let stash = sender.representedObject as? GitStashEntry else { return }
        onPopStash?(stash.reference)
    }

    @objc private func contextApplyStashTapped(_ sender: NSMenuItem) {
        guard let stash = sender.representedObject as? GitStashEntry else { return }
        onApplyStash?(stash.reference)
    }

    @objc private func contextDropStashTapped(_ sender: NSMenuItem) {
        guard let stash = sender.representedObject as? GitStashEntry else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Drop \(stash.reference)?"
        alert.informativeText = "This will permanently delete stash \"\(stash.message)\"."
        alert.addButton(withTitle: "Drop")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        alert.hideAppIcon()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        onDropStash?(stash.reference)
    }
}

extension LeftSidebarViewController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int {
        if tableView === workspacesTableView {
            return workspaces.count
        }
        if tableView === terminalsTableView {
            return terminalRows.count
        }
        return gitRows.count
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
        guard tableView === gitTableView,
              gitRows.indices.contains(row),
              case .entry(let entry, let staged) = gitRows[row],
              let rootURL = activeWorkspaceRootURL else {
            return nil
        }
        let fileURL = rootURL.appendingPathComponent(entry.path).standardizedFileURL
        let item = NSPasteboardItem()
        let payload = GitDiffDragPayload(filePath: fileURL.path, staged: staged)
        if let data = try? JSONEncoder().encode(payload) {
            item.setData(data, forType: .hammertimeGitDiffDrag)
        }
        item.setData(fileURL.dataRepresentation, forType: .fileURL)
        return item
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if tableView === workspacesTableView {
            return 28
        }
        if tableView === terminalsTableView {
            guard terminalRows.indices.contains(row) else { return 30 }
            switch terminalRows[row] {
            case .terminal(let item, _):
                if showAgentStatus,
                   item.session.agentState.isActiveOrAnnotated,
                   let subtitle = item.session.agentState.displaySubtitle,
                   !subtitle.isEmpty {
                    return 46
                }
                return 30
            case .subagent:
                return 24
            }
        }
        return 24
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        if tableView === gitTableView,
           gitRows.indices.contains(row) {
            switch gitRows[row] {
            case .sectionHeader, .info:
                let rowView = NSTableRowView()
                rowView.selectionHighlightStyle = .none
                return rowView
            case .entry, .stash:
                break
            }
        }
        return HTRoundedSelectionRowView()
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if tableView === workspacesTableView {
            guard workspaces.indices.contains(row) else { return nil }
            let workspace = workspaces[row]
            let id = NSUserInterfaceItemIdentifier("WorkspaceRowCell")
            let cell = (tableView.makeView(withIdentifier: id, owner: self) as? WorkspaceRowCellView)
                ?? WorkspaceRowCellView(identifier: id)
            cell.configure(
                workspace: workspace,
                isActive: workspace.id == activeWorkspaceID,
                onClose: { [weak self] in
                    self?.onCloseWorkspace?(workspace.id)
                }
            )
            return cell
        }

        if tableView === terminalsTableView {
            guard terminalRows.indices.contains(row) else { return nil }
            switch terminalRows[row] {
            case .terminal(let item, let isExpanded):
                let id = NSUserInterfaceItemIdentifier("TerminalWorkRowCell")
                let cell = (tableView.makeView(withIdentifier: id, owner: self) as? TerminalWorkRowCellView)
                    ?? TerminalWorkRowCellView(identifier: id)
                cell.configure(
                    item: item,
                    showAgentStatus: showAgentStatus,
                    isExpanded: isExpanded,
                    onToggleExpand: { [weak self] in
                        self?.toggleTerminalSubagentsExpanded(tabID: item.tabID)
                    },
                    onClose: { [weak self] in
                        self?.onCloseTerminalWork?(item.workspaceID, item.tabID)
                    }
                )
                return cell
            case .subagent(_, _, let subagent):
                let id = NSUserInterfaceItemIdentifier("TerminalSubagentRowCell")
                let cell = (tableView.makeView(withIdentifier: id, owner: self) as? TerminalSubagentRowCellView)
                    ?? TerminalSubagentRowCellView(identifier: id)
                cell.configure(subagent: subagent)
                return cell
            }
        }

        guard gitRows.indices.contains(row) else { return nil }
        switch gitRows[row] {
        case .sectionHeader(let kind, let title, let count, let isCollapsed):
            let id = NSUserInterfaceItemIdentifier("GitHeaderCell")
            let cell = (tableView.makeView(withIdentifier: id, owner: self) as? SidebarGitHeaderCellView)
                ?? SidebarGitHeaderCellView(identifier: id)
            let actionSymbol: String?
            let actionToolTip: String?
            let onQuickAction: (() -> Void)?
            switch kind {
            case .changes:
                actionSymbol = "plus"
                actionToolTip = "Stage All Changes"
                onQuickAction = { [weak self] in self?.onStageAll?() }
            case .staged:
                actionSymbol = "minus"
                actionToolTip = "Unstage All Changes"
                onQuickAction = { [weak self] in self?.onUnstageAll?() }
            case .stashes:
                actionSymbol = nil
                actionToolTip = nil
                onQuickAction = nil
            }
            cell.configureCollapsible(
                title: "\(title) (\(count))",
                isCollapsed: isCollapsed,
                actionSymbol: actionSymbol,
                actionToolTip: actionToolTip,
                onToggle: { [weak self] in
                    self?.onFocusSection?(.git)
                    self?.toggleGitSection(kind)
                },
                onAction: onQuickAction
            )
            return cell
        case .info(let title):
            let id = NSUserInterfaceItemIdentifier("GitHeaderCell")
            let cell = (tableView.makeView(withIdentifier: id, owner: self) as? SidebarGitHeaderCellView)
                ?? SidebarGitHeaderCellView(identifier: id)
            cell.configureInfo(title: title)
            return cell
        case .entry(let entry, let staged):
            let id = NSUserInterfaceItemIdentifier("GitEntryCell")
            let cell = (tableView.makeView(withIdentifier: id, owner: self) as? GitEntryCellView)
                ?? GitEntryCellView(identifier: id)
            cell.configure(entry: entry, staged: staged) { [weak self] in
                if staged {
                    self?.onUnstagePath?(entry.path)
                } else {
                    self?.onStagePath?(entry.path)
                }
            }
            return cell
        case .stash(let stash):
            let id = NSUserInterfaceItemIdentifier("GitStashCell")
            let cell = (tableView.makeView(withIdentifier: id, owner: self) as? GitStashCellView)
                ?? GitStashCellView(identifier: id)
            cell.configure(stash: stash) { [weak self] in
                self?.onPopStash?(stash.reference)
            }
            return cell
        }
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if tableView === gitTableView {
            guard gitRows.indices.contains(row) else { return false }
            switch gitRows[row] {
            case .sectionHeader, .info:
                return false
            case .entry, .stash:
                return true
            }
        }
        return true
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isReloadingTables, let tableView = notification.object as? NSTableView else { return }

        if tableView === workspacesTableView {
            let row = workspacesTableView.selectedRow
            guard workspaces.indices.contains(row) else { return }
            recordSelectionHandled(for: tableView, row: row)
            onFocusSection?(.workspaces)
            onSelectWorkspace?(workspaces[row].id)
            return
        }

        if tableView === terminalsTableView {
            let row = terminalsTableView.selectedRow
            guard terminalRows.indices.contains(row) else { return }
            recordSelectionHandled(for: tableView, row: row)
            onFocusSection?(.terminals)
            switch terminalRows[row] {
            case .terminal(let item, _):
                onFocusTerminalWork?(item.workspaceID, item.tabID)
            case .subagent(let parentTabID, let workspaceID, _):
                onFocusTerminalWork?(workspaceID, parentTabID)
            }
            return
        }

        if tableView === gitTableView {
            let row = gitTableView.selectedRow
            guard gitRows.indices.contains(row),
                  case .entry(let entry, let staged) = gitRows[row],
                  let rootURL = activeWorkspaceRootURL
            else {
                return
            }
            recordSelectionHandled(for: tableView, row: row)
            onFocusSection?(.git)
            let fileURL = rootURL.appendingPathComponent(entry.path).standardizedFileURL
            if NSEvent.modifierFlags.contains(.option) {
                onOpenDiffInStage?(fileURL, staged)
            } else {
                onOpenDiff?(fileURL, staged)
            }
        }
    }
}

extension LeftSidebarViewController: NSSplitViewDelegate {
    func splitView(_ splitView: NSSplitView, canCollapseSubview subview: NSView) -> Bool {
        false
    }

    func splitView(_ splitView: NSSplitView, shouldHideDividerAt dividerIndex: Int) -> Bool {
        false
    }

    func splitView(
        _ splitView: NSSplitView,
        constrainSplitPosition proposedPosition: CGFloat,
        ofSubviewAt dividerIndex: Int
    ) -> CGFloat {
        let totalHeight = splitView.bounds.height
        let d = splitView.dividerThickness
        let order = visibleSectionOrder
        guard totalHeight > 0, dividerIndex >= 0, dividerIndex < order.count - 1 else {
            return proposedPosition
        }

        let topOffset: CGFloat = dividerIndex == 0
            ? 0
            : (sectionView(for: order[dividerIndex - 1]).frame.maxY + d)
        let minPos = topOffset + minHeight(for: order[dividerIndex])

        let maxPos: CGFloat
        if dividerIndex == order.count - 2 {
            maxPos = totalHeight - d - minHeight(for: order[dividerIndex + 1])
        } else {
            let nextBottom = min(
                sectionView(for: order[dividerIndex + 1]).frame.maxY,
                totalHeight - d - minHeight(for: order[dividerIndex + 2])
            )
            maxPos = nextBottom - d - minHeight(for: order[dividerIndex + 1])
        }

        return min(max(proposedPosition, minPos), max(minPos, maxPos))
    }

    func splitView(_ splitView: NSSplitView, resizeSubviewsWithOldSize oldSize: NSSize) {
        let bounds = splitView.bounds
        let width = bounds.width
        let totalHeight = bounds.height
        guard width > 0, totalHeight > 0 else { return }

        isApplyingSplitLayout = true
        defer { isApplyingSplitLayout = false }

        let visibleOrder = visibleSectionOrder
        guard !visibleOrder.isEmpty else { return }

        if visibleOrder.count == 1 {
            sectionView(for: visibleOrder[0]).frame = bounds
            return
        }

        let d = splitView.dividerThickness
        let availableHeight = max(0, totalHeight - CGFloat(visibleOrder.count - 1) * d)
        let heights = computeSectionHeights(for: visibleOrder, availableHeight: availableHeight)

        var y: CGFloat = 0
        for section in visibleOrder {
            let v = sectionView(for: section)
            let h = heights[section] ?? 0
            v.frame = NSRect(x: 0, y: y, width: width, height: h)
            y += h + d
        }
    }

    func splitViewDidResizeSubviews(_ notification: Notification) {
        guard !isApplyingSplitLayout,
              didApplyInitialSplitPositions,
              sectionsSplitView.bounds.height > 120
        else {
            return
        }

        let order = visibleSectionOrder
        guard order.count >= 2 else { return }
        guard order.allSatisfy({ !collapsedSidebarSections.contains($0) }) else { return }

        let pairs = order.map { ($0, sectionView(for: $0)) }
        let totalVisibleHeight = pairs.reduce(CGFloat(0)) { $0 + $1.1.bounds.height }
        guard totalVisibleHeight > 40 else { return }

        let budget = pairs.reduce(CGFloat(0)) { $0 + (sectionHeightRatios[$1.0] ?? 0.33) }
        let safeBudget = budget > 0.01 ? budget : 1.0
        for (section, sectionView) in pairs {
            let fraction = sectionView.bounds.height / totalVisibleHeight
            visibleSectionWeights[section] = fraction
            sectionHeightRatios[section] = safeBudget * fraction
        }

        var updated: [SidebarSection: Double] = [:]
        for (section, ratio) in sectionHeightRatios {
            updated[section] = Double(ratio)
        }
        onSectionRatiosChanged?(updated)
    }
}

private struct WorkspaceRowSnapshot: Equatable {
    let id: UUID
    let name: String
    let rootPath: String
    let isActive: Bool
}

private enum TerminalSidebarRow: Equatable {
    case terminal(TerminalWorkItem, isExpanded: Bool)
    case subagent(parentTabID: UUID, workspaceID: UUID, subagent: AgentSubagentState)
}

private enum GitSidebarSectionKind: String, CaseIterable, Equatable {
    case staged
    case changes
    case stashes
}

private enum GitSidebarRow: Equatable {
    case sectionHeader(kind: GitSidebarSectionKind, title: String, count: Int, isCollapsed: Bool)
    case info(String)
    case entry(GitStatusEntry, staged: Bool)
    case stash(GitStashEntry)
}

private final class GitEntryContextPayload: NSObject {
    let entry: GitStatusEntry
    let staged: Bool
    let fileURL: URL

    init(entry: GitStatusEntry, staged: Bool, fileURL: URL) {
        self.entry = entry
        self.staged = staged
        self.fileURL = fileURL
    }
}

private final class GitSendToTerminalPayload: NSObject {
    let fileURL: URL
    let targetTerminalTabID: UUID

    init(fileURL: URL, targetTerminalTabID: UUID) {
        self.fileURL = fileURL
        self.targetTerminalTabID = targetTerminalTabID
    }
}

extension LeftSidebarViewController: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === gitContextMenu else { return }
        menu.removeAllItems()

        let row = gitTableView.clickedRow
        guard gitRows.indices.contains(row) else { return }

        switch gitRows[row] {
        case .sectionHeader, .info:
            return
        case .entry(let entry, let staged):
            guard let rootURL = activeWorkspaceRootURL else { return }
            let fileURL = rootURL.appendingPathComponent(entry.path).standardizedFileURL
            let payload = GitEntryContextPayload(entry: entry, staged: staged, fileURL: fileURL)

            let openDiffItem = NSMenuItem(
                title: "Open Diff",
                action: #selector(contextOpenDiffTapped(_:)),
                keyEquivalent: ""
            )
            openDiffItem.target = self
            openDiffItem.representedObject = payload
            menu.addItem(openDiffItem)

            let openDiffSplitItem = NSMenuItem(
                title: "Open Diff in Split Right",
                action: #selector(contextOpenDiffInSplitTapped(_:)),
                keyEquivalent: ""
            )
            openDiffSplitItem.target = self
            openDiffSplitItem.representedObject = payload
            menu.addItem(openDiffSplitItem)

            let openDiffStageItem = NSMenuItem(
                title: "Open Diff in Stage (⌥Click)",
                action: #selector(contextOpenDiffInStageTapped(_:)),
                keyEquivalent: ""
            )
            openDiffStageItem.target = self
            openDiffStageItem.representedObject = payload
            menu.addItem(openDiffStageItem)

            let openFileItem = NSMenuItem(
                title: "Open File",
                action: #selector(contextOpenFileTapped(_:)),
                keyEquivalent: ""
            )
            openFileItem.target = self
            openFileItem.representedObject = fileURL
            openFileItem.isEnabled = FileManager.default.fileExists(atPath: fileURL.path)
            menu.addItem(openFileItem)

            let openFileStageItem = NSMenuItem(
                title: "Open File in Stage",
                action: #selector(contextOpenFileInStageTapped(_:)),
                keyEquivalent: ""
            )
            openFileStageItem.target = self
            openFileStageItem.representedObject = fileURL
            openFileStageItem.isEnabled = FileManager.default.fileExists(atPath: fileURL.path)
            menu.addItem(openFileStageItem)

            menu.addItem(makeSendToTerminalMenuItem(for: fileURL))

            menu.addItem(.separator())

            let stageItem = NSMenuItem(
                title: staged ? "Unstage" : "Stage",
                action: #selector(contextToggleStageTapped(_:)),
                keyEquivalent: ""
            )
            stageItem.target = self
            stageItem.representedObject = payload
            menu.addItem(stageItem)

            if !staged {
                let discardItem = NSMenuItem(
                    title: "Discard Changes...",
                    action: #selector(contextDiscardTapped(_:)),
                    keyEquivalent: ""
                )
                discardItem.target = self
                discardItem.representedObject = payload
                menu.addItem(discardItem)
            }
        case .stash(let stash):
            let popItem = NSMenuItem(
                title: "Pop Stash",
                action: #selector(contextPopStashTapped(_:)),
                keyEquivalent: ""
            )
            popItem.target = self
            popItem.representedObject = stash
            menu.addItem(popItem)

            let applyItem = NSMenuItem(
                title: "Apply Stash",
                action: #selector(contextApplyStashTapped(_:)),
                keyEquivalent: ""
            )
            applyItem.target = self
            applyItem.representedObject = stash
            menu.addItem(applyItem)

            menu.addItem(.separator())

            let dropItem = NSMenuItem(
                title: "Drop Stash...",
                action: #selector(contextDropStashTapped(_:)),
                keyEquivalent: ""
            )
            dropItem.target = self
            dropItem.representedObject = stash
            menu.addItem(dropItem)
        }
    }

    private func makeSendToTerminalMenuItem(for fileURL: URL) -> NSMenuItem {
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
                    action: #selector(contextSendToTerminalTapped(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.representedObject = GitSendToTerminalPayload(
                    fileURL: fileURL,
                    targetTerminalTabID: target.tabID
                )
                submenu.addItem(item)
            }
        }

        sendItem.submenu = submenu
        return sendItem
    }
}

@MainActor
private final class SidebarPassthroughImageView: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor
private final class SidebarPassthroughLabel: NSTextField {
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

@MainActor
private final class SidebarHeaderToggleButton: NSButton {
    override var mouseDownCanMoveWindow: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        title = ""
        isBordered = false
        bezelStyle = .regularSquare
        focusRingType = .none
        setButtonType(.momentaryChange)
        translatesAutoresizingMaskIntoConstraints = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

@MainActor
private final class SidebarGitHeaderCellView: NSTableCellView, HTThemeRefreshable {
    private let toggleButton = SidebarHeaderToggleButton()
    private let chevronView = SidebarPassthroughImageView()
    private let label = SidebarPassthroughLabel(labelText: "")
    private let actionButton = HTHoverButton(
        symbolName: "plus",
        iconSize: 10,
        pointSize: 10,
        weight: .medium,
        cornerRadius: HTDesignTokens.Radius.xs
    )

    private var onToggle: (() -> Void)?
    private var onAction: (() -> Void)?
    private var isCollapsible = false
    private var isHovered = false
    private var hoverTrackingArea: NSTrackingArea?
    private var labelLeadingWithChevron: NSLayoutConstraint?
    private var labelLeadingWithoutChevron: NSLayoutConstraint?

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        wantsLayer = true
        layer?.cornerRadius = HTDesignTokens.Radius.xs

        toggleButton.target = self
        toggleButton.action = #selector(toggleTapped)

        chevronView.translatesAutoresizingMaskIntoConstraints = false
        chevronView.imageScaling = .scaleProportionallyDown

        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.textColor = HTColors.textSecondary
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false

        actionButton.target = self
        actionButton.action = #selector(actionTapped)
        actionButton.isHidden = true

        addSubview(toggleButton)
        addSubview(chevronView)
        addSubview(label)
        addSubview(actionButton)
        textField = label

        let withChevron = label.leadingAnchor.constraint(equalTo: chevronView.trailingAnchor, constant: 4)
        let withoutChevron = label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: HTDesignTokens.Spacing.sm)
        labelLeadingWithChevron = withChevron
        labelLeadingWithoutChevron = withoutChevron

        NSLayoutConstraint.activate([
            toggleButton.topAnchor.constraint(equalTo: topAnchor),
            toggleButton.leadingAnchor.constraint(equalTo: leadingAnchor),
            toggleButton.trailingAnchor.constraint(equalTo: trailingAnchor),
            toggleButton.bottomAnchor.constraint(equalTo: bottomAnchor),

            chevronView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            chevronView.centerYAnchor.constraint(equalTo: centerYAnchor),
            chevronView.widthAnchor.constraint(equalToConstant: 10),
            chevronView.heightAnchor.constraint(equalToConstant: 10),

            withChevron,
            label.trailingAnchor.constraint(lessThanOrEqualTo: actionButton.leadingAnchor, constant: -4),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),

            actionButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            actionButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            actionButton.widthAnchor.constraint(equalToConstant: 18),
            actionButton.heightAnchor.constraint(equalToConstant: 18),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configureCollapsible(
        title: String,
        isCollapsed: Bool,
        actionSymbol: String?,
        actionToolTip: String?,
        onToggle: @escaping () -> Void,
        onAction: (() -> Void)?
    ) {
        self.isCollapsible = true
        self.onToggle = onToggle
        self.onAction = onAction

        toggleButton.isHidden = false
        toggleButton.isEnabled = true

        label.stringValue = title
        chevronView.isHidden = false
        chevronView.image = NSImage(
            systemSymbolName: isCollapsed ? "chevron.right" : "chevron.down",
            accessibilityDescription: isCollapsed ? "Expand" : "Collapse"
        )
        labelLeadingWithoutChevron?.isActive = false
        labelLeadingWithChevron?.isActive = true

        if let actionSymbol, onAction != nil {
            actionButton.image = NSImage(systemSymbolName: actionSymbol, accessibilityDescription: actionToolTip)
            actionButton.toolTip = actionToolTip
            actionButton.isHidden = !isHovered
        } else {
            actionButton.isHidden = true
        }

        refreshTheme()
        window?.invalidateCursorRects(for: self)
    }

    func configureInfo(title: String) {
        self.isCollapsible = false
        self.onToggle = nil
        self.onAction = nil
        toggleButton.isHidden = true
        toggleButton.isEnabled = false
        label.stringValue = title
        chevronView.isHidden = true
        actionButton.isHidden = true
        labelLeadingWithChevron?.isActive = false
        labelLeadingWithoutChevron?.isActive = true
        isHovered = false
        refreshTheme()
        window?.invalidateCursorRects(for: self)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if isCollapsible {
            addCursorRect(bounds, cursor: .pointingHand)
        }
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
        guard isCollapsible else { return }
        isHovered = true
        if onAction != nil {
            actionButton.isHidden = false
        }
        refreshTheme()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        actionButton.isHidden = true
        refreshTheme()
    }

    @objc private func toggleTapped() {
        guard isCollapsible else { return }
        onToggle?()
    }

    @objc private func actionTapped() {
        onAction?()
    }

    func refreshTheme() {
        label.textColor = isHovered ? HTColors.textPrimary : HTColors.textSecondary
        chevronView.contentTintColor = isHovered ? HTColors.textPrimary : HTColors.textTertiary
        layer?.backgroundColor = (isHovered && isCollapsible)
            ? HTColors.rowHover.resolvedCGColor(in: self)
            : NSColor.clear.cgColor
        actionButton.refreshTheme()
    }
}

@MainActor
private final class SidebarHeaderTitleLabel: NSTextField, HTThemeRefreshable {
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

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        textColor = HTColors.textPrimary
    }

    func refreshTheme() {
        textColor = HTColors.textPrimary
    }
}

@MainActor
private final class SidebarBranchButton: NSControl, HTThemeRefreshable {
    private let iconView = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let chevronView = NSImageView()
    private var isHovered = false
    private var trackingArea: NSTrackingArea?

    override var mouseDownCanMoveWindow: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = HTDesignTokens.Radius.s
        translatesAutoresizingMaskIntoConstraints = false
        toolTip = "Switch Git Branch"

        iconView.image = HammertimeIcons.lucide("git-branch", size: 12, fallbackSymbol: "arrow.triangle.branch")
        iconView.imageScaling = .scaleProportionallyDown
        iconView.translatesAutoresizingMaskIntoConstraints = false

        label.font = .systemFont(ofSize: 11.5, weight: .medium)
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        chevronView.image = HammertimeIcons.lucide("chevrons-up-down", size: 10, fallbackSymbol: "chevron.up.chevron.down")
        chevronView.imageScaling = .scaleProportionallyDown
        chevronView.translatesAutoresizingMaskIntoConstraints = false

        addSubview(iconView)
        addSubview(label)
        addSubview(chevronView)

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 12),
            iconView.heightAnchor.constraint(equalToConstant: 12),

            label.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 5),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),

            chevronView.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 5),
            chevronView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            chevronView.centerYAnchor.constraint(equalTo: centerYAnchor),
            chevronView.widthAnchor.constraint(equalToConstant: 10),
            chevronView.heightAnchor.constraint(equalToConstant: 10),
        ])

        applyAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setBranchName(_ name: String, ahead: Int = 0, behind: Int = 0) {
        var parts = [name]
        if ahead > 0 {
            parts.append("↑\(ahead)")
        }
        if behind > 0 {
            parts.append("↓\(behind)")
        }
        label.stringValue = parts.joined(separator: " ")
        if ahead > 0 || behind > 0 {
            let syncSummary = [ahead > 0 ? "↑\(ahead)" : nil, behind > 0 ? "↓\(behind)" : nil]
                .compactMap { $0 }
                .joined(separator: " ")
            toolTip = "Switch Git Branch (\(name) \(syncSummary))"
        } else {
            toolTip = "Switch Git Branch (\(name))"
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area

        if let window {
            let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            let inside = bounds.contains(point)
            if isHovered != inside {
                isHovered = inside
                applyAppearance()
            }
        } else if isHovered {
            isHovered = false
            applyAppearance()
        }
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        applyAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        applyAppearance()
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled, let action else { return }
        sendAction(action, to: target)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    func refreshTheme() {
        applyAppearance()
    }

    private func applyAppearance() {
        let bg = isHovered ? HTColors.pillHover : HTColors.rowHover
        layer?.backgroundColor = bg.resolvedCGColor(in: self)
        iconView.contentTintColor = HTColors.textSecondary
        label.textColor = HTColors.textPrimary
        chevronView.contentTintColor = HTColors.textTertiary
    }
}

@MainActor
private final class SidebarInputContainerView: NSView, HTThemeRefreshable {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = HTDesignTokens.Radius.s
        layer?.borderWidth = 1
        translatesAutoresizingMaskIntoConstraints = false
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
        layer?.backgroundColor = HTColors.rowHover.resolvedCGColor(in: self)
        layer?.borderColor = HTColors.hairline.resolvedCGColor(in: self)
    }
}

@MainActor
private final class SidebarSectionContainerView: NSView, HTThemeRefreshable {
    var onAddTapped: (() -> Void)?
    var onSectionClicked: (() -> Void)?
    var onToggleCollapse: (() -> Void)?
    var onRefreshTheme: (() -> Void)?

    let contentView = NSView()
    private let headerView = NSView()
    private let headerToggleButton = SidebarHeaderToggleButton()
    private let chevronView = SidebarPassthroughImageView()
    private let titleLabel = SidebarPassthroughLabel(labelText: "")
    private let summaryLabel = SidebarPassthroughLabel(labelText: "")
    private let addButton: HTHoverButton?
    private var isFocused = false
    private var isCollapsed = false
    private var isHeaderHovered = false
    private var headerTrackingArea: NSTrackingArea?

    init(title: String, addSymbolName: String? = nil, addLucideName: String? = nil, addToolTip: String? = nil) {
        if addSymbolName != nil || addLucideName != nil {
            self.addButton = HTHoverButton(
                symbolName: addSymbolName,
                lucideName: addLucideName,
                iconSize: 13,
                pointSize: 12,
                weight: .regular,
                cornerRadius: HTDesignTokens.Radius.xs,
                toolTip: addToolTip
            )
        } else {
            self.addButton = nil
        }

        super.init(frame: .zero)
        clipsToBounds = true

        headerView.wantsLayer = true
        headerView.translatesAutoresizingMaskIntoConstraints = false

        headerToggleButton.target = self
        headerToggleButton.action = #selector(headerToggleTapped)

        chevronView.translatesAutoresizingMaskIntoConstraints = false
        chevronView.imageScaling = .scaleProportionallyDown
        chevronView.image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: "Collapse")

        titleLabel.stringValue = title
        titleLabel.font = .systemFont(ofSize: 12, weight: .medium)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        summaryLabel.font = HTTypography.micro
        summaryLabel.textColor = HTColors.textTertiary
        summaryLabel.lineBreakMode = .byTruncatingTail
        summaryLabel.translatesAutoresizingMaskIntoConstraints = false
        summaryLabel.isHidden = true

        contentView.translatesAutoresizingMaskIntoConstraints = false

        headerView.addSubview(headerToggleButton)
        headerView.addSubview(chevronView)
        headerView.addSubview(titleLabel)
        headerView.addSubview(summaryLabel)
        if let addButton {
            addButton.target = self
            addButton.action = #selector(addClicked)
            headerView.addSubview(addButton)
        }

        addSubview(headerView)
        addSubview(contentView)

        var constraints: [NSLayoutConstraint] = [
            headerView.topAnchor.constraint(equalTo: topAnchor),
            headerView.leadingAnchor.constraint(equalTo: leadingAnchor),
            headerView.trailingAnchor.constraint(equalTo: trailingAnchor),
            headerView.heightAnchor.constraint(equalToConstant: 28),

            headerToggleButton.topAnchor.constraint(equalTo: headerView.topAnchor),
            headerToggleButton.leadingAnchor.constraint(equalTo: headerView.leadingAnchor),
            headerToggleButton.trailingAnchor.constraint(equalTo: headerView.trailingAnchor),
            headerToggleButton.bottomAnchor.constraint(equalTo: headerView.bottomAnchor),

            chevronView.leadingAnchor.constraint(equalTo: headerView.leadingAnchor, constant: 8),
            chevronView.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
            chevronView.widthAnchor.constraint(equalToConstant: 10),
            chevronView.heightAnchor.constraint(equalToConstant: 10),

            titleLabel.leadingAnchor.constraint(equalTo: chevronView.trailingAnchor, constant: 5),
            titleLabel.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

            summaryLabel.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 6),
            summaryLabel.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

            contentView.topAnchor.constraint(equalTo: headerView.bottomAnchor),
            contentView.leadingAnchor.constraint(equalTo: leadingAnchor),
            contentView.trailingAnchor.constraint(equalTo: trailingAnchor),
            contentView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ]

        if let addButton {
            constraints.append(contentsOf: [
                addButton.trailingAnchor.constraint(equalTo: headerView.trailingAnchor, constant: -HTDesignTokens.Spacing.s),
                addButton.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
                addButton.widthAnchor.constraint(equalToConstant: 22),
                addButton.heightAnchor.constraint(equalToConstant: 22),
                summaryLabel.trailingAnchor.constraint(lessThanOrEqualTo: addButton.leadingAnchor, constant: -6),
            ])
        } else {
            constraints.append(
                summaryLabel.trailingAnchor.constraint(lessThanOrEqualTo: headerView.trailingAnchor, constant: -8)
            )
        }

        NSLayoutConstraint.activate(constraints)
        applyFocusAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setCollapsed(_ collapsed: Bool, summary: String?) {
        isCollapsed = collapsed
        contentView.isHidden = collapsed
        chevronView.image = NSImage(
            systemSymbolName: collapsed ? "chevron.right" : "chevron.down",
            accessibilityDescription: collapsed ? "Expand" : "Collapse"
        )
        if collapsed, let summary, !summary.isEmpty {
            summaryLabel.stringValue = summary
            summaryLabel.isHidden = false
        } else {
            summaryLabel.isHidden = true
        }
        applyFocusAppearance()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let headerTrackingArea {
            headerView.removeTrackingArea(headerTrackingArea)
        }
        let area = NSTrackingArea(
            rect: headerView.bounds,
            options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        headerView.addTrackingArea(area)
        headerTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHeaderHovered = true
        applyFocusAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHeaderHovered = false
        applyFocusAppearance()
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if onToggleCollapse != nil {
            addCursorRect(headerView.frame, cursor: .pointingHand)
        }
    }

    override func mouseDown(with event: NSEvent) {
        onSectionClicked?()
        super.mouseDown(with: event)
    }

    @objc private func headerToggleTapped() {
        if let onToggleCollapse {
            onToggleCollapse()
        } else {
            onSectionClicked?()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyFocusAppearance()
    }

    func setFocused(_ focused: Bool) {
        guard isFocused != focused else { return }
        isFocused = focused
        applyFocusAppearance()
    }

    func refreshTheme() {
        applyFocusAppearance()
        onRefreshTheme?()
    }

    private func applyFocusAppearance() {
        titleLabel.textColor = (isFocused || isHeaderHovered) ? HTColors.textPrimary : HTColors.textSecondary
        chevronView.contentTintColor = isHeaderHovered ? HTColors.textPrimary : HTColors.textSecondary
        summaryLabel.textColor = HTColors.textSecondary
        if isHeaderHovered && onToggleCollapse != nil {
            headerView.layer?.backgroundColor = HTColors.pillHover.resolvedCGColor(in: headerView)
        } else {
            headerView.layer?.backgroundColor = HTColors.islandElevated.withAlphaComponent(0.65).resolvedCGColor(in: headerView)
        }
        headerView.layer?.borderWidth = 0.75
        headerView.layer?.borderColor = HTColors.hairline.resolvedCGColor(in: headerView)
    }

    @objc private func addClicked() {
        onAddTapped?()
    }
}

@MainActor
private final class WorkspaceRowCellView: NSView, HTThemeRefreshable {
    private let folderIcon = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let closeButton = HTHoverButton(
        symbolName: "xmark",
        lucideName: "x",
        iconSize: 11,
        pointSize: 9.5,
        weight: .medium,
        cornerRadius: HTDesignTokens.Radius.xs,
        toolTip: "Close Workspace"
    )
    private var isActiveRow = false
    private var onClose: (() -> Void)?

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier

        folderIcon.image = HammertimeIcons.lucide("folder", size: 14, fallbackSymbol: "folder")
        folderIcon.imageScaling = .scaleProportionallyDown
        folderIcon.translatesAutoresizingMaskIntoConstraints = false

        nameLabel.font = .systemFont(ofSize: 13, weight: .regular)
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        closeButton.target = self
        closeButton.action = #selector(closeTapped)
        closeButton.normalTintColor = HTColors.textTertiary

        addSubview(folderIcon)
        addSubview(nameLabel)
        addSubview(closeButton)

        NSLayoutConstraint.activate([
            folderIcon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            folderIcon.centerYAnchor.constraint(equalTo: centerYAnchor),
            folderIcon.widthAnchor.constraint(equalToConstant: 15),
            folderIcon.heightAnchor.constraint(equalToConstant: 15),

            nameLabel.leadingAnchor.constraint(equalTo: folderIcon.trailingAnchor, constant: 8),
            nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: closeButton.leadingAnchor, constant: -4),
            nameLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            closeButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            closeButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 18),
            closeButton.heightAnchor.constraint(equalToConstant: 18),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(workspace: WorkspaceContext, isActive: Bool, onClose: @escaping () -> Void) {
        self.onClose = onClose
        self.isActiveRow = isActive
        nameLabel.stringValue = workspace.name
        nameLabel.font = .systemFont(ofSize: 13, weight: isActive ? .medium : .regular)
        toolTip = workspace.rootURL.path
        refreshTheme()
    }

    func refreshTheme() {
        let color = isActiveRow ? HTColors.textPrimary : HTColors.textSecondary
        nameLabel.textColor = color
        folderIcon.contentTintColor = color
        closeButton.normalTintColor = HTColors.textTertiary
    }

    @objc private func closeTapped() {
        onClose?()
    }
}

@MainActor
private final class TerminalWorkRowCellView: NSView, HTThemeRefreshable {
    private let expandButton = HTHoverButton(
        symbolName: "chevron.right",
        lucideName: "chevron-right",
        iconSize: 10,
        pointSize: 9,
        weight: .medium,
        cornerRadius: HTDesignTokens.Radius.xs,
        toolTip: "Toggle Subagents"
    )
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let statusBadgeLabel = NSTextField(labelWithString: "")
    private let taskLabel = NSTextField(labelWithString: "")
    private let statusDot = NSView()
    private let closeButton = HTHoverButton(
        symbolName: "xmark",
        lucideName: "x",
        iconSize: 11,
        pointSize: 9.5,
        weight: .medium,
        cornerRadius: HTDesignTokens.Radius.xs,
        toolTip: "Close Terminal"
    )

    private var iconLeadingDefaultConstraint: NSLayoutConstraint?
    private var iconLeadingWithExpandConstraint: NSLayoutConstraint?
    private var topRowCenterYConstraint: NSLayoutConstraint?
    private var topRowTopConstraint: NSLayoutConstraint?
    private var subtitleLeadingConstraint: NSLayoutConstraint?
    private var subtitleTrailingConstraint: NSLayoutConstraint?
    private var titleTrailingToBadgeConstraint: NSLayoutConstraint?

    private var lastTitleUsesStatusColor = false
    private var lastStatusColor: NSColor?
    private var lastDotColor: NSColor?
    private var onToggleExpand: (() -> Void)?
    private var onClose: (() -> Void)?

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier

        expandButton.target = self
        expandButton.action = #selector(expandTapped)
        expandButton.normalTintColor = HTColors.textTertiary
        expandButton.isHidden = true

        iconView.image = HammertimeIcons.lucide("terminal", size: 13, fallbackSymbol: "terminal")
        iconView.imageScaling = .scaleProportionallyDown
        iconView.contentTintColor = HTColors.textSecondary
        iconView.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = .systemFont(ofSize: 12.5, weight: .regular)
        titleLabel.textColor = HTColors.textPrimary
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.usesSingleLineMode = true
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        subtitleLabel.font = .systemFont(ofSize: 11, weight: .regular)
        subtitleLabel.textColor = HTColors.textSecondary
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.usesSingleLineMode = true
        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        statusBadgeLabel.font = .systemFont(ofSize: 10, weight: .medium)
        statusBadgeLabel.lineBreakMode = .byClipping
        statusBadgeLabel.translatesAutoresizingMaskIntoConstraints = false
        statusBadgeLabel.setContentHuggingPriority(.required, for: .horizontal)
        statusBadgeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        statusBadgeLabel.isHidden = true

        taskLabel.font = .systemFont(ofSize: 11, weight: .regular)
        taskLabel.textColor = HTColors.textSecondary
        taskLabel.lineBreakMode = .byTruncatingTail
        taskLabel.usesSingleLineMode = true
        taskLabel.translatesAutoresizingMaskIntoConstraints = false
        taskLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        taskLabel.isHidden = true

        statusDot.wantsLayer = true
        statusDot.layer?.cornerRadius = 3
        statusDot.translatesAutoresizingMaskIntoConstraints = false

        closeButton.target = self
        closeButton.action = #selector(closeTapped)
        closeButton.normalTintColor = HTColors.textTertiary

        addSubview(expandButton)
        addSubview(iconView)
        addSubview(titleLabel)
        addSubview(subtitleLabel)
        addSubview(statusBadgeLabel)
        addSubview(taskLabel)
        addSubview(statusDot)
        addSubview(closeButton)

        let defaultLeading = iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14)
        let expandedLeading = iconView.leadingAnchor.constraint(equalTo: expandButton.trailingAnchor, constant: 2)
        iconLeadingDefaultConstraint = defaultLeading
        iconLeadingWithExpandConstraint = expandedLeading

        let centerY = iconView.centerYAnchor.constraint(equalTo: centerYAnchor)
        let topAnchorConstraint = iconView.topAnchor.constraint(equalTo: topAnchor, constant: 8)
        topRowCenterYConstraint = centerY
        topRowTopConstraint = topAnchorConstraint

        let subLeading = subtitleLabel.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 6)
        let subTrailing = subtitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: statusBadgeLabel.leadingAnchor, constant: -6)
        let titleTrailing = titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: statusBadgeLabel.leadingAnchor, constant: -6)
        subtitleLeadingConstraint = subLeading
        subtitleTrailingConstraint = subTrailing
        titleTrailingToBadgeConstraint = titleTrailing

        NSLayoutConstraint.activate([
            expandButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            expandButton.centerYAnchor.constraint(equalTo: iconView.centerYAnchor),
            expandButton.widthAnchor.constraint(equalToConstant: 16),
            expandButton.heightAnchor.constraint(equalToConstant: 16),

            defaultLeading,
            centerY,
            iconView.widthAnchor.constraint(equalToConstant: 14),
            iconView.heightAnchor.constraint(equalToConstant: 14),

            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 8),
            titleLabel.centerYAnchor.constraint(equalTo: iconView.centerYAnchor),

            subLeading,
            subTrailing,
            subtitleLabel.centerYAnchor.constraint(equalTo: iconView.centerYAnchor),

            statusBadgeLabel.trailingAnchor.constraint(equalTo: statusDot.leadingAnchor, constant: -5),
            statusBadgeLabel.centerYAnchor.constraint(equalTo: iconView.centerYAnchor),

            statusDot.trailingAnchor.constraint(equalTo: closeButton.leadingAnchor, constant: -6),
            statusDot.centerYAnchor.constraint(equalTo: iconView.centerYAnchor),
            statusDot.widthAnchor.constraint(equalToConstant: 6),
            statusDot.heightAnchor.constraint(equalToConstant: 6),

            closeButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            closeButton.centerYAnchor.constraint(equalTo: iconView.centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 18),
            closeButton.heightAnchor.constraint(equalToConstant: 18),

            taskLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            taskLabel.trailingAnchor.constraint(equalTo: closeButton.leadingAnchor, constant: -6),
            taskLabel.topAnchor.constraint(equalTo: iconView.bottomAnchor, constant: 4),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(
        item: TerminalWorkItem,
        showAgentStatus: Bool = false,
        isExpanded: Bool = false,
        onToggleExpand: (() -> Void)? = nil,
        onClose: @escaping () -> Void
    ) {
        self.onToggleExpand = onToggleExpand
        self.onClose = onClose

        let folder = item.session.workingDirectory.lastPathComponent
        let location = (folder.isEmpty || folder == item.workspaceName)
            ? item.workspaceName
            : "\(item.workspaceName)/\(folder)"

        let agentState = item.session.agentState
        let useAgentChrome = showAgentStatus && agentState.isActiveOrAnnotated

        if useAgentChrome {
            let hasSubagents = !agentState.subagents.isEmpty
            expandButton.isHidden = !hasSubagents
            iconLeadingDefaultConstraint?.isActive = !hasSubagents
            iconLeadingWithExpandConstraint?.isActive = hasSubagents
            if hasSubagents {
                let iconName = isExpanded ? "chevron-down" : "chevron-right"
                let fallback = isExpanded ? "chevron.down" : "chevron.right"
                expandButton.image = HammertimeIcons.lucide(iconName, size: 10, fallbackSymbol: fallback)
            }

            let (dotColor, badgeText) = agentStatusAppearance(agentState.status)
            lastDotColor = dotColor
            lastStatusColor = dotColor
            statusDot.layer?.backgroundColor = dotColor.resolvedCGColor(in: self)
            if let badgeText {
                statusBadgeLabel.stringValue = badgeText
                statusBadgeLabel.textColor = dotColor
                statusBadgeLabel.isHidden = false
            } else {
                statusBadgeLabel.stringValue = ""
                statusBadgeLabel.isHidden = true
            }

            if let subtitle = agentState.displaySubtitle, !subtitle.isEmpty {
                titleLabel.stringValue = subtitle
                titleLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
                let useStatusColor = (agentState.status == .needsInput || agentState.status == .error)
                lastTitleUsesStatusColor = useStatusColor
                titleLabel.textColor = useStatusColor ? dotColor : HTColors.textPrimary
                titleLabel.toolTip = subtitle

                subtitleLabel.stringValue = ""
                subtitleLabel.isHidden = true
                subtitleLeadingConstraint?.isActive = false
                subtitleTrailingConstraint?.isActive = false
                titleTrailingToBadgeConstraint?.isActive = true

                taskLabel.stringValue = "\(item.session.title) · \(location)"
                taskLabel.textColor = HTColors.textSecondary
                taskLabel.isHidden = false

                topRowCenterYConstraint?.isActive = false
                topRowTopConstraint?.isActive = true
            } else {
                lastTitleUsesStatusColor = false
                applyCompactOneLineLayout(title: item.session.title, location: location)
            }
        } else {
            lastTitleUsesStatusColor = false
            lastStatusColor = nil
            expandButton.isHidden = true
            iconLeadingWithExpandConstraint?.isActive = false
            iconLeadingDefaultConstraint?.isActive = true
            statusBadgeLabel.stringValue = ""
            statusBadgeLabel.isHidden = true
            applyCompactOneLineLayout(title: item.session.title, location: location)

            let dotColor: NSColor
            switch item.session.activity {
            case .running:
                dotColor = HTColors.runningGreen
            case .bell:
                dotColor = HTColors.bellAmber
            case .idle:
                dotColor = HTColors.textTertiary
            }
            lastDotColor = dotColor
            statusDot.layer?.backgroundColor = dotColor.resolvedCGColor(in: self)
        }
        iconView.contentTintColor = HTColors.textSecondary
        subtitleLabel.textColor = HTColors.textSecondary
        expandButton.normalTintColor = HTColors.textTertiary
        closeButton.normalTintColor = HTColors.textTertiary
    }

    func refreshTheme() {
        iconView.contentTintColor = HTColors.textSecondary
        titleLabel.textColor = lastTitleUsesStatusColor ? (lastStatusColor ?? HTColors.textPrimary) : HTColors.textPrimary
        subtitleLabel.textColor = HTColors.textSecondary
        taskLabel.textColor = HTColors.textSecondary
        if let lastDotColor {
            statusDot.layer?.backgroundColor = lastDotColor.resolvedCGColor(in: self)
        }
        expandButton.normalTintColor = HTColors.textTertiary
        closeButton.normalTintColor = HTColors.textTertiary
    }

    private func applyCompactOneLineLayout(title: String, location: String) {
        titleLabel.stringValue = title
        titleLabel.font = .systemFont(ofSize: 12.5, weight: .regular)
        titleLabel.textColor = HTColors.textPrimary
        titleLabel.toolTip = nil

        titleTrailingToBadgeConstraint?.isActive = false
        subtitleLeadingConstraint?.isActive = true
        subtitleTrailingConstraint?.isActive = true
        subtitleLabel.stringValue = location
        subtitleLabel.isHidden = false

        taskLabel.stringValue = ""
        taskLabel.isHidden = true

        topRowTopConstraint?.isActive = false
        topRowCenterYConstraint?.isActive = true
    }

    private func agentStatusAppearance(_ status: AgentSessionStatus) -> (NSColor, String?) {
        switch status {
        case .working:
            return (HTColors.runningGreen, "Working")
        case .needsInput:
            return (HTColors.bellAmber, "Needs Input")
        case .done:
            return (HTColors.accentBlue, "Done")
        case .error:
            return (HTColors.gitDeleted, "Error")
        case .idle:
            return (HTColors.textTertiary, nil)
        }
    }

    @objc private func expandTapped() {
        onToggleExpand?()
    }

    @objc private func closeTapped() {
        onClose?()
    }
}

@MainActor
private final class TerminalSubagentRowCellView: NSView {
    private let statusDot = NSView()
    private let nameLabel = NSTextField(labelWithString: "")

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier

        statusDot.wantsLayer = true
        statusDot.layer?.cornerRadius = 2.5
        statusDot.translatesAutoresizingMaskIntoConstraints = false

        nameLabel.font = .systemFont(ofSize: 11, weight: .regular)
        nameLabel.textColor = HTColors.textSecondary
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.usesSingleLineMode = true
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        addSubview(statusDot)
        addSubview(nameLabel)

        NSLayoutConstraint.activate([
            statusDot.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 34),
            statusDot.centerYAnchor.constraint(equalTo: centerYAnchor),
            statusDot.widthAnchor.constraint(equalToConstant: 5),
            statusDot.heightAnchor.constraint(equalToConstant: 5),

            nameLabel.leadingAnchor.constraint(equalTo: statusDot.trailingAnchor, constant: 6),
            nameLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            nameLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(subagent: AgentSubagentState) {
        nameLabel.stringValue = subagent.name
        switch subagent.status {
        case .working:
            statusDot.layer?.backgroundColor = HTColors.runningGreen.resolvedCGColor(in: self)
            nameLabel.textColor = HTColors.textPrimary
        case .needsInput:
            statusDot.layer?.backgroundColor = HTColors.bellAmber.resolvedCGColor(in: self)
            nameLabel.textColor = HTColors.bellAmber
        case .error:
            statusDot.layer?.backgroundColor = HTColors.gitDeleted.resolvedCGColor(in: self)
            nameLabel.textColor = HTColors.gitDeleted
        case .done, .idle:
            statusDot.layer?.backgroundColor = HTColors.textTertiary.resolvedCGColor(in: self)
            nameLabel.textColor = HTColors.textSecondary
        }
    }
}

@MainActor
private final class GitEntryCellView: NSView, HTThemeRefreshable {
    private let statusLabel = NSTextField(labelWithString: "")
    private let pathLabel = NSTextField(labelWithString: "")
    private let actionButton = HTHoverButton(
        symbolName: "plus",
        lucideName: "plus",
        iconSize: 11,
        pointSize: 10.5,
        weight: .medium,
        cornerRadius: HTDesignTokens.Radius.xs
    )
    private var onAction: (() -> Void)?

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier

        statusLabel.font = .monospacedSystemFont(ofSize: 11, weight: .semibold)
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.setContentHuggingPriority(.required, for: .horizontal)

        pathLabel.font = .systemFont(ofSize: 12)
        pathLabel.textColor = HTColors.textPrimary
        pathLabel.lineBreakMode = .byTruncatingHead
        pathLabel.translatesAutoresizingMaskIntoConstraints = false
        pathLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        actionButton.target = self
        actionButton.action = #selector(actionTapped)
        actionButton.setContentHuggingPriority(.required, for: .horizontal)

        addSubview(statusLabel)
        addSubview(pathLabel)
        addSubview(actionButton)

        NSLayoutConstraint.activate([
            statusLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            statusLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            pathLabel.leadingAnchor.constraint(equalTo: statusLabel.trailingAnchor, constant: 6),
            pathLabel.trailingAnchor.constraint(lessThanOrEqualTo: actionButton.leadingAnchor, constant: -6),
            pathLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            actionButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            actionButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            actionButton.widthAnchor.constraint(equalToConstant: 20),
            actionButton.heightAnchor.constraint(equalToConstant: 20),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(entry: GitStatusEntry, staged: Bool, onAction: @escaping () -> Void) {
        self.onAction = onAction
        let kind = staged ? entry.stagedStatus : entry.unstagedStatus
        let (letter, color) = badge(for: kind)
        statusLabel.stringValue = letter
        statusLabel.textColor = color
        pathLabel.stringValue = entry.path
        pathLabel.textColor = HTColors.textPrimary
        let iconName = staged ? "minus" : "plus"
        actionButton.image = HammertimeIcons.lucide(iconName, size: 11, fallbackSymbol: iconName)
        actionButton.imageScaling = .scaleProportionallyDown
        actionButton.setAccessibilityLabel(staged ? "Unstage" : "Stage")
        actionButton.toolTip = staged ? "Unstage file" : "Stage file"
    }

    func refreshTheme() {
        pathLabel.textColor = HTColors.textPrimary
    }

    private func badge(for kind: GitFileChangeKind?) -> (String, NSColor) {
        switch kind {
        case .modified: return ("M", HTColors.gitModified)
        case .added: return ("A", HTColors.gitAdded)
        case .deleted: return ("D", HTColors.gitDeleted)
        case .renamed: return ("R", HTColors.accentBlue)
        case .copied: return ("C", HTColors.accentBlue)
        case .typeChanged: return ("T", HTColors.gitModified)
        case .unmerged: return ("U", HTColors.gitDeleted)
        case .untracked: return ("?", HTColors.gitAdded)
        case nil: return (" ", HTColors.textSecondary)
        }
    }

    @objc private func actionTapped() {
        onAction?()
    }
}

@MainActor
private final class GitStashCellView: NSView, HTThemeRefreshable {
    private let refLabel = NSTextField(labelWithString: "")
    private let messageLabel = NSTextField(labelWithString: "")
    private let popButton = HTHoverButton(
        symbolName: "arrow.uturn.backward",
        lucideName: "undo-2",
        iconSize: 11,
        pointSize: 10.5,
        weight: .medium,
        cornerRadius: HTDesignTokens.Radius.xs,
        toolTip: "Pop Stash"
    )
    private var onPop: (() -> Void)?

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier

        messageLabel.font = .systemFont(ofSize: 12)
        messageLabel.textColor = HTColors.textPrimary
        messageLabel.lineBreakMode = .byTruncatingTail
        messageLabel.usesSingleLineMode = true
        messageLabel.translatesAutoresizingMaskIntoConstraints = false
        messageLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        refLabel.font = .monospacedSystemFont(ofSize: 10.5, weight: .regular)
        refLabel.textColor = HTColors.textTertiary
        refLabel.translatesAutoresizingMaskIntoConstraints = false
        refLabel.setContentHuggingPriority(.required, for: .horizontal)
        refLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        popButton.target = self
        popButton.action = #selector(popTapped)
        popButton.setContentHuggingPriority(.required, for: .horizontal)

        addSubview(messageLabel)
        addSubview(refLabel)
        addSubview(popButton)

        NSLayoutConstraint.activate([
            messageLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            messageLabel.trailingAnchor.constraint(lessThanOrEqualTo: refLabel.leadingAnchor, constant: -6),
            messageLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            refLabel.trailingAnchor.constraint(equalTo: popButton.leadingAnchor, constant: -4),
            refLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            popButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            popButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            popButton.widthAnchor.constraint(equalToConstant: 20),
            popButton.heightAnchor.constraint(equalToConstant: 20),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(stash: GitStashEntry, onPop: @escaping () -> Void) {
        self.onPop = onPop
        messageLabel.stringValue = stash.message
        messageLabel.textColor = HTColors.textPrimary
        refLabel.stringValue = stash.reference
        refLabel.textColor = HTColors.textTertiary
        toolTip = "\(stash.reference): \(stash.message)"
    }

    func refreshTheme() {
        messageLabel.textColor = HTColors.textPrimary
        refLabel.textColor = HTColors.textTertiary
    }

    @objc private func popTapped() {
        onPop?()
    }
}
