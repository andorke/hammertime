import AppKit
import HammertimeCore

@MainActor
final class WorkspacePodsListViewController: NSViewController, HTThemeRefreshable {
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

    /// Optional filter predicate injected by Change 3 (All / WT / Local).
    var terminalFilterPredicate: ((TerminalWorkItem) -> Bool)?

    /// Optional isolation chip provider injected by Change 3.
    var isolationPresentationProvider: ((TerminalWorkItem) -> (mode: HTIsolationChipView.IsolationMode?, label: String?, canPromote: Bool, canMerge: Bool))?

    /// Accessory slot above the pods scroll view (for Change 3 `All / WT / Local` segmented pill).
    let headerFilterAccessoryContainer = NSView()

    private let scrollView = NSScrollView()
    private let flippedDocumentView = PodsFlippedView()
    private let cardsStack = NSStackView()
    private let emptyStateLabel = NSTextField(wrappingLabelWithString: "Open a workspace folder to start")

    private var cardsByWorkspaceID: [UUID: WorkspacePodCardView] = [:]
    private let otherSessionsCard = OtherSessionsPodCardView()
    private var filterHeightConstraint: NSLayoutConstraint?

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 400))
        root.wantsLayer = true
        view = root

        headerFilterAccessoryContainer.translatesAutoresizingMaskIntoConstraints = false
        headerFilterAccessoryContainer.isHidden = true

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder

        flippedDocumentView.translatesAutoresizingMaskIntoConstraints = false
        cardsStack.orientation = .vertical
        cardsStack.alignment = .leading
        cardsStack.spacing = 10
        cardsStack.translatesAutoresizingMaskIntoConstraints = false
        flippedDocumentView.addSubview(cardsStack)

        scrollView.documentView = flippedDocumentView

        otherSessionsCard.onContinueSession = { [weak self] item in
            self?.onContinueRadarSession?(item)
        }
        otherSessionsCard.onOpenRadar = { [weak self] in
            self?.onOpenSessionRadar?()
        }
        otherSessionsCard.isHidden = true

        emptyStateLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyStateLabel.font = HTTypography.caption
        emptyStateLabel.alignment = .center
        emptyStateLabel.isHidden = true

        view.addSubview(headerFilterAccessoryContainer)
        view.addSubview(scrollView)
        view.addSubview(emptyStateLabel)

        let filterZero = headerFilterAccessoryContainer.heightAnchor.constraint(equalToConstant: 0)
        filterHeightConstraint = filterZero

        NSLayoutConstraint.activate([
            headerFilterAccessoryContainer.topAnchor.constraint(equalTo: view.topAnchor),
            headerFilterAccessoryContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            headerFilterAccessoryContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            filterZero,

            scrollView.topAnchor.constraint(equalTo: headerFilterAccessoryContainer.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            flippedDocumentView.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            flippedDocumentView.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            flippedDocumentView.trailingAnchor.constraint(equalTo: scrollView.contentView.trailingAnchor),
            flippedDocumentView.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),

            cardsStack.topAnchor.constraint(equalTo: flippedDocumentView.topAnchor, constant: 8),
            cardsStack.leadingAnchor.constraint(equalTo: flippedDocumentView.leadingAnchor, constant: 6),
            cardsStack.trailingAnchor.constraint(equalTo: flippedDocumentView.trailingAnchor, constant: -6),
            cardsStack.bottomAnchor.constraint(equalTo: flippedDocumentView.bottomAnchor, constant: -10),

            emptyStateLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            emptyStateLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            emptyStateLabel.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 16),
            emptyStateLabel.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -16),
        ])

        refreshTheme()
    }

    func setHeaderFilterAccessory(_ accessory: NSView?, height: CGFloat = 30) {
        loadViewIfNeeded()
        for sub in headerFilterAccessoryContainer.subviews {
            sub.removeFromSuperview()
        }
        if let accessory {
            accessory.translatesAutoresizingMaskIntoConstraints = false
            headerFilterAccessoryContainer.addSubview(accessory)
            NSLayoutConstraint.activate([
                accessory.topAnchor.constraint(equalTo: headerFilterAccessoryContainer.topAnchor, constant: 4),
                accessory.leadingAnchor.constraint(equalTo: headerFilterAccessoryContainer.leadingAnchor),
                accessory.trailingAnchor.constraint(equalTo: headerFilterAccessoryContainer.trailingAnchor),
                accessory.bottomAnchor.constraint(equalTo: headerFilterAccessoryContainer.bottomAnchor, constant: -2),
            ])
            headerFilterAccessoryContainer.isHidden = false
            filterHeightConstraint?.constant = height
        } else {
            headerFilterAccessoryContainer.isHidden = true
            filterHeightConstraint?.constant = 0
        }
    }

    func update(
        appState: AppWorkspaceState,
        gitStatuses: [UUID: GitRepositoryStatus],
        agents: [AgentPreset],
        showAgentStatus: Bool,
        radarSnapshot: SessionRadarSnapshot = SessionRadarSnapshot()
    ) {
        loadViewIfNeeded()

        let workspaces = appState.workspaces
        let unmatchedSessions = radarSnapshot.unmatchedExternalAndRecentItems
        emptyStateLabel.isHidden = !(workspaces.isEmpty && unmatchedSessions.isEmpty)

        let validWSIDs = Set(workspaces.map(\.id))
        for (wsID, card) in cardsByWorkspaceID where !validWSIDs.contains(wsID) {
            cardsStack.removeArrangedSubview(card)
            card.removeFromSuperview()
            cardsByWorkspaceID.removeValue(forKey: wsID)
        }

        let allWorks = appState.allTerminalWorks()
        let worksByWS = Dictionary(grouping: allWorks, by: \.workspaceID)
        let visibleSlots = appState.visibleStageTerminalSlots()
        let visibleSlotByTabID = Dictionary(uniqueKeysWithValues: visibleSlots.map { ($0.work.tabID, $0) })
        let collapsedRadarPaths = Set(HammertimeAppDelegate.sharedUIStateStore.cachedLoad().collapsedRadarWorkspaceIDs)

        for (index, workspace) in workspaces.enumerated() {
            let wsID = workspace.id
            let rawWorks = worksByWS[wsID] ?? []
            let filteredWorks = terminalFilterPredicate.map { pred in rawWorks.filter(pred) } ?? rawWorks
            let summary = TerminalSmartTitleResolver.summarizePod(works: rawWorks)
            let branchName = gitStatuses[wsID]?.branch.head

            let rowModels: [WorkspacePodTerminalRowModel] = filteredWorks.map { work in
                let presentation = TerminalSmartTitleResolver.resolve(
                    session: work.session,
                    branchName: branchName,
                    workspaceName: workspace.name
                )
                let iso: (mode: HTIsolationChipView.IsolationMode?, label: String?, canPromote: Bool, canMerge: Bool) =
                    isolationPresentationProvider?(work) ?? (nil, nil, false, false)
                let slot = visibleSlotByTabID[work.tabID]
                return WorkspacePodTerminalRowModel(
                    work: work,
                    presentation: presentation,
                    slotBadge: slot?.badge,
                    isFocusedOnStage: slot?.isFocused ?? false,
                    showAgentStatus: showAgentStatus,
                    isolationChipMode: iso.mode,
                    isolationChipLabel: iso.label,
                    canPromoteToWorktree: iso.canPromote,
                    canMergeWorktree: iso.canMerge
                )
            }

            let cardModel = WorkspacePodCardModel(
                workspaceID: wsID,
                name: workspace.name,
                rootPath: workspace.rootURL.path,
                branchName: branchName,
                isActiveWorkspace: wsID == appState.activeWorkspaceID,
                isCollapsed: appState.collapsedWorkspaceIDs.contains(wsID),
                isRadarCollapsed: collapsedRadarPaths.contains(workspace.rootURL.path),
                summary: summary,
                terminalRows: rowModels,
                radarSessions: radarSnapshot.externalItems(forWorkspaceID: wsID),
                agents: agents
            )

            let card: WorkspacePodCardView
            if let existing = cardsByWorkspaceID[wsID] {
                card = existing
            } else {
                card = WorkspacePodCardView()
                card.onSelectWorkspace = { [weak self] in self?.onSelectWorkspace?(wsID) }
                card.onToggleCollapse = { [weak self] in self?.onToggleWorkspaceCollapse?(wsID) }
                card.onCloseWorkspace = { [weak self] in self?.onCloseWorkspace?(wsID) }
                card.onNewTerminal = { [weak self] in self?.onNewTerminalInWorkspace?(wsID) }
                card.onNewWorktree = onNewWorktreeInWorkspace != nil ? { [weak self] in self?.onNewWorktreeInWorkspace?(wsID) } : nil
                card.onLaunchAgent = { [weak self] preset in self?.onLaunchAgentInWorkspace?(wsID, preset) }
                card.onFocusTerminal = { [weak self] tabID in self?.onFocusTerminalWork?(wsID, tabID) }
                card.onSplitTerminal = { [weak self] tabID in self?.onSplitTerminalWork?(wsID, tabID) }
                card.onCloseTerminal = { [weak self] tabID in self?.onCloseTerminalWork?(wsID, tabID) }
                card.onRenameTerminal = { [weak self] tabID in
                    guard let self else { return }
                    let existingName = rawWorks.first(where: { $0.tabID == tabID })?.session.manualTitle ?? ""
                    if let result = HammertimeNamePrompt.run(
                        title: "Rename Terminal Session",
                        subtitle: "Leave empty to restore automatic smart title:",
                        placeholder: "e.g. Auth Refactor",
                        confirmTitle: "Save",
                        initialValue: existingName,
                        allowEmpty: true,
                        relativeTo: self.view.window
                    ) {
                        let trimmed = result.trimmingCharacters(in: .whitespacesAndNewlines)
                        self.onRenameTerminalWork?(wsID, tabID, trimmed.isEmpty ? nil : trimmed)
                    }
                }
                card.onClearManualTitle = { [weak self] tabID in
                    self?.onRenameTerminalWork?(wsID, tabID, nil)
                }
                card.onPromoteTerminalToWorktree = { [weak self] tabID in
                    self?.onPromoteTerminalToWorktree?(wsID, tabID)
                }
                card.onMergeTerminalWorktree = { [weak self] tabID in
                    self?.onMergeTerminalWorktree?(wsID, tabID)
                }
                card.onContinueRadarSession = { [weak self] item in
                    self?.onContinueRadarSession?(item)
                }
                card.onOpenSessionRadar = { [weak self] in
                    self?.onOpenSessionRadar?()
                }
                cardsByWorkspaceID[wsID] = card
            }
            card.onNewWorktree = onNewWorktreeInWorkspace != nil ? { [weak self] in self?.onNewWorktreeInWorkspace?(wsID) } : nil

            if index >= cardsStack.arrangedSubviews.count || cardsStack.arrangedSubviews[index] !== card {
                if card.superview === cardsStack {
                    cardsStack.removeArrangedSubview(card)
                }
                cardsStack.insertArrangedSubview(card, at: min(index, cardsStack.arrangedSubviews.count))
                card.widthAnchor.constraint(equalTo: cardsStack.widthAnchor).isActive = true
            }
            card.update(cardModel)
        }

        // Mount or hide the universal "Другие сессии на Mac (N)" card at the bottom of the pods stack.
        updateOtherSessionsCard(unmatchedSessions, hasWorkspaces: !workspaces.isEmpty)
    }

    /// Lightweight radar-only refresh used by background 3.5s polling so unchanged terminals,
    /// main panes, Git tables, and project saves are never touched on radar ticks.
    func updateRadarSnapshot(_ radarSnapshot: SessionRadarSnapshot, workspaces: [WorkspaceContext]) {
        guard isViewLoaded else { return }
        let collapsedRadarPaths = Set(HammertimeAppDelegate.sharedUIStateStore.cachedLoad().collapsedRadarWorkspaceIDs)
        for workspace in workspaces {
            guard let card = cardsByWorkspaceID[workspace.id] else { continue }
            card.updateRadarSessions(
                radarSnapshot.externalItems(forWorkspaceID: workspace.id),
                isRadarCollapsed: collapsedRadarPaths.contains(workspace.rootURL.path)
            )
        }
        updateOtherSessionsCard(radarSnapshot.unmatchedExternalAndRecentItems, hasWorkspaces: !workspaces.isEmpty)
    }

    private func updateOtherSessionsCard(_ unmatchedSessions: [RadarSessionItem], hasWorkspaces: Bool) {
        emptyStateLabel.isHidden = hasWorkspaces || !unmatchedSessions.isEmpty
        if unmatchedSessions.isEmpty {
            if otherSessionsCard.superview === cardsStack {
                cardsStack.removeArrangedSubview(otherSessionsCard)
                otherSessionsCard.removeFromSuperview()
            }
            otherSessionsCard.isHidden = true
        } else {
            otherSessionsCard.isHidden = false
            if otherSessionsCard.superview !== cardsStack || cardsStack.arrangedSubviews.last !== otherSessionsCard {
                if otherSessionsCard.superview === cardsStack {
                    cardsStack.removeArrangedSubview(otherSessionsCard)
                }
                cardsStack.addArrangedSubview(otherSessionsCard)
                otherSessionsCard.widthAnchor.constraint(equalTo: cardsStack.widthAnchor).isActive = true
            }
            otherSessionsCard.update(items: unmatchedSessions)
        }
    }

    func reloadSharedUIPreferences() {
        for card in cardsByWorkspaceID.values {
            card.reloadSharedUIPreferences()
        }
        otherSessionsCard.reloadSharedUIPreferences()
    }

    func refreshTheme() {
        emptyStateLabel.textColor = HTColors.textTertiary
        for card in cardsByWorkspaceID.values {
            card.refreshTheme()
        }
        otherSessionsCard.refreshTheme()
    }
}

