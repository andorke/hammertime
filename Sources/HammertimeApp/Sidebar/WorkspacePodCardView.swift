import AppKit
import HammertimeCore

struct WorkspacePodCardModel: Equatable {
    let workspaceID: UUID
    let name: String
    let rootPath: String
    let branchName: String?
    let isActiveWorkspace: Bool
    let isCollapsed: Bool
    let isRadarCollapsed: Bool
    let summary: WorkspacePodStatusSummary
    let terminalRows: [WorkspacePodTerminalRowModel]
    let radarSessions: [RadarSessionItem]
    let agents: [AgentPreset]
}

@MainActor
final class WorkspacePodCardView: HTIslandView {
    var onSelectWorkspace: (() -> Void)?
    var onToggleCollapse: (() -> Void)?
    var onNewTerminal: (() -> Void)?
    var onNewWorktree: (() -> Void)?
    var onLaunchAgent: ((AgentPreset) -> Void)?
    var onCloseWorkspace: (() -> Void)?
    var onFocusTerminal: ((UUID) -> Void)?
    var onSplitTerminal: ((UUID) -> Void)?
    var onCloseTerminal: ((UUID) -> Void)?
    var onRenameTerminal: ((UUID) -> Void)?
    var onClearManualTitle: ((UUID) -> Void)?
    var onPromoteTerminalToWorktree: ((UUID) -> Void)?
    var onMergeTerminalWorktree: ((UUID) -> Void)?
    var onContinueRadarSession: ((RadarSessionItem) -> Void)?
    var onOpenSessionRadar: (() -> Void)?

    private let rootStack = NSStackView()
    private let headerContainer = NSView()
    private let folderIconView = PodPassthroughImageView()
    private let nameLabel = PodPassthroughLabel(labelText: "")
    private let branchLabel = PodPassthroughLabel(labelText: "")

    private let chipsStack = NSStackView()
    private let hoverActionsStack = NSStackView()
    private let addTerminalButton = HTHoverButton(symbolName: "plus", lucideName: "plus", iconSize: 12, pointSize: 11.5, cornerRadius: 5, toolTip: "New Terminal in Workspace")
    private let launchAgentButton = HTHoverButton(symbolName: "sparkles", lucideName: "bot", iconSize: 12, pointSize: 11.5, cornerRadius: 5, toolTip: "Launch Agent in Workspace…")
    private let chevronButton = HTHoverButton(symbolName: "chevron.down", iconSize: 10, pointSize: 10, cornerRadius: 5, toolTip: "Collapse / Expand Pod")

    private let bodyDivider = HTHairlineView(orientation: .horizontal)
    private let bodyContainer = NSView()
    private let bodyStack = NSStackView()
    private let terminalsStack = NSStackView()
    private let radarTopDivider = HTHairlineView(orientation: .horizontal)
    private let radarSectionStack = NSStackView()
    private let radarHeaderButton = PodRadarHeaderButton()
    private let radarRowsStack = NSStackView()
    private let radarOverflowButton = NSButton(title: "", target: nil, action: nil)
    private let emptyContainer = NSStackView()
    private let emptyLabel = NSTextField(labelWithString: "Нет терминалов")
    private let emptyAddButton = HTPillButton(title: "+ Терминал", fontSize: 11, weight: .medium, cornerRadius: 6, horizontalPadding: 8, verticalPadding: 2)

    private var rowViewsByTabID: [UUID: WorkspacePodTerminalRowView] = [:]
    private var radarRowViews: [WorkspacePodRadarRowView] = []
    private var renderedRadarIDs: [RadarSessionItem] = []
    private var currentModel: WorkspacePodCardModel?
    private var isRadarCollapsed = false
    private var isHeaderHovered = false
    private var headerTrackingArea: NSTrackingArea?
    private var branchTrailingNormalConstraint: NSLayoutConstraint?
    private var nameTrailingNormalConstraint: NSLayoutConstraint?
    private var branchTrailingHoverConstraint: NSLayoutConstraint?
    private var nameTrailingHoverConstraint: NSLayoutConstraint?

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
        folderIconView.translatesAutoresizingMaskIntoConstraints = false
        folderIconView.imageScaling = .scaleProportionallyDown

        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.font = HTTypography.bodySemibold
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        branchLabel.translatesAutoresizingMaskIntoConstraints = false
        branchLabel.font = HTTypography.monoBadge
        branchLabel.lineBreakMode = .byTruncatingMiddle
        branchLabel.wantsLayer = true
        branchLabel.layer?.cornerRadius = 4
        branchLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        branchLabel.setContentHuggingPriority(.required, for: .horizontal)
        branchLabel.isHidden = true

        chipsStack.orientation = .horizontal
        chipsStack.alignment = .centerY
        chipsStack.spacing = 4
        chipsStack.translatesAutoresizingMaskIntoConstraints = false

