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
        cardsStack.spacing = 8
        cardsStack.translatesAutoresizingMaskIntoConstraints = false
        flippedDocumentView.addSubview(cardsStack)

        scrollView.documentView = flippedDocumentView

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

            cardsStack.topAnchor.constraint(equalTo: flippedDocumentView.topAnchor, constant: 6),
            cardsStack.leadingAnchor.constraint(equalTo: flippedDocumentView.leadingAnchor, constant: 6),
            cardsStack.trailingAnchor.constraint(equalTo: flippedDocumentView.trailingAnchor, constant: -6),
            cardsStack.bottomAnchor.constraint(equalTo: flippedDocumentView.bottomAnchor, constant: -8),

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
        emptyStateLabel.isHidden = !workspaces.isEmpty

        let validWSIDs = Set(workspaces.map(\.id))
        for (wsID, card) in cardsByWorkspaceID where !validWSIDs.contains(wsID) {
            cardsStack.removeArrangedSubview(card)
            card.removeFromSuperview()
            cardsByWorkspaceID.removeValue(forKey: wsID)
        }

        let allWorks = appState.allTerminalWorks()
        let worksByWS = Dictionary(grouping: allWorks, by: \.workspaceID)
        let activeTabID = appState.activeWorkspace?.activeTab?.id
        let secondaryID = (appState.stageLayoutMode == .split) ? appState.secondarySplitTerminalID : nil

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
                return WorkspacePodTerminalRowModel(
                    work: work,
                    presentation: presentation,
                    isActivePrimary: wsID == appState.activeWorkspaceID && work.tabID == activeTabID,
                    isActiveSecondarySplit: secondaryID == work.tabID,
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
    }

    func refreshTheme() {
        emptyStateLabel.textColor = HTColors.textTertiary
        for card in cardsByWorkspaceID.values {
            card.refreshTheme()
        }
    }
}

private final class PodsFlippedView: NSView {
    override var isFlipped: Bool { true }
}