@MainActor
private final class OtherSessionsPodCardView: HTIslandView {
    var onContinueSession: ((RadarSessionItem) -> Void)?
    var onOpenRadar: (() -> Void)?

    private let rootStack = NSStackView()
    private let headerContainer = NSView()
    private let headerToggleButton = NSButton(title: "", target: nil, action: nil)
    private let chevronView = NSImageView()
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let liveBadgeLabel = NSTextField(labelWithString: "")
    private let openHUDButton = HTHoverButton(
        symbolName: "dot.radiowaves.left.and.right",
        iconSize: 11,
        pointSize: 11,
        cornerRadius: 5,
        toolTip: "Открыть полный Session Radar (⌘⇧A)"
    )

    private let headerDivider = HTHairlineView(orientation: .horizontal)
    private let bodyContainer = NSView()
    private let rowsStack = NSStackView()
    private let overflowButton = NSButton(title: "", target: nil, action: nil)

    private var currentItems: [RadarSessionItem] = []
    private var renderedItems: [RadarSessionItem] = []
    private var rowViews: [WorkspacePodRadarRowView] = []
    private var isCollapsed = HammertimeAppDelegate.sharedUIStateStore.cachedLoad().isOtherSessionsRadarCollapsed

    init() {
        super.init(surfaceStep: .islandElevated, cornerRadius: HTDesignTokens.Radius.island, showsBorder: true)
        setupUI()
        refreshTheme()
    }