        hoverActionsStack.orientation = .horizontal
        hoverActionsStack.alignment = .centerY
        hoverActionsStack.spacing = 2
        hoverActionsStack.translatesAutoresizingMaskIntoConstraints = false
        hoverActionsStack.isHidden = true

        addTerminalButton.target = self
        addTerminalButton.action = #selector(newTerminalTapped)

        launchAgentButton.target = self
        launchAgentButton.action = #selector(launchAgentTapped(_:))

        chevronButton.target = self
        chevronButton.action = #selector(toggleCollapseTapped)

        hoverActionsStack.addArrangedSubview(addTerminalButton)
        hoverActionsStack.addArrangedSubview(launchAgentButton)

        headerContainer.addSubview(folderIconView)
        headerContainer.addSubview(nameLabel)
        headerContainer.addSubview(branchLabel)
        headerContainer.addSubview(chipsStack)
        headerContainer.addSubview(hoverActionsStack)
        headerContainer.addSubview(chevronButton)

        bodyDivider.translatesAutoresizingMaskIntoConstraints = false
        bodyContainer.translatesAutoresizingMaskIntoConstraints = false

        bodyStack.orientation = .vertical
        bodyStack.alignment = .leading
        bodyStack.spacing = 4
        bodyStack.translatesAutoresizingMaskIntoConstraints = false

        terminalsStack.orientation = .vertical
        terminalsStack.alignment = .leading
        terminalsStack.spacing = 4
        terminalsStack.translatesAutoresizingMaskIntoConstraints = false

        radarTopDivider.translatesAutoresizingMaskIntoConstraints = false
        radarTopDivider.isHidden = true

        radarSectionStack.orientation = .vertical
        radarSectionStack.alignment = .leading
        radarSectionStack.spacing = 4
        radarSectionStack.translatesAutoresizingMaskIntoConstraints = false
        radarSectionStack.isHidden = true

        radarHeaderButton.onToggle = { [weak self] in
            self?.toggleRadarSectionCollapsed()
        }

        radarRowsStack.orientation = .vertical
        radarRowsStack.alignment = .leading
        radarRowsStack.spacing = 4
        radarRowsStack.translatesAutoresizingMaskIntoConstraints = false

        radarOverflowButton.isBordered = false
        radarOverflowButton.bezelStyle = .regularSquare
        radarOverflowButton.font = HTTypography.micro
        radarOverflowButton.target = self
        radarOverflowButton.action = #selector(openRadarTapped)
        radarOverflowButton.isHidden = true

        radarSectionStack.addArrangedSubview(radarTopDivider)
        radarSectionStack.addArrangedSubview(radarHeaderButton)
        radarSectionStack.addArrangedSubview(radarRowsStack)
        radarSectionStack.addArrangedSubview(radarOverflowButton)
        radarSectionStack.setCustomSpacing(5, after: radarTopDivider)

        emptyContainer.orientation = .horizontal
        emptyContainer.alignment = .centerY
        emptyContainer.distribution = .gravityAreas
        emptyContainer.spacing = 6
        emptyContainer.translatesAutoresizingMaskIntoConstraints = false
        emptyLabel.font = HTTypography.caption
        emptyAddButton.target = self
        emptyAddButton.action = #selector(newTerminalTapped)
        emptyContainer.addView(emptyLabel, in: .leading)
        emptyContainer.addView(emptyAddButton, in: .trailing)
        emptyContainer.isHidden = true

        bodyStack.addArrangedSubview(terminalsStack)
        bodyStack.addArrangedSubview(radarSectionStack)
        bodyStack.addArrangedSubview(emptyContainer)
        bodyContainer.addSubview(bodyStack)

        rootStack.addArrangedSubview(headerContainer)
        rootStack.addArrangedSubview(bodyDivider)
        rootStack.addArrangedSubview(bodyContainer)

