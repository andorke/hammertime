import AppKit
import HammertimeCore

@MainActor
final class TerminalStageDeckViewController: NSViewController, HTThemeRefreshable {
    var onFocusTerminalWork: ((UUID, UUID) -> Void)?
    var onExpandToSingleTerminal: ((UUID, UUID) -> Void)?
    var onRequestNewTerminal: (() -> Void)?
    var onPromoteToWorktree: ((UUID, UUID) -> Void)?

    /// Optional isolation chip provider injected by Change 3.
    var isolationPresentationProvider: ((TerminalWorkItem) -> (mode: HTIsolationChipView.IsolationMode?, label: String?, canPromote: Bool))?

    let mainAreaController: MainAreaViewController

    private let terminalIsland = HTIslandView(surfaceStep: .terminalWell, cornerRadius: HTDesignTokens.Radius.island, showsBorder: true)
    private let deckContainer = NSView()
    private let emptyDeckLabel = NSTextField(labelWithString: "Open a terminal to use Split or Swarm layout")
    private let emptyDeckButton = HTActionButton(title: "+ New Terminal", role: .primary, symbolName: "plus")

    private var currentMode: MainStageLayoutMode = .terminal
    private var borrowedTerminalIDs: Set<UUID> = []
    private var activeSlotViews: [DeckTerminalSlotView] = []
    private var renderedSlotSignature: [UUID] = []

    init(mainAreaController: MainAreaViewController) {
        self.mainAreaController = mainAreaController
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        root.wantsLayer = true
        view = root

        addChild(mainAreaController)
        let mainView = mainAreaController.view
        mainView.translatesAutoresizingMaskIntoConstraints = false
        terminalIsland.addSubview(mainView)

        deckContainer.translatesAutoresizingMaskIntoConstraints = false
        deckContainer.isHidden = true

        emptyDeckLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyDeckLabel.font = HTTypography.body
        emptyDeckLabel.alignment = .center
        emptyDeckLabel.isHidden = true

        emptyDeckButton.target = self
        emptyDeckButton.action = #selector(newTerminalTapped)
        emptyDeckButton.isHidden = true

        view.addSubview(terminalIsland)
        view.addSubview(deckContainer)
        view.addSubview(emptyDeckLabel)
        view.addSubview(emptyDeckButton)

        NSLayoutConstraint.activate([
            terminalIsland.topAnchor.constraint(equalTo: view.topAnchor),
            terminalIsland.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            terminalIsland.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            terminalIsland.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            mainView.topAnchor.constraint(equalTo: terminalIsland.topAnchor),
            mainView.leadingAnchor.constraint(equalTo: terminalIsland.leadingAnchor),
            mainView.trailingAnchor.constraint(equalTo: terminalIsland.trailingAnchor),
            mainView.bottomAnchor.constraint(equalTo: terminalIsland.bottomAnchor),

            deckContainer.topAnchor.constraint(equalTo: view.topAnchor),
            deckContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            deckContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            deckContainer.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            emptyDeckLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            emptyDeckLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: -16),
            emptyDeckButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            emptyDeckButton.topAnchor.constraint(equalTo: emptyDeckLabel.bottomAnchor, constant: 10),
        ])