    private func setupUI() {
        rootStack.orientation = .vertical
        rootStack.alignment = .leading
        rootStack.spacing = 0
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(rootStack)

        headerContainer.translatesAutoresizingMaskIntoConstraints = false
        headerContainer.wantsLayer = true

        headerToggleButton.isBordered = false
        headerToggleButton.bezelStyle = .regularSquare
        headerToggleButton.isTransparent = true
        headerToggleButton.target = self
        headerToggleButton.action = #selector(toggleCollapsedTapped)
        headerToggleButton.translatesAutoresizingMaskIntoConstraints = false

        chevronView.translatesAutoresizingMaskIntoConstraints = false
        chevronView.imageScaling = .scaleProportionallyDown

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.image = NSImage(systemSymbolName: "dot.radiowaves.left.and.right", accessibilityDescription: "Другие сессии на Mac")
        iconView.imageScaling = .scaleProportionallyDown

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        liveBadgeLabel.translatesAutoresizingMaskIntoConstraints = false
        liveBadgeLabel.font = NSFont.monospacedSystemFont(ofSize: 9.5, weight: .semibold)
        liveBadgeLabel.wantsLayer = true
        liveBadgeLabel.layer?.cornerRadius = 4
        liveBadgeLabel.setContentHuggingPriority(.required, for: .horizontal)
        liveBadgeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        liveBadgeLabel.isHidden = true

        openHUDButton.target = self
        openHUDButton.action = #selector(openRadarTapped)

        headerContainer.addSubview(headerToggleButton)
        headerContainer.addSubview(chevronView)
        headerContainer.addSubview(iconView)
        headerContainer.addSubview(titleLabel)
        headerContainer.addSubview(liveBadgeLabel)
        headerContainer.addSubview(openHUDButton)

        headerDivider.translatesAutoresizingMaskIntoConstraints = false
        bodyContainer.translatesAutoresizingMaskIntoConstraints = false

        rowsStack.orientation = .vertical
        rowsStack.alignment = .leading
        rowsStack.spacing = 4
        rowsStack.translatesAutoresizingMaskIntoConstraints = false

        overflowButton.isBordered = false
        overflowButton.bezelStyle = .regularSquare
        overflowButton.font = HTTypography.micro
        overflowButton.target = self
        overflowButton.action = #selector(openRadarTapped)
        overflowButton.translatesAutoresizingMaskIntoConstraints = false
        overflowButton.isHidden = true

        let bodyStack = NSStackView(views: [rowsStack, overflowButton])
        bodyStack.orientation = .vertical
        bodyStack.alignment = .leading
        bodyStack.spacing = 4
        bodyStack.translatesAutoresizingMaskIntoConstraints = false
        bodyContainer.addSubview(bodyStack)

        rootStack.addArrangedSubview(headerContainer)
        rootStack.addArrangedSubview(headerDivider)
        rootStack.addArrangedSubview(bodyContainer)

        NSLayoutConstraint.activate([
            rootStack.topAnchor.constraint(equalTo: topAnchor),
            rootStack.leadingAnchor.constraint(equalTo: leadingAnchor),
            rootStack.trailingAnchor.constraint(equalTo: trailingAnchor),
            rootStack.bottomAnchor.constraint(equalTo: bottomAnchor),

            headerContainer.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            headerContainer.heightAnchor.constraint(equalToConstant: 32),

            headerToggleButton.topAnchor.constraint(equalTo: headerContainer.topAnchor),
            headerToggleButton.leadingAnchor.constraint(equalTo: headerContainer.leadingAnchor),
            headerToggleButton.trailingAnchor.constraint(equalTo: openHUDButton.leadingAnchor, constant: -2),
            headerToggleButton.bottomAnchor.constraint(equalTo: headerContainer.bottomAnchor),

            chevronView.leadingAnchor.constraint(equalTo: headerContainer.leadingAnchor, constant: 8),
            chevronView.centerYAnchor.constraint(equalTo: headerContainer.centerYAnchor),
            chevronView.widthAnchor.constraint(equalToConstant: 10),
            chevronView.heightAnchor.constraint(equalToConstant: 10),

            iconView.leadingAnchor.constraint(equalTo: chevronView.trailingAnchor, constant: 5),
            iconView.centerYAnchor.constraint(equalTo: headerContainer.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 13),
            iconView.heightAnchor.constraint(equalToConstant: 13),

            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 5),
            titleLabel.centerYAnchor.constraint(equalTo: headerContainer.centerYAnchor),

            liveBadgeLabel.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 5),
            liveBadgeLabel.centerYAnchor.constraint(equalTo: headerContainer.centerYAnchor),
            liveBadgeLabel.trailingAnchor.constraint(lessThanOrEqualTo: openHUDButton.leadingAnchor, constant: -4),

            openHUDButton.trailingAnchor.constraint(equalTo: headerContainer.trailingAnchor, constant: -6),
            openHUDButton.centerYAnchor.constraint(equalTo: headerContainer.centerYAnchor),
            openHUDButton.widthAnchor.constraint(equalToConstant: 20),
            openHUDButton.heightAnchor.constraint(equalToConstant: 20),

            headerDivider.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            bodyContainer.widthAnchor.constraint(equalTo: rootStack.widthAnchor),

            bodyStack.topAnchor.constraint(equalTo: bodyContainer.topAnchor, constant: 5),
            bodyStack.leadingAnchor.constraint(equalTo: bodyContainer.leadingAnchor, constant: 5),
            bodyStack.trailingAnchor.constraint(equalTo: bodyContainer.trailingAnchor, constant: -5),
            bodyStack.bottomAnchor.constraint(equalTo: bodyContainer.bottomAnchor, constant: -6),

            rowsStack.widthAnchor.constraint(equalTo: bodyStack.widthAnchor),
        ])
    }

    func update(items: [RadarSessionItem]) {
        currentItems = items
        titleLabel.stringValue = "Другие сессии на Mac (\(items.count))"
        let liveCount = items.filter { $0.origin.isLiveExternalProcess }.count
        if liveCount > 0 {
            liveBadgeLabel.stringValue = " ● \(liveCount) "
            liveBadgeLabel.isHidden = false
        } else {
            liveBadgeLabel.isHidden = true
        }
        syncRows()
    }

    func reloadSharedUIPreferences() {
        let next = HammertimeAppDelegate.sharedUIStateStore.cachedLoad().isOtherSessionsRadarCollapsed
        if next != isCollapsed {
            isCollapsed = next
            syncRows()
        }
    }

    private func syncRows() {
        chevronView.image = NSImage(
            systemSymbolName: isCollapsed ? "chevron.right" : "chevron.down",
            accessibilityDescription: isCollapsed ? "Развернуть" : "Свернуть"
        )
        headerDivider.isHidden = isCollapsed
        bodyContainer.isHidden = isCollapsed
        guard !isCollapsed else { return }

        let maxVisible = 8
        let visible = Array(currentItems.prefix(maxVisible))
        let overflow = currentItems.count - visible.count
        if overflow > 0 {
            overflowButton.attributedTitle = NSAttributedString(
                string: "Показать все \(currentItems.count) в радаре (⌘⇧A)…",
                attributes: [.font: HTTypography.micro, .foregroundColor: HTColors.accent]
            )
            overflowButton.isHidden = false
        } else {
            overflowButton.isHidden = true
        }

        guard renderedItems != visible else { return }
        renderedItems = visible

        for row in rowViews {
            rowsStack.removeArrangedSubview(row)
            row.removeFromSuperview()
        }
        rowViews.removeAll()

        for item in visible {
            let row = WorkspacePodRadarRowView(item: item, showFolderContext: true) { [weak self] in
                self?.onContinueSession?(item)
            }
            rowsStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: rowsStack.widthAnchor).isActive = true
            rowViews.append(row)
        }
    }

    @objc private func toggleCollapsedTapped() {
        isCollapsed.toggle()
        let next = isCollapsed
        _ = try? HammertimeAppDelegate.sharedUIStateStore.update { state in
            state.isOtherSessionsRadarCollapsed = next
        }
        syncRows()
    }

    @objc private func openRadarTapped() {
        onOpenRadar?()
    }

    override func refreshTheme() {
        super.refreshTheme()
        customBorderColorProvider = { HTColors.panelBorder }
        chevronView.contentTintColor = HTColors.textSecondary
        iconView.contentTintColor = HTColors.accent
        titleLabel.textColor = HTColors.textPrimary
        liveBadgeLabel.textColor = HTColors.signalLive
        liveBadgeLabel.layer?.backgroundColor = HTColors.signalLive.withAlphaComponent(0.16).resolvedCGColor(in: liveBadgeLabel)
        headerDivider.refreshTheme()
        for row in rowViews {
            row.refreshTheme()
        }
    }
}

private final class PodsFlippedView: NSView {
    override var isFlipped: Bool { true }
}