        NSLayoutConstraint.activate([
            rootStack.topAnchor.constraint(equalTo: topAnchor),
            rootStack.leadingAnchor.constraint(equalTo: leadingAnchor),
            rootStack.trailingAnchor.constraint(equalTo: trailingAnchor),
            rootStack.bottomAnchor.constraint(equalTo: bottomAnchor),

            headerContainer.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            headerContainer.heightAnchor.constraint(equalToConstant: 34),

            folderIconView.leadingAnchor.constraint(equalTo: headerContainer.leadingAnchor, constant: 10),
            folderIconView.centerYAnchor.constraint(equalTo: headerContainer.centerYAnchor),
            folderIconView.widthAnchor.constraint(equalToConstant: 14),
            folderIconView.heightAnchor.constraint(equalToConstant: 14),

            nameLabel.leadingAnchor.constraint(equalTo: folderIconView.trailingAnchor, constant: 6),
            nameLabel.centerYAnchor.constraint(equalTo: headerContainer.centerYAnchor),

            branchLabel.leadingAnchor.constraint(equalTo: nameLabel.trailingAnchor, constant: 6),
            branchLabel.centerYAnchor.constraint(equalTo: headerContainer.centerYAnchor),
            branchLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 96),

            chevronButton.trailingAnchor.constraint(equalTo: headerContainer.trailingAnchor, constant: -6),
            chevronButton.centerYAnchor.constraint(equalTo: headerContainer.centerYAnchor),
            chevronButton.widthAnchor.constraint(equalToConstant: 20),
            chevronButton.heightAnchor.constraint(equalToConstant: 20),

            chipsStack.trailingAnchor.constraint(equalTo: chevronButton.leadingAnchor, constant: -4),
            chipsStack.centerYAnchor.constraint(equalTo: headerContainer.centerYAnchor),

            hoverActionsStack.trailingAnchor.constraint(equalTo: chevronButton.leadingAnchor, constant: -2),
            hoverActionsStack.centerYAnchor.constraint(equalTo: headerContainer.centerYAnchor),

            addTerminalButton.widthAnchor.constraint(equalToConstant: 20),
            addTerminalButton.heightAnchor.constraint(equalToConstant: 20),
            launchAgentButton.widthAnchor.constraint(equalToConstant: 20),
            launchAgentButton.heightAnchor.constraint(equalToConstant: 20),

            bodyDivider.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            bodyContainer.widthAnchor.constraint(equalTo: rootStack.widthAnchor),

            bodyStack.topAnchor.constraint(equalTo: bodyContainer.topAnchor, constant: 4),
            bodyStack.leadingAnchor.constraint(equalTo: bodyContainer.leadingAnchor, constant: 5),
            bodyStack.trailingAnchor.constraint(equalTo: bodyContainer.trailingAnchor, constant: -5),
            bodyStack.bottomAnchor.constraint(equalTo: bodyContainer.bottomAnchor, constant: -5),

            terminalsStack.widthAnchor.constraint(equalTo: bodyStack.widthAnchor),
            radarSectionStack.widthAnchor.constraint(equalTo: bodyStack.widthAnchor),
            radarTopDivider.widthAnchor.constraint(equalTo: radarSectionStack.widthAnchor),
            radarHeaderButton.widthAnchor.constraint(equalTo: radarSectionStack.widthAnchor),
            radarRowsStack.widthAnchor.constraint(equalTo: radarSectionStack.widthAnchor),
            emptyContainer.widthAnchor.constraint(equalTo: bodyStack.widthAnchor),
        ])

        let branchNormal = branchLabel.trailingAnchor.constraint(lessThanOrEqualTo: chipsStack.leadingAnchor, constant: -6)
        let nameNormal = nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: chipsStack.leadingAnchor, constant: -6)
        let branchHover = branchLabel.trailingAnchor.constraint(lessThanOrEqualTo: hoverActionsStack.leadingAnchor, constant: -6)
        let nameHover = nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: hoverActionsStack.leadingAnchor, constant: -6)
        branchTrailingNormalConstraint = branchNormal
        nameTrailingNormalConstraint = nameNormal
        branchTrailingHoverConstraint = branchHover
        nameTrailingHoverConstraint = nameHover
        branchNormal.isActive = true
        nameNormal.isActive = true
    }

    func update(_ model: WorkspacePodCardModel) {
        let prev = currentModel
        guard prev != model else { return }
        currentModel = model

        surfaceStep = .islandElevated
        let activeChanged = prev?.isActiveWorkspace != model.isActiveWorkspace
        if prev == nil || activeChanged {
            if model.isActiveWorkspace {
                customBorderWidth = 1.5
                customBorderColorProvider = { HTColors.accent.withAlphaComponent(0.72) }
                headerContainer.layer?.backgroundColor = HTColors.accent.withAlphaComponent(0.10).resolvedCGColor(in: headerContainer)
            } else {
                customBorderWidth = 1.0
                customBorderColorProvider = { HTColors.islandBorder }
                headerContainer.layer?.backgroundColor = NSColor.clear.cgColor
            }
            super.refreshTheme()
        }

        if prev == nil || prev?.isCollapsed != model.isCollapsed || activeChanged {
            let iconName = model.isCollapsed ? "folder" : "folder.fill"
            folderIconView.image = NSImage(systemSymbolName: iconName, accessibilityDescription: model.name)
            folderIconView.contentTintColor = model.isActiveWorkspace ? HTColors.accent : HTColors.textSecondary
        }

        if prev?.name != model.name {
            nameLabel.stringValue = model.name
        }
        if prev?.rootPath != model.rootPath {
            headerContainer.toolTip = model.rootPath
        }

        if prev == nil || prev?.branchName != model.branchName {
            if let branch = model.branchName, !branch.isEmpty {
                branchLabel.stringValue = " \(branch) "
                branchLabel.isHidden = false
            } else {
                branchLabel.isHidden = true
            }
        }

        if prev == nil || prev?.isCollapsed != model.isCollapsed {
            chevronButton.image = NSImage(
                systemSymbolName: model.isCollapsed ? "chevron.right" : "chevron.down",
                accessibilityDescription: model.isCollapsed ? "Expand" : "Collapse"
            )
        }

        if prev?.summary != model.summary || prev?.isCollapsed != model.isCollapsed {
            rebuildStatusChips(summary: model.summary, isCollapsed: model.isCollapsed)
        }

        bodyDivider.isHidden = model.isCollapsed
        bodyContainer.isHidden = model.isCollapsed

        if model.isCollapsed {
            // Do not keep mounted row views for collapsed pods
            if !rowViewsByTabID.isEmpty {
                for row in rowViewsByTabID.values {
                    terminalsStack.removeArrangedSubview(row)
                    row.removeFromSuperview()
                }
                rowViewsByTabID.removeAll()
            }
            clearRadarRows()
        } else {
            isRadarCollapsed = model.isRadarCollapsed
            if prev == nil || prev?.isCollapsed == true || prev?.terminalRows != model.terminalRows {
                syncTerminalRows(model.terminalRows)
            }
            if prev == nil
                || prev?.isCollapsed == true
                || prev?.isRadarCollapsed != model.isRadarCollapsed
                || prev?.radarSessions != model.radarSessions
                || (prev?.terminalRows.isEmpty != model.terminalRows.isEmpty) {
                syncRadarRows(model.radarSessions)
            }
        }

        updateHeaderHoverVisibility()
    }

    func updateRadarSessions(_ sessions: [RadarSessionItem], isRadarCollapsed nextCollapsed: Bool) {
        guard let model = currentModel else { return }
        guard model.radarSessions != sessions || model.isRadarCollapsed != nextCollapsed else { return }
        let updated = WorkspacePodCardModel(
            workspaceID: model.workspaceID,
            name: model.name,
            rootPath: model.rootPath,
            branchName: model.branchName,
            isActiveWorkspace: model.isActiveWorkspace,
            isCollapsed: model.isCollapsed,
            isRadarCollapsed: nextCollapsed,
            summary: model.summary,
            terminalRows: model.terminalRows,
            radarSessions: sessions,
            agents: model.agents
        )
        currentModel = updated
        guard !updated.isCollapsed else { return }
        isRadarCollapsed = nextCollapsed
        syncRadarRows(sessions)
    }

    private func syncTerminalRows(_ rows: [WorkspacePodTerminalRowModel]) {
        emptyContainer.isHidden = !rows.isEmpty
        terminalsStack.isHidden = rows.isEmpty

        let desiredIDs = Set(rows.map(\.work.tabID))
        for (tabID, view) in rowViewsByTabID where !desiredIDs.contains(tabID) {
            terminalsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
            rowViewsByTabID.removeValue(forKey: tabID)
        }

        for (index, rowModel) in rows.enumerated() {
            let tabID = rowModel.work.tabID
            let rowView: WorkspacePodTerminalRowView
            if let existing = rowViewsByTabID[tabID] {
                rowView = existing
            } else {
                rowView = WorkspacePodTerminalRowView()
                rowView.onSelect = { [weak self] in self?.onFocusTerminal?(tabID) }
                rowView.onSplit = { [weak self] in self?.onSplitTerminal?(tabID) }
                rowView.onClose = { [weak self] in self?.onCloseTerminal?(tabID) }
                rowView.onRename = { [weak self] in self?.onRenameTerminal?(tabID) }
                rowView.onClearManualTitle = { [weak self] in self?.onClearManualTitle?(tabID) }
                rowView.onPromoteToWorktree = { [weak self] in self?.onPromoteTerminalToWorktree?(tabID) }
                rowView.onMergeWorktree = { [weak self] in self?.onMergeTerminalWorktree?(tabID) }
                rowViewsByTabID[tabID] = rowView
            }

            if index >= terminalsStack.arrangedSubviews.count || terminalsStack.arrangedSubviews[index] !== rowView {
                if rowView.superview === terminalsStack {
                    terminalsStack.removeArrangedSubview(rowView)
                }
                terminalsStack.insertArrangedSubview(rowView, at: min(index, terminalsStack.arrangedSubviews.count))
                rowView.widthAnchor.constraint(equalTo: terminalsStack.widthAnchor).isActive = true
            }
            rowView.update(rowModel)
        }
    }

    private func clearRadarRows() {
        for view in radarRowViews {
            radarRowsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        radarRowViews.removeAll()
        renderedRadarIDs.removeAll()
        radarSectionStack.isHidden = true
    }

    private func syncRadarRows(_ sessions: [RadarSessionItem]) {
        let maxVisible = 3
        let visible = Array(sessions.prefix(maxVisible))
        guard !visible.isEmpty else {
            clearRadarRows()
            return
        }

        radarSectionStack.isHidden = false
        radarTopDivider.isHidden = (currentModel?.terminalRows.isEmpty ?? true)
        radarHeaderButton.configure(
            title: "Возможные сессии (\(sessions.count))",
            isCollapsed: isRadarCollapsed
        )

        if isRadarCollapsed {
            radarRowsStack.isHidden = true
            radarOverflowButton.isHidden = true
            return
        }

        radarRowsStack.isHidden = false

        let overflow = sessions.count - visible.count
        if overflow > 0 {
            radarOverflowButton.attributedTitle = NSAttributedString(
                string: "Ещё \(overflow) в радаре (⌘⇧A)…",
                attributes: [.font: HTTypography.micro, .foregroundColor: HTColors.accent]
            )
            radarOverflowButton.isHidden = false
        } else {
            radarOverflowButton.isHidden = true
        }

        guard renderedRadarIDs != visible else { return }
        renderedRadarIDs = visible

        for view in radarRowViews {
            radarRowsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        radarRowViews.removeAll()

        for item in visible {
            let row = WorkspacePodRadarRowView(item: item) { [weak self] in
                self?.onContinueRadarSession?(item)
            }
            radarRowsStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: radarRowsStack.widthAnchor).isActive = true
            radarRowViews.append(row)
        }
    }

    private func toggleRadarSectionCollapsed() {
        guard let model = currentModel else { return }
        isRadarCollapsed.toggle()
        Self.setRadarCollapsed(isRadarCollapsed, forRootPath: model.rootPath)
        currentModel = WorkspacePodCardModel(
            workspaceID: model.workspaceID,
            name: model.name,
            rootPath: model.rootPath,
            branchName: model.branchName,
            isActiveWorkspace: model.isActiveWorkspace,
            isCollapsed: model.isCollapsed,
            isRadarCollapsed: isRadarCollapsed,
            summary: model.summary,
            terminalRows: model.terminalRows,
            radarSessions: model.radarSessions,
            agents: model.agents
        )
        syncRadarRows(model.radarSessions)
    }

    private static func isRadarCollapsed(forRootPath path: String) -> Bool {
        HammertimeAppDelegate.sharedUIStateStore.cachedLoad().collapsedRadarWorkspaceIDs.contains(path)
    }

    private static func setRadarCollapsed(_ collapsed: Bool, forRootPath path: String) {
        _ = try? HammertimeAppDelegate.sharedUIStateStore.update { state in
            var set = Set(state.collapsedRadarWorkspaceIDs)
            if collapsed {
                set.insert(path)
            } else {
                set.remove(path)
            }
            state.collapsedRadarWorkspaceIDs = Array(set).sorted()
        }
    }

    @objc private func openRadarTapped() {
        onOpenSessionRadar?()
    }

    private func rebuildStatusChips(summary: WorkspacePodStatusSummary, isCollapsed: Bool) {
        for view in chipsStack.arrangedSubviews {
            chipsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        if isCollapsed {
            if summary.errorCount > 0 {
                chipsStack.addArrangedSubview(makeStatusChip(title: "! \(summary.errorCount)", color: HTColors.signalError))
            }
            if summary.needsInputCount > 0 {
                chipsStack.addArrangedSubview(makeStatusChip(title: "? \(summary.needsInputCount)", color: HTColors.signalAttention))
            }
            if summary.workingCount > 0 {
                chipsStack.addArrangedSubview(makeStatusChip(title: "● \(summary.workingCount)", color: HTColors.signalLive))
            }
            if summary.errorCount == 0 && summary.needsInputCount == 0 && summary.workingCount == 0 && summary.totalTerminals > 0 {
                chipsStack.addArrangedSubview(makeStatusChip(title: "\(summary.totalTerminals)", color: HTColors.textSecondary))
            }
        } else if summary.totalTerminals > 0 {
            let countLabel = NSTextField(labelWithString: "\(summary.totalTerminals)")
            countLabel.font = HTTypography.micro
            countLabel.textColor = HTColors.textTertiary
            chipsStack.addArrangedSubview(countLabel)
        }
    }

    private func makeStatusChip(title: String, color: NSColor) -> NSButton {
        let button = NSButton(title: title, target: self, action: #selector(collapsedChipTapped))
        button.isBordered = false
        button.bezelStyle = .regularSquare
        button.font = HTTypography.badge
        button.wantsLayer = true
        button.layer?.cornerRadius = 5
        button.layer?.backgroundColor = color.withAlphaComponent(0.18).resolvedCGColor(in: self)
        button.layer?.borderWidth = 1
        button.layer?.borderColor = color.withAlphaComponent(0.4).resolvedCGColor(in: self)
        button.attributedTitle = NSAttributedString(
            string: " \(title) ",
            attributes: [.font: HTTypography.badge, .foregroundColor: color]
        )
        button.toolTip = "Expand pod & jump to priority terminal"
        return button
    }

    // MARK: - Header Tracking & Interactions

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let headerTrackingArea {
            headerContainer.removeTrackingArea(headerTrackingArea)
        }
        let area = NSTrackingArea(
            rect: headerContainer.bounds,
            options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        headerContainer.addTrackingArea(area)
        headerTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHeaderHovered = true
        updateHeaderHoverVisibility()
    }

    override func mouseExited(with event: NSEvent) {
        isHeaderHovered = false
        updateHeaderHoverVisibility()
    }

    private func updateHeaderHoverVisibility() {
        hoverActionsStack.isHidden = !isHeaderHovered
        chipsStack.isHidden = isHeaderHovered
        branchTrailingNormalConstraint?.isActive = !isHeaderHovered
        nameTrailingNormalConstraint?.isActive = !isHeaderHovered
        branchTrailingHoverConstraint?.isActive = isHeaderHovered
        nameTrailingHoverConstraint?.isActive = isHeaderHovered
    }

    override func mouseDown(with event: NSEvent) {
        let ptInHeader = headerContainer.convert(event.locationInWindow, from: nil)
        if headerContainer.bounds.contains(ptInHeader) {
            if chevronButton.frame.contains(ptInHeader)
                || (!hoverActionsStack.isHidden && hoverActionsStack.frame.contains(ptInHeader))
                || (!chipsStack.isHidden && chipsStack.frame.contains(ptInHeader)) {
                super.mouseDown(with: event)
                return
            }
            if event.clickCount == 2 {
                onToggleCollapse?()
            } else {
                onSelectWorkspace?()
            }
            return
        }
        super.mouseDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let ptInHeader = headerContainer.convert(event.locationInWindow, from: nil)
        guard headerContainer.bounds.contains(ptInHeader), let model = currentModel else {
            return super.menu(for: event)
        }
        let menu = NSMenu()
        let newTerm = NSMenuItem(title: "New Terminal", action: #selector(newTerminalTapped), keyEquivalent: "")
        newTerm.target = self
        menu.addItem(newTerm)

        if onNewWorktree != nil {
            let newWT = NSMenuItem(title: "New Worktree…", action: #selector(newWorktreeTapped), keyEquivalent: "")
            newWT.target = self
            menu.addItem(newWT)
        }

        if !model.agents.isEmpty {
            let agentsItem = NSMenuItem(title: "Launch Agent", action: nil, keyEquivalent: "")
            let sub = NSMenu()
            for (idx, preset) in model.agents.enumerated() {
                let item = NSMenuItem(title: preset.name, action: #selector(pickAgentMenuItem(_:)), keyEquivalent: "")
                item.target = self
                item.tag = idx
                sub.addItem(item)
            }
            agentsItem.submenu = sub
            menu.addItem(agentsItem)
        }

        menu.addItem(.separator())
        let toggleItem = NSMenuItem(
            title: model.isCollapsed ? "Expand Pod" : "Collapse Pod",
            action: #selector(toggleCollapseTapped),
            keyEquivalent: ""
        )
        toggleItem.target = self
        menu.addItem(toggleItem)

        let closeItem = NSMenuItem(title: "Close Workspace", action: #selector(closeWorkspaceTapped), keyEquivalent: "")
        closeItem.target = self
        menu.addItem(closeItem)
        return menu
    }

    @objc private func toggleCollapseTapped() {
        onToggleCollapse?()
    }

    @objc private func newTerminalTapped() {
        onSelectWorkspace?()
        onNewTerminal?()
    }

    @objc private func newWorktreeTapped() {
        onSelectWorkspace?()
        onNewWorktree?()
    }

    @objc private func launchAgentTapped(_ sender: NSView) {
        onSelectWorkspace?()
        guard let agents = currentModel?.agents, !agents.isEmpty else { return }
        let menu = NSMenu()
        for (idx, preset) in agents.enumerated() {
            let item = NSMenuItem(title: preset.name, action: #selector(pickAgentMenuItem(_:)), keyEquivalent: "")
            item.target = self
            item.tag = idx
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 2), in: sender)
    }

    @objc private func pickAgentMenuItem(_ sender: NSMenuItem) {
        guard let agents = currentModel?.agents, sender.tag >= 0, sender.tag < agents.count else { return }
        onSelectWorkspace?()
        onLaunchAgent?(agents[sender.tag])
    }

    @objc private func closeWorkspaceTapped() {
        onCloseWorkspace?()
    }

    @objc private func collapsedChipTapped() {
        if let top = currentModel?.summary.highestPriorityTerminal {
            onFocusTerminal?(top.tabID)
        } else {
            onToggleCollapse?()
            onSelectWorkspace?()
        }
    }

    override func refreshTheme() {
        super.refreshTheme()
        nameLabel.textColor = HTColors.textPrimary
        branchLabel.textColor = HTColors.textSecondary
        branchLabel.layer?.backgroundColor = HTColors.islandSurface.withAlphaComponent(0.88).resolvedCGColor(in: branchLabel)
        branchLabel.layer?.borderWidth = 0.75
        branchLabel.layer?.borderColor = HTColors.hairline.resolvedCGColor(in: branchLabel)
        emptyLabel.textColor = HTColors.textTertiary
        bodyDivider.refreshTheme()
        radarTopDivider.refreshTheme()
        radarHeaderButton.refreshTheme()
        if let model = currentModel {
            folderIconView.contentTintColor = model.isActiveWorkspace ? HTColors.accent : HTColors.textSecondary
            headerContainer.layer?.backgroundColor = (model.isActiveWorkspace
                ? HTColors.accent.withAlphaComponent(0.10)
                : NSColor.clear
            ).resolvedCGColor(in: headerContainer)
            rebuildStatusChips(summary: model.summary, isCollapsed: model.isCollapsed)
        }
        for row in rowViewsByTabID.values {
            row.refreshTheme()
        }
        for row in radarRowViews {
            row.refreshTheme()
        }
    }

    func reloadSharedUIPreferences() {
        guard let model = currentModel else { return }
        let nextCollapsed = Self.isRadarCollapsed(forRootPath: model.rootPath)
        guard nextCollapsed != model.isRadarCollapsed || nextCollapsed != isRadarCollapsed else { return }
        updateRadarSessions(model.radarSessions, isRadarCollapsed: nextCollapsed)
    }
}

@MainActor
final class WorkspacePodRadarRowView: NSView, HTThemeRefreshable {
    private let item: RadarSessionItem
    private let showFolderContext: Bool
    private let onAction: () -> Void
    private let borderLayer = CAShapeLayer()
    private let dotView = HTStatusDotView()
    private let titleLabel = PodPassthroughLabel(labelText: "")
    private let detailLabel = PodPassthroughLabel(labelText: "")
    private let badgeLabel = PodPassthroughLabel(labelText: "")
    private let actionButton: HTPillButton

    init(item: RadarSessionItem, showFolderContext: Bool = false, onAction: @escaping () -> Void) {
        self.item = item
        self.showFolderContext = showFolderContext
        self.onAction = onAction
        self.actionButton = HTPillButton(
            title: item.primaryActionTitle,
            fontSize: 10,
            weight: .semibold,
            cornerRadius: 5,
            horizontalPadding: 6,
            verticalPadding: 1,
            toolTip: item.resumeCommand ?? item.workingDirectory.path
        )
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        layer?.cornerRadius = HTDesignTokens.Radius.s
        layer?.cornerCurve = .continuous

        borderLayer.fillColor = nil
        borderLayer.lineWidth = 1
        borderLayer.lineDashPattern = item.origin.isLiveExternalProcess ? nil : [3, 2]
        layer?.addSublayer(borderLayer)

        dotView.translatesAutoresizingMaskIntoConstraints = false
        switch item.status {
        case .needsInput: dotView.status = .attention
        case .error: dotView.status = .error
        case .working: dotView.status = .running
        case .idle, .recent: dotView.status = .idle
        }

        // Give the full top line to the Russian task title (agent tag lives cleanly on line 2).
        let primaryText = item.compactDisplayTitle.isEmpty ? item.title : item.compactDisplayTitle
        titleLabel.stringValue = primaryText
        titleLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        badgeLabel.stringValue = " \(item.origin.shortBadge) "
        badgeLabel.font = NSFont.monospacedSystemFont(ofSize: 9, weight: .semibold)
        badgeLabel.wantsLayer = true
        badgeLabel.layer?.cornerRadius = 3.5
        badgeLabel.translatesAutoresizingMaskIntoConstraints = false
        badgeLabel.setContentHuggingPriority(.required, for: .horizontal)
        badgeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        var metaParts: [String] = []
        if showFolderContext {
            let folderName = item.workingDirectory.lastPathComponent
            if !folderName.isEmpty {
                metaParts.append(folderName)
            }
        }
        if item.agentKind.supportsResume {
            metaParts.append(item.agentKind.shortTag)
        }
        metaParts.append(item.statusDetail)
        detailLabel.stringValue = metaParts.joined(separator: " · ")
        detailLabel.font = HTTypography.micro
        detailLabel.lineBreakMode = .byTruncatingTail
        detailLabel.translatesAutoresizingMaskIntoConstraints = false
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        actionButton.target = self
        actionButton.action = #selector(actionTapped)
        actionButton.setContentHuggingPriority(.required, for: .horizontal)
        actionButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        toolTip = "\(primaryText)\n\(item.origin.fullSourceDescription)\n\(item.workingDirectory.path)"

        addSubview(dotView)
        addSubview(titleLabel)
        addSubview(detailLabel)
        addSubview(badgeLabel)
        addSubview(actionButton)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 40),

            dotView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
            dotView.topAnchor.constraint(equalTo: topAnchor, constant: 8),

            actionButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            actionButton.centerYAnchor.constraint(equalTo: centerYAnchor),

            titleLabel.leadingAnchor.constraint(equalTo: dotView.trailingAnchor, constant: 6),
            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: actionButton.leadingAnchor, constant: -6),

            badgeLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            badgeLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 2),

            detailLabel.leadingAnchor.constraint(equalTo: badgeLabel.trailingAnchor, constant: 5),
            detailLabel.centerYAnchor.constraint(equalTo: badgeLabel.centerYAnchor),
            detailLabel.trailingAnchor.constraint(lessThanOrEqualTo: actionButton.leadingAnchor, constant: -6),
        ])

        refreshTheme()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        borderLayer.frame = bounds
        borderLayer.path = CGPath(
            roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
            cornerWidth: HTDesignTokens.Radius.s,
            cornerHeight: HTDesignTokens.Radius.s,
            transform: nil
        )
    }

    @objc private func actionTapped() {
        onAction()
    }

    func refreshTheme() {
        layer?.backgroundColor = HTColors.terminalWell.withAlphaComponent(0.75).resolvedCGColor(in: self)
        let stroke = item.origin.isLiveExternalProcess ? HTColors.panelBorder : HTColors.islandBorder
        borderLayer.strokeColor = stroke.resolvedCGColor(in: self)
        titleLabel.textColor = HTColors.textPrimary
        detailLabel.textColor = (item.status == .needsInput) ? HTColors.signalAttention : HTColors.textSecondary
        badgeLabel.textColor = item.origin.isLiveExternalProcess ? HTColors.accent : HTColors.textSecondary
        badgeLabel.layer?.backgroundColor = (item.origin.isLiveExternalProcess
            ? HTColors.accent.withAlphaComponent(0.16)
            : HTColors.pillFill
        ).resolvedCGColor(in: badgeLabel)
        dotView.refreshTheme()
        actionButton.refreshTheme()
    }
}

@MainActor
private final class PodPassthroughImageView: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor
private final class PodPassthroughLabel: NSTextField {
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
private final class PodRadarHeaderButton: NSView, HTThemeRefreshable {
    var onToggle: (() -> Void)?

    private let chevronView = PodPassthroughImageView()
    private let titleLabel = PodPassthroughLabel(labelText: "")
    private var isCollapsedState = false
    private var isHovered = false
    private var hoverTrackingArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        layer?.cornerRadius = HTDesignTokens.Radius.xs

        chevronView.translatesAutoresizingMaskIntoConstraints = false
        chevronView.imageScaling = .scaleProportionallyDown

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = NSFont.systemFont(ofSize: 10, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail

        addSubview(chevronView)
        addSubview(titleLabel)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 20),

            chevronView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 3),
            chevronView.centerYAnchor.constraint(equalTo: centerYAnchor),
            chevronView.widthAnchor.constraint(equalToConstant: 10),
            chevronView.heightAnchor.constraint(equalToConstant: 10),

            titleLabel.leadingAnchor.constraint(equalTo: chevronView.trailingAnchor, constant: 4),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        refreshTheme()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(title: String, isCollapsed: Bool) {
        isCollapsedState = isCollapsed
        titleLabel.stringValue = title
        let symbol = isCollapsed ? "chevron.right" : "chevron.down"
        let cfg = NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
        chevronView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(cfg)
        toolTip = isCollapsed ? "Развернуть возможные сессии" : "Свернуть возможные сессии"
        refreshTheme()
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
        isHovered = true
        refreshTheme()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        refreshTheme()
    }

    override func mouseDown(with event: NSEvent) {
        onToggle?()
    }

    func refreshTheme() {
        layer?.backgroundColor = (isHovered ? HTColors.rowHover : .clear).resolvedCGColor(in: self)
        titleLabel.textColor = isHovered ? HTColors.textSecondary : HTColors.textTertiary
        chevronView.contentTintColor = isHovered ? HTColors.textSecondary : HTColors.textTertiary
    }
}