        refreshTheme()
    }

    func update(
        appState: AppWorkspaceState,
        configs: [UUID: HammertimeConfig],
        agents: [AgentPreset],
        gitStatuses: [UUID: GitRepositoryStatus],
        diffCache: [UUID: (diff: GitFileDiff?, isUntracked: Bool)],
        terminalEnvProvider: ((WorkspaceContext, TerminalSession) -> [String: String])?,
        fileContentProvider: (WorkspaceContext, MainTabItem) -> String?
    ) {
        loadViewIfNeeded()
        let nextMode = appState.stageLayoutMode
        let modeChanged = nextMode != currentMode
        currentMode = nextMode

        if nextMode == .terminal {
            if !borrowedTerminalIDs.isEmpty || modeChanged {
                releaseBorrowedTerminals()
            }
            deckContainer.isHidden = true
            emptyDeckLabel.isHidden = true
            emptyDeckButton.isHidden = true
            terminalIsland.isHidden = false

            mainAreaController.setBorrowedTerminalIDs([])
            mainAreaController.update(
                appState: appState,
                configs: configs,
                agents: agents,
                gitStatuses: gitStatuses,
                diffCache: diffCache,
                terminalEnvProvider: terminalEnvProvider,
                fileContentProvider: fileContentProvider
            )
            return
        }

        // Resolve target terminal items for Split (up to 2) or Swarm (up to 4)
        let items = resolveDeckItems(appState: appState, mode: nextMode)
        let targetIDs = Set(items.map(\.tabID))

        // First ensure MainAreaViewController keeps/creates live TerminalTabContentView instances without tearing down PTYs
        mainAreaController.setBorrowedTerminalIDs(targetIDs)
        mainAreaController.update(
            appState: appState,
            configs: configs,
            agents: agents,
            gitStatuses: gitStatuses,
            diffCache: diffCache,
            terminalEnvProvider: terminalEnvProvider,
            fileContentProvider: fileContentProvider
        )

        if items.isEmpty {
            releaseBorrowedTerminals()
            terminalIsland.isHidden = true
            deckContainer.isHidden = true
            emptyDeckLabel.isHidden = false
            emptyDeckButton.isHidden = false
            return
        }

        terminalIsland.isHidden = true
        emptyDeckLabel.isHidden = true
        emptyDeckButton.isHidden = true
        deckContainer.isHidden = false

        let signature = items.map(\.tabID)
        if modeChanged || signature != renderedSlotSignature {
            rebuildDeckLayout(
                items: items,
                mode: nextMode,
                appState: appState,
                configs: configs,
                gitStatuses: gitStatuses,
                terminalEnvProvider: terminalEnvProvider
            )
        } else {
            updateSlotHeaders(items: items, appState: appState, gitStatuses: gitStatuses)
        }
    }

    private func resolveDeckItems(appState: AppWorkspaceState, mode: MainStageLayoutMode) -> [TerminalWorkItem] {
        let all = appState.allTerminalWorks()
        guard !all.isEmpty else { return [] }

        switch mode {
        case .terminal:
            return []
        case .split:
            let activeTabID = appState.activeWorkspace?.activeTab?.id
            let primary = all.first(where: { $0.tabID == activeTabID })
                ?? all.first(where: { $0.workspaceID == appState.activeWorkspaceID })
                ?? all[0]
            var result = [primary]
            if let secID = appState.secondarySplitTerminalID,
               secID != primary.tabID,
               let secondary = all.first(where: { $0.tabID == secID }) {
                result.append(secondary)
            } else if let other = all.first(where: { $0.tabID != primary.tabID }) {
                result.append(other)
            }
            return result
        case .swarm:
            return appState.swarmTerminalCandidates(limit: 4)
        }
    }

    private func rebuildDeckLayout(
        items: [TerminalWorkItem],
        mode: MainStageLayoutMode,
        appState: AppWorkspaceState,
        configs: [UUID: HammertimeConfig],
        gitStatuses: [UUID: GitRepositoryStatus],
        terminalEnvProvider: ((WorkspaceContext, TerminalSession) -> [String: String])?
    ) {
        clearDeckSubviews()
        borrowedTerminalIDs.removeAll()
        activeSlotViews.removeAll()
        renderedSlotSignature = items.map(\.tabID)

        let activeTabID = appState.activeWorkspace?.activeTab?.id
        var slots: [DeckTerminalSlotView] = []

        for item in items {
            guard let workspace = appState.workspaces.first(where: { $0.id == item.workspaceID }) else { continue }
            let config = configs[workspace.id] ?? HammertimeConfig()
            let env = terminalEnvProvider?(workspace, item.session) ?? [:]
            let termView = mainAreaController.borrowTerminalView(
                for: item.tabID,
                session: item.session,
                config: config,
                environment: env
            )
            borrowedTerminalIDs.insert(item.tabID)

            let slot = DeckTerminalSlotView(
                workspaceID: item.workspaceID,
                tabID: item.tabID,
                terminalView: termView
            )
            slot.onSelect = { [weak self] in
                self?.onFocusTerminalWork?(item.workspaceID, item.tabID)
            }
            slot.onExpandSingle = { [weak self] in
                self?.onExpandToSingleTerminal?(item.workspaceID, item.tabID)
            }
            slot.onPromoteToWorktree = { [weak self] in
                self?.onPromoteToWorktree?(item.workspaceID, item.tabID)
            }
            let branch = gitStatuses[item.workspaceID]?.branch.head
            let presentation = TerminalSmartTitleResolver.resolve(
                session: item.session,
                branchName: branch,
                workspaceName: item.workspaceName
            )
            let iso: (mode: HTIsolationChipView.IsolationMode?, label: String?, canPromote: Bool) =
                isolationPresentationProvider?(item) ?? (nil, nil, false)
            slot.updateHeader(
                presentation: presentation,
                workspaceName: item.workspaceName,
                isFocused: item.tabID == activeTabID,
                isolationMode: iso.mode,
                isolationLabel: iso.label,
                canPromoteToWorktree: iso.canPromote
            )
            termView.setSurfaceActive(true)
            slots.append(slot)
        }

        activeSlotViews = slots
        guard !slots.isEmpty else { return }

        if mode == .split || slots.count <= 2 {
            let hStack = NSStackView(views: slots)
            hStack.orientation = .horizontal
            hStack.distribution = .fillEqually
            hStack.spacing = 6
            hStack.translatesAutoresizingMaskIntoConstraints = false
            deckContainer.addSubview(hStack)
            NSLayoutConstraint.activate([
                hStack.topAnchor.constraint(equalTo: deckContainer.topAnchor),
                hStack.leadingAnchor.constraint(equalTo: deckContainer.leadingAnchor),
                hStack.trailingAnchor.constraint(equalTo: deckContainer.trailingAnchor),
                hStack.bottomAnchor.constraint(equalTo: deckContainer.bottomAnchor),
            ])
        } else {
            // 2×2 Swarm grid
            let topRow = NSStackView(views: Array(slots.prefix(2)))
            topRow.orientation = .horizontal
            topRow.distribution = .fillEqually
            topRow.spacing = 6

            let bottomRow = NSStackView(views: Array(slots.dropFirst(2)))
            bottomRow.orientation = .horizontal
            bottomRow.distribution = .fillEqually
            bottomRow.spacing = 6

            let vStack = NSStackView(views: [topRow, bottomRow])
            vStack.orientation = .vertical
            vStack.distribution = .fillEqually
            vStack.spacing = 6
            vStack.translatesAutoresizingMaskIntoConstraints = false
            deckContainer.addSubview(vStack)
            NSLayoutConstraint.activate([
                vStack.topAnchor.constraint(equalTo: deckContainer.topAnchor),
                vStack.leadingAnchor.constraint(equalTo: deckContainer.leadingAnchor),
                vStack.trailingAnchor.constraint(equalTo: deckContainer.trailingAnchor),
                vStack.bottomAnchor.constraint(equalTo: deckContainer.bottomAnchor),
            ])
        }

        deckContainer.needsLayout = true
    }

    private func updateSlotHeaders(
        items: [TerminalWorkItem],
        appState: AppWorkspaceState,
        gitStatuses: [UUID: GitRepositoryStatus]
    ) {
        let activeTabID = appState.activeWorkspace?.activeTab?.id
        let itemMap = Dictionary(uniqueKeysWithValues: items.map { ($0.tabID, $0) })
        for slot in activeSlotViews {
            guard let item = itemMap[slot.tabID] else { continue }
            let branch = gitStatuses[item.workspaceID]?.branch.head
            let presentation = TerminalSmartTitleResolver.resolve(
                session: item.session,
                branchName: branch,
                workspaceName: item.workspaceName
            )
            let iso: (mode: HTIsolationChipView.IsolationMode?, label: String?, canPromote: Bool) =
                isolationPresentationProvider?(item) ?? (nil, nil, false)
            slot.updateHeader(
                presentation: presentation,
                workspaceName: item.workspaceName,
                isFocused: item.tabID == activeTabID,
                isolationMode: iso.mode,
                isolationLabel: iso.label,
                canPromoteToWorktree: iso.canPromote
            )
        }
    }

    private func releaseBorrowedTerminals() {
        for slot in activeSlotViews {
            slot.detachTerminalView()
        }
        clearDeckSubviews()
        activeSlotViews.removeAll()
        borrowedTerminalIDs.removeAll()
        renderedSlotSignature.removeAll()
        mainAreaController.setBorrowedTerminalIDs([])
    }

    private func clearDeckSubviews() {
        for sub in deckContainer.subviews {
            sub.removeFromSuperview()
        }
    }

    @objc private func newTerminalTapped() {
        onRequestNewTerminal?()
    }

    func refreshTheme() {
        view.layer?.backgroundColor = HTColors.canvasFrame.resolvedCGColor(in: view)
        terminalIsland.refreshTheme()
        emptyDeckLabel.textColor = HTColors.textSecondary
        emptyDeckButton.refreshTheme()
        for slot in activeSlotViews {
            slot.refreshTheme()
        }
    }
}

// MARK: - Deck Terminal Slot Card

@MainActor
private final class DeckTerminalSlotView: HTIslandView {
    var onSelect: (() -> Void)?
    var onExpandSingle: (() -> Void)?
    var onPromoteToWorktree: (() -> Void)?

    let workspaceID: UUID
    let tabID: UUID
    private weak var terminalView: TerminalTabContentView?

    private let headerView = NSView()
    private let statusDot = HTStatusDotView(status: .idle)
    private let titleLabel = NSTextField(labelWithString: "")
    private let statusLabel = NSTextField(labelWithString: "")
    private let workspaceLabel = NSTextField(labelWithString: "")
    private let isolationChip = HTIsolationChipView(mode: .local)
    private let promoteButton = HTPillButton(title: "→ WT", fontSize: 10, cornerRadius: 4, horizontalPadding: 5, verticalPadding: 1, toolTip: "Move local session to isolated Git Worktree")
    private let expandButton = HTHoverButton(symbolName: "arrow.up.left.and.arrow.down.right", iconSize: 11, pointSize: 11, cornerRadius: 4, toolTip: "Focus in Terminal Mode")
    private let divider = HTHairlineView(orientation: .horizontal)
    private let terminalHost = NSView()

    private var isFocusedSlot = false
    private var currentSeverity: TerminalBadgeSeverity = .idle

    init(workspaceID: UUID, tabID: UUID, terminalView: TerminalTabContentView) {
        self.workspaceID = workspaceID
        self.tabID = tabID
        self.terminalView = terminalView
        super.init(surfaceStep: .terminalWell, cornerRadius: HTDesignTokens.Radius.island, showsBorder: true)
        setupUI(terminalView: terminalView)
        refreshTheme()
    }

    private func setupUI(terminalView: TerminalTabContentView) {
        headerView.translatesAutoresizingMaskIntoConstraints = false
        headerView.wantsLayer = true

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = HTTypography.bodyMedium
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = HTTypography.caption
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        workspaceLabel.translatesAutoresizingMaskIntoConstraints = false
        workspaceLabel.font = HTTypography.micro
        workspaceLabel.lineBreakMode = .byTruncatingTail
        workspaceLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        isolationChip.isHidden = true

        promoteButton.target = self
        promoteButton.action = #selector(promoteTapped)
        promoteButton.isHidden = true

        expandButton.target = self
        expandButton.action = #selector(expandTapped)

        headerView.addSubview(statusDot)
        headerView.addSubview(titleLabel)
        headerView.addSubview(statusLabel)
        headerView.addSubview(workspaceLabel)
        headerView.addSubview(isolationChip)
        headerView.addSubview(promoteButton)
        headerView.addSubview(expandButton)

        divider.translatesAutoresizingMaskIntoConstraints = false
        terminalHost.translatesAutoresizingMaskIntoConstraints = false

        addSubview(headerView)
        addSubview(divider)
        addSubview(terminalHost)

        // Reparent the live Ghostty TerminalTabContentView without destroying its PTY
        terminalView.removeFromSuperview()
        terminalView.translatesAutoresizingMaskIntoConstraints = false
        terminalHost.addSubview(terminalView)

        NSLayoutConstraint.activate([
            headerView.topAnchor.constraint(equalTo: topAnchor),
            headerView.leadingAnchor.constraint(equalTo: leadingAnchor),
            headerView.trailingAnchor.constraint(equalTo: trailingAnchor),
            headerView.heightAnchor.constraint(equalToConstant: 28),

            statusDot.leadingAnchor.constraint(equalTo: headerView.leadingAnchor, constant: 10),
            statusDot.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

            titleLabel.leadingAnchor.constraint(equalTo: statusDot.trailingAnchor, constant: 6),
            titleLabel.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

            statusLabel.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 6),
            statusLabel.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

            workspaceLabel.leadingAnchor.constraint(equalTo: statusLabel.trailingAnchor, constant: 6),
            workspaceLabel.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

            expandButton.trailingAnchor.constraint(equalTo: headerView.trailingAnchor, constant: -6),
            expandButton.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
            expandButton.widthAnchor.constraint(equalToConstant: 20),
            expandButton.heightAnchor.constraint(equalToConstant: 20),

            promoteButton.trailingAnchor.constraint(equalTo: expandButton.leadingAnchor, constant: -4),
            promoteButton.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

            isolationChip.trailingAnchor.constraint(equalTo: promoteButton.leadingAnchor, constant: -4),
            isolationChip.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
            workspaceLabel.trailingAnchor.constraint(lessThanOrEqualTo: isolationChip.leadingAnchor, constant: -6),

            divider.topAnchor.constraint(equalTo: headerView.bottomAnchor),
            divider.leadingAnchor.constraint(equalTo: leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: trailingAnchor),

            terminalHost.topAnchor.constraint(equalTo: divider.bottomAnchor),
            terminalHost.leadingAnchor.constraint(equalTo: leadingAnchor),
            terminalHost.trailingAnchor.constraint(equalTo: trailingAnchor),
            terminalHost.bottomAnchor.constraint(equalTo: bottomAnchor),

            terminalView.topAnchor.constraint(equalTo: terminalHost.topAnchor),
            terminalView.leadingAnchor.constraint(equalTo: terminalHost.leadingAnchor),
            terminalView.trailingAnchor.constraint(equalTo: terminalHost.trailingAnchor),
            terminalView.bottomAnchor.constraint(equalTo: terminalHost.bottomAnchor),
        ])
    }

    func updateHeader(
        presentation: TerminalDisplayPresentation,
        workspaceName: String,
        isFocused: Bool,
        isolationMode: HTIsolationChipView.IsolationMode?,
        isolationLabel: String?,
        canPromoteToWorktree: Bool
    ) {
        isFocusedSlot = isFocused
        currentSeverity = presentation.severity
        switch presentation.severity {
        case .error: statusDot.status = .error
        case .attention: statusDot.status = .attention
        case .working: statusDot.status = .running
        case .done, .idle: statusDot.status = .idle
        }
        titleLabel.stringValue = presentation.primaryTitle
        if let ticker = presentation.tickerText, !ticker.isEmpty {
            statusLabel.stringValue = "· \(ticker)"
            statusLabel.toolTip = ticker
            statusLabel.isHidden = false
        } else {
            statusLabel.stringValue = ""
            statusLabel.isHidden = true
        }
        workspaceLabel.stringValue = workspaceName

        if let isolationMode {
            isolationChip.mode = isolationMode
            isolationChip.customText = isolationLabel
            isolationChip.isHidden = false
        } else {
            isolationChip.isHidden = true
        }
        promoteButton.isHidden = !canPromoteToWorktree

        if isFocused {
            customBorderColorProvider = { HTColors.accent.withAlphaComponent(0.65) }
        } else {
            customBorderColorProvider = nil
        }
        refreshTheme()
    }

    func detachTerminalView() {
        terminalView?.removeFromSuperview()
    }

    override func mouseDown(with event: NSEvent) {
        onSelect?()
        terminalView?.focusActiveLeaf()
        super.mouseDown(with: event)
    }

    @objc private func expandTapped() {
        onExpandSingle?()
    }

    @objc private func promoteTapped() {
        onPromoteToWorktree?()
    }

    override func refreshTheme() {
        super.refreshTheme()
        headerView.layer?.backgroundColor = HTColors.islandSurface.resolvedCGColor(in: headerView)
        titleLabel.textColor = HTColors.textPrimary
        switch currentSeverity {
        case .error: statusLabel.textColor = HTColors.signalError
        case .attention: statusLabel.textColor = HTColors.signalAttention
        case .working: statusLabel.textColor = HTColors.signalLive
        case .done, .idle: statusLabel.textColor = HTColors.textSecondary
        }
        workspaceLabel.textColor = HTColors.textTertiary
        statusDot.refreshTheme()
        isolationChip.refreshTheme()
    }
}
