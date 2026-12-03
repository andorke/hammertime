import AppKit
import GhosttyTerminal
import HammertimeCore

@MainActor
final class TerminalControllerPool {
    static let shared = TerminalControllerPool()

    let controller: TerminalController
    private let hasGhosttyConfigFile: Bool
    private var lastAppliedTheme: HammertimeTheme?
    private var lastAppliedPalette: HammertimeColorPalette?

    private init() {
        let configURL = GhosttyThemeParser.defaultConfigURL
        let exists = FileManager.default.fileExists(atPath: configURL.path)
        self.hasGhosttyConfigFile = exists
        if exists {
            self.controller = TerminalController(configFilePath: configURL.path, theme: TerminalTheme())
        } else {
            let defaultPalette = HammertimeIcons.isDark()
                ? HammertimeThemePresets.islandsDark
                : HammertimeThemePresets.islandsLight
            let defaultConfig = Self.makeTerminalConfiguration(
                from: defaultPalette,
                startingFrom: .default
            )
            self.controller = TerminalController(configuration: defaultConfig, theme: TerminalTheme())
        }
    }

    func applyTheme(_ theme: HammertimeTheme, palette: HammertimeColorPalette?, force: Bool = false) {
        if !force, lastAppliedTheme == theme, lastAppliedPalette == palette {
            return
        }
        lastAppliedTheme = theme
        lastAppliedPalette = palette

        let ghosttyExists = FileManager.default.fileExists(atPath: GhosttyThemeParser.defaultConfigURL.path)
        if theme == .ghostty && ghosttyExists {
            _ = controller.setTerminalConfiguration(TerminalConfiguration())
            return
        }

        if let palette {
            let base: TerminalConfiguration = hasGhosttyConfigFile ? TerminalConfiguration() : .default
            let config = Self.makeTerminalConfiguration(from: palette, startingFrom: base)
            _ = controller.setTerminalConfiguration(config)
            return
        }

        if hasGhosttyConfigFile {
            _ = controller.setTerminalConfiguration(TerminalConfiguration())
        } else {
            let fallbackPalette: HammertimeColorPalette
            switch theme {
            case .light:
                fallbackPalette = HammertimeThemePresets.islandsLight
            case .dark:
                fallbackPalette = HammertimeThemePresets.islandsDark
            default:
                fallbackPalette = HammertimeIcons.isDark()
                    ? HammertimeThemePresets.islandsDark
                    : HammertimeThemePresets.islandsLight
            }
            let config = Self.makeTerminalConfiguration(from: fallbackPalette, startingFrom: .default)
            _ = controller.setTerminalConfiguration(config)
        }
    }

    private static func makeTerminalConfiguration(
        from palette: HammertimeColorPalette,
        startingFrom base: TerminalConfiguration
    ) -> TerminalConfiguration {
        TerminalConfiguration(startingFrom: base) { builder in
            builder.withBackground(palette.terminalWell)
            builder.withForeground(palette.foreground)
            builder.withSelectionBackground(palette.selectionSurface)
            builder.withSelectionForeground(palette.foreground)
            builder.withCursorColor(palette.cursor)
            builder.withCursorText(palette.terminalWell)
            for (index, color) in palette.ansiPalette.prefix(16).enumerated() {
                builder.withPalette(index, color: color)
            }
        }
    }
}

@MainActor
final class TerminalTabContentView: NSView, HTThemeRefreshable {
    var onTitleChanged: ((UUID, String) -> Void)?
    var onDirectoryChanged: ((UUID, URL) -> Void)?
    var onBell: ((UUID) -> Void)?
    var onCommandFinished: ((UUID, Int?, UInt64) -> Void)?
    var onProgressChanged: ((UUID, TerminalActivityState) -> Void)?
    var onLeafFocused: ((UUID, UUID) -> Void)?
    var onCloseLeaf: ((UUID, UUID, Bool) -> Void)?
    var onOpenFileLink: ((URL, Int?, Int?) -> Void)?
    var onPromoteToWorktree: ((UUID) -> Void)?
    var onMergeWorktree: ((UUID) -> Void)?
    var onResumePendingSession: ((UUID) -> Void)?
    var onOpenPendingShellOnly: ((UUID) -> Void)?
    var onLeafSnapshotChanged: ((UUID, UUID, TerminalLeafSnapshot) -> Void)?
    var onLeafConnected: ((UUID, UUID) -> Void)?
    var onSplitRootChanged: ((UUID, TerminalSplitNode) -> Void)?

    let tabID: UUID

    private let controller: TerminalController
    private let persistentTerminals: PersistentTerminalController
    private var leafHosts: [UUID: TerminalLeafHost] = [:]
    private var leafSnapshots: [UUID: TerminalLeafSnapshot] = [:]
    private var leafPlaceholders: [UUID: NSView] = [:]
    private var leafLaunches: [UUID: Task<Void, Never>] = [:]
    private var failedLeaves: Set<UUID> = []
    private var approvedRestores: [UUID: Bool] = [:]
    private var metadataTask: Task<Void, Never>?
    private var isTornDown = false
    private let isolationHeaderBar = NSView()
    private let isolationChip = HTIsolationChipView(mode: .local)
    private let statusDot = HTStatusDotView(status: .idle)
    private let statusDescriptionLabel = NSTextField(labelWithString: "")
    private let statusSeparatorLabel = NSTextField(labelWithString: "·")
    private let isolationDetailLabel = NSTextField(labelWithString: "")
    private let promoteButton = HTPillButton(title: "→ В Worktree", fontSize: 10.5, cornerRadius: 4, horizontalPadding: 7, verticalPadding: 1, toolTip: "Move local session and uncommitted changes into an isolated Git Worktree")
    private let mergeWorktreeButton = HTPillButton(title: "Squash & Merge", fontSize: 10.5, cornerRadius: 4, horizontalPadding: 7, verticalPadding: 1, toolTip: "Squash & merge this worktree back into its base branch")
    private let headerDivider = HTHairlineView(orientation: .horizontal)
    private let splitHostContainer = NSView()
    private var restoreOverlayView: TerminalRestoreOverlayView?
    private var headerHeightConstraint: NSLayoutConstraint?
    private var showsIsolationHeader = true
    private struct HeaderRenderKey: Equatable {
        let severity: TerminalBadgeSeverity
        let statusText: String
        let isolationMode: TerminalIsolationMode
        let workingDirectoryPath: String
        let isGitRepository: Bool
        let hasPendingRestore: Bool
    }

    private var lastHeaderRenderKey: HeaderRenderKey?
    private var lastIsolationMode: TerminalIsolationMode = .local
    private var lastStatusSeverity: TerminalBadgeSeverity = .idle
    private var lastHasGitRepo = false
    private var renderedSplitRoot: TerminalSplitNode?
    private var activeLeafIDValue: UUID?
    private var pendingWorkingDirectories: [UUID: URL] = [:]
    private var pendingFocusLeafID: UUID?
    private var repositoryRoot: URL?
    private var isActiveSurface = false

    init(
        tabID: UUID,
        controller: TerminalController = TerminalControllerPool.shared.controller,
        persistentTerminals: PersistentTerminalController = .shared
    ) {
        self.tabID = tabID
        self.controller = controller
        self.persistentTerminals = persistentTerminals
        super.init(frame: .zero)
        setupIsolationHeader()
    }

    private func setupIsolationHeader() {
        isolationHeaderBar.translatesAutoresizingMaskIntoConstraints = false
        isolationHeaderBar.wantsLayer = true
        headerDivider.translatesAutoresizingMaskIntoConstraints = false
        splitHostContainer.translatesAutoresizingMaskIntoConstraints = false

        statusDescriptionLabel.translatesAutoresizingMaskIntoConstraints = false
        statusDescriptionLabel.font = HTTypography.caption
        statusDescriptionLabel.lineBreakMode = .byTruncatingTail
        statusDescriptionLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        statusDescriptionLabel.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(400), for: .horizontal)

        statusSeparatorLabel.translatesAutoresizingMaskIntoConstraints = false
        statusSeparatorLabel.font = HTTypography.caption
        statusSeparatorLabel.setContentHuggingPriority(.required, for: .horizontal)
        statusSeparatorLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        isolationDetailLabel.translatesAutoresizingMaskIntoConstraints = false
        isolationDetailLabel.font = HTTypography.monoCaption
        isolationDetailLabel.lineBreakMode = .byTruncatingMiddle
        isolationDetailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        promoteButton.target = self
        promoteButton.action = #selector(promoteToWorktreeTapped)
        promoteButton.isHidden = true

        mergeWorktreeButton.target = self
        mergeWorktreeButton.action = #selector(mergeWorktreeTapped)
        mergeWorktreeButton.isHidden = true

        isolationHeaderBar.addSubview(isolationChip)
        isolationHeaderBar.addSubview(statusDot)
        isolationHeaderBar.addSubview(statusDescriptionLabel)
        isolationHeaderBar.addSubview(statusSeparatorLabel)
        isolationHeaderBar.addSubview(isolationDetailLabel)
        isolationHeaderBar.addSubview(promoteButton)
        isolationHeaderBar.addSubview(mergeWorktreeButton)

        addSubview(isolationHeaderBar)
        addSubview(headerDivider)
        addSubview(splitHostContainer)

        let heightC = isolationHeaderBar.heightAnchor.constraint(equalToConstant: 26)
        headerHeightConstraint = heightC

        NSLayoutConstraint.activate([
            isolationHeaderBar.topAnchor.constraint(equalTo: topAnchor),
            isolationHeaderBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            isolationHeaderBar.trailingAnchor.constraint(equalTo: trailingAnchor),
            heightC,

            isolationChip.leadingAnchor.constraint(equalTo: isolationHeaderBar.leadingAnchor, constant: 8),
            isolationChip.centerYAnchor.constraint(equalTo: isolationHeaderBar.centerYAnchor),

            statusDot.leadingAnchor.constraint(equalTo: isolationChip.trailingAnchor, constant: 8),
            statusDot.centerYAnchor.constraint(equalTo: isolationHeaderBar.centerYAnchor),

            statusDescriptionLabel.leadingAnchor.constraint(equalTo: statusDot.trailingAnchor, constant: 5),
            statusDescriptionLabel.centerYAnchor.constraint(equalTo: isolationHeaderBar.centerYAnchor),
            statusDescriptionLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 280),

            statusSeparatorLabel.leadingAnchor.constraint(equalTo: statusDescriptionLabel.trailingAnchor, constant: 6),
            statusSeparatorLabel.centerYAnchor.constraint(equalTo: isolationHeaderBar.centerYAnchor),

            isolationDetailLabel.leadingAnchor.constraint(equalTo: statusSeparatorLabel.trailingAnchor, constant: 6),
            isolationDetailLabel.centerYAnchor.constraint(equalTo: isolationHeaderBar.centerYAnchor),

            mergeWorktreeButton.trailingAnchor.constraint(equalTo: isolationHeaderBar.trailingAnchor, constant: -8),
            mergeWorktreeButton.centerYAnchor.constraint(equalTo: isolationHeaderBar.centerYAnchor),

            promoteButton.trailingAnchor.constraint(equalTo: isolationHeaderBar.trailingAnchor, constant: -8),
            promoteButton.centerYAnchor.constraint(equalTo: isolationHeaderBar.centerYAnchor),

            isolationDetailLabel.trailingAnchor.constraint(lessThanOrEqualTo: promoteButton.leadingAnchor, constant: -8),

            headerDivider.topAnchor.constraint(equalTo: isolationHeaderBar.bottomAnchor),
            headerDivider.leadingAnchor.constraint(equalTo: leadingAnchor),
            headerDivider.heightAnchor.constraint(equalToConstant: 1),
            headerDivider.trailingAnchor.constraint(equalTo: trailingAnchor),

            splitHostContainer.topAnchor.constraint(equalTo: headerDivider.bottomAnchor),
            splitHostContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
            splitHostContainer.trailingAnchor.constraint(equalTo: trailingAnchor),
            splitHostContainer.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        refreshTheme()
    }

    func setIsolationHeaderVisible(_ visible: Bool) {
        showsIsolationHeader = visible
        isolationHeaderBar.isHidden = !visible
        headerDivider.isHidden = !visible
        headerHeightConstraint?.constant = visible ? 26 : 0
    }

    @objc private func promoteToWorktreeTapped() {
        onPromoteToWorktree?(tabID)
    }

    @objc private func mergeWorktreeTapped() {
        onMergeWorktree?(tabID)
    }

    func refreshTheme() {
        isolationHeaderBar.layer?.backgroundColor = HTColors.islandSurface.resolvedCGColor(in: isolationHeaderBar)
        isolationDetailLabel.textColor = HTColors.textTertiary
        statusSeparatorLabel.textColor = HTColors.textTertiary
        applyStatusColor()
        statusDot.refreshTheme()
        isolationChip.refreshTheme()
        restoreOverlayView?.refreshTheme()
    }

    private func applyStatusColor() {
        switch lastStatusSeverity {
        case .error:
            statusDescriptionLabel.textColor = HTColors.signalError
        case .attention:
            statusDescriptionLabel.textColor = HTColors.signalAttention
        case .working:
            statusDescriptionLabel.textColor = HTColors.signalLive
        case .done, .idle:
            statusDescriptionLabel.textColor = HTColors.textSecondary
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    var activeLeafID: UUID? {
        if let activeLeafIDValue, leafHosts[activeLeafIDValue] != nil {
            return activeLeafIDValue
        }
        return renderedSplitRoot?.leafSessionIDs.first
    }

    var isTerminalFirstResponder: Bool {
        guard let responder = window?.firstResponder as? NSView else {
            return false
        }
        return responder.isDescendant(of: self)
    }

    var hasLiveSurface: Bool {
        leafHosts.values.contains { $0.terminalView.attachedSurface != nil }
    }

    var hasSurfacesForAllLeaves: Bool {
        guard let leaves = renderedSplitRoot?.leafSessionIDs, !leaves.isEmpty else { return false }
        return leaves.allSatisfy { leafHosts[$0]?.terminalView.attachedSurface != nil }
    }

    var hasHostsForAllLeaves: Bool {
        guard let leaves = renderedSplitRoot?.leafSessionIDs, !leaves.isEmpty else { return false }
        return leaves.allSatisfy { leafHosts[$0] != nil }
    }

    func workingDirectory(forLeaf leafID: UUID) -> URL? {
        leafHosts[leafID]?.workingDirectory
    }

    func setInitialWorkingDirectory(_ url: URL, forLeaf leafID: UUID) {
        pendingWorkingDirectories[leafID] = url.standardizedFileURL
    }

    func requestFocus(leafID: UUID) {
        pendingFocusLeafID = leafID
        if let host = leafHosts[leafID] {
            pendingFocusLeafID = nil
            DispatchQueue.main.async {
                _ = host.terminalView.acquireProgrammaticFocus()
            }
        }
    }

    func focusActiveLeaf() {
        guard let leafID = activeLeafID else { return }
        requestFocus(leafID: leafID)
    }

    @discardableResult
    func pasteText(_ text: String) -> Bool {
        guard !text.isEmpty,
              let leafID = activeLeafID,
              let host = leafHosts[leafID] else {
            return false
        }
        return host.terminalView.paste(text: text)
    }

    func clearActiveTerminal() {
        if let responder = window?.firstResponder as? HammertimeTerminalSurfaceView {
            _ = responder.performBindingAction("clear_screen")
            return
        }
        guard let leafID = activeLeafID else { return }
        _ = leafHosts[leafID]?.terminalView.performBindingAction("clear_screen")
    }

    func setSurfaceActive(_ active: Bool) {
        isActiveSurface = active
        for host in leafHosts.values {
            host.terminalView.setSurfaceVisible(active)
        }
    }

    func update(
        session: TerminalSession,
        workspaceID: UUID,
        repositoryRoot: URL?,
        isActive: Bool,
        envVars: [String: String] = [:],
        restoreMode: SessionRestoreMode = .prompt,
        preservePlaceholders: Set<UUID> = [],
        isGitRepository: Bool = false
    ) {
        guard !isTornDown else { return }
        self.repositoryRoot = repositoryRoot?.standardizedFileURL
        self.isActiveSurface = isActive
        self.lastIsolationMode = session.isolationMode
        self.lastHasGitRepo = isGitRepository

        let presentation = TerminalSmartTitleResolver.resolve(
            session: session,
            workspaceName: repositoryRoot?.lastPathComponent
        )
        let statusText = presentation.tickerText ?? "Ждёт команду"
        let headerKey = HeaderRenderKey(
            severity: presentation.severity,
            statusText: statusText,
            isolationMode: session.isolationMode,
            workingDirectoryPath: session.workingDirectory.path,
            isGitRepository: isGitRepository,
            hasPendingRestore: session.pendingRestore != nil
        )
        if headerKey != lastHeaderRenderKey {
            lastHeaderRenderKey = headerKey
            lastStatusSeverity = presentation.severity
            switch presentation.severity {
            case .error: statusDot.status = .error
            case .attention: statusDot.status = .attention
            case .working: statusDot.status = .running
            case .done, .idle: statusDot.status = .idle
            }
            statusDescriptionLabel.stringValue = statusText
            statusDescriptionLabel.toolTip = statusText
            applyStatusColor()

            switch session.isolationMode {
            case .worktree(let meta):
                isolationChip.mode = .worktree
                isolationChip.customText = "WT · \(meta.branch)"
                isolationDetailLabel.stringValue = meta.worktreePath.path
                promoteButton.isHidden = true
                mergeWorktreeButton.isHidden = session.pendingRestore != nil
            case .local:
                isolationChip.mode = .local
                isolationChip.customText = "Local"
                isolationDetailLabel.stringValue = session.workingDirectory.path
                promoteButton.isHidden = !isGitRepository || session.pendingRestore != nil
                mergeWorktreeButton.isHidden = true
            }
        }

        if let pendingRestore = session.pendingRestore, session.leafSnapshots.isEmpty {
            showRestoreOverlay(session: session, descriptor: pendingRestore)
            return
        }
        hideRestoreOverlayIfNeeded()

        let leaves = session.splitRoot.leafSessionIDs
        let validLeafIDs = Set(leaves)
        let isMultiPane = leaves.count > 1

        for (leafID, host) in leafHosts where !validLeafIDs.contains(leafID) {
            host.terminalView.delegate = nil
            host.containerView.removeFromSuperview()
            leafHosts.removeValue(forKey: leafID)
            pendingWorkingDirectories.removeValue(forKey: leafID)
        }
        for leafID in leafPlaceholders.keys where !validLeafIDs.contains(leafID) {
            leafPlaceholders.removeValue(forKey: leafID)?.removeFromSuperview()
            leafLaunches.removeValue(forKey: leafID)?.cancel()
            failedLeaves.remove(leafID)
        }

        for leafID in leaves {
            // Radar can enrich agent identity while the surface stays alive.
            if var current = leafSnapshots[leafID], let incoming = session.leafSnapshots[leafID] {
                current.agentKind = incoming.agentKind
                current.resumeSessionID = incoming.resumeSessionID
                leafSnapshots[leafID] = current
            }
            let launchCommand: String? = (leafID == session.id) ? session.initialCommand : nil
            ensureLeafHost(
                leafID: leafID,
                session: session,
                workspaceID: workspaceID,
                snapshot: session.leafSnapshots[leafID],
                defaultDirectory: session.leafSnapshots[leafID].map { URL(fileURLWithPath: $0.workingDirectoryPath) } ?? session.workingDirectory,
                initialCommand: launchCommand,
                envVars: envVars,
                restoreMode: restoreMode,
                preservePlaceholder: preservePlaceholders.contains(leafID),
                context: isMultiPane ? .split : .window
            )
            leafHosts[leafID]?.repositoryRoot = self.repositoryRoot
        }

        if activeLeafIDValue.map({ !leaves.contains($0) }) ?? true {
            activeLeafIDValue = session.focusedLeafID.flatMap { leaves.contains($0) ? $0 : nil } ?? leaves.first
        }

        if renderedSplitRoot != session.splitRoot {
            rebuildSplitHierarchy(for: session.splitRoot)
        }

        let focusedLeaf = activeLeafID
        for leafID in leaves {
            guard let host = leafHosts[leafID] else { continue }
            host.containerView.updateFocusBorder(
                enabled: isMultiPane,
                focused: isMultiPane && leafID == focusedLeaf
            )
            host.terminalView.setSurfaceVisible(isActive)
        }

        if let focusID = pendingFocusLeafID, let host = leafHosts[focusID] {
            pendingFocusLeafID = nil
            DispatchQueue.main.async {
                _ = host.terminalView.acquireProgrammaticFocus()
            }
        }
    }

    func tearDown() {
        isTornDown = true
        metadataTask?.cancel()
        metadataTask = nil
        for task in leafLaunches.values { task.cancel() }
        leafLaunches.removeAll()
        leafPlaceholders.removeAll()
        for host in leafHosts.values {
            host.terminalView.delegate = nil
        }
        leafHosts.removeAll()
        restoreOverlayView?.removeFromSuperview()
        restoreOverlayView = nil
        splitHostContainer.subviews.forEach { $0.removeFromSuperview() }
    }

    private func showRestoreOverlay(session: TerminalSession, descriptor: TerminalRestoreDescriptor) {
        let overlay: TerminalRestoreOverlayView
        if let existing = restoreOverlayView {
            overlay = existing
        } else {
            let created = TerminalRestoreOverlayView()
            created.onResume = { [weak self] in
                guard let self else { return }
                self.onResumePendingSession?(self.tabID)
            }
            created.onOpenShell = { [weak self] in
                guard let self else { return }
                self.onOpenPendingShellOnly?(self.tabID)
            }
            created.translatesAutoresizingMaskIntoConstraints = false
            splitHostContainer.addSubview(created)
            NSLayoutConstraint.activate([
                created.topAnchor.constraint(equalTo: splitHostContainer.topAnchor),
                created.leadingAnchor.constraint(equalTo: splitHostContainer.leadingAnchor),
                created.trailingAnchor.constraint(equalTo: splitHostContainer.trailingAnchor),
                created.bottomAnchor.constraint(equalTo: splitHostContainer.bottomAnchor),
            ])
            restoreOverlayView = created
            overlay = created
        }
        overlay.isHidden = false
        overlay.configure(session: session, descriptor: descriptor)
    }

    private func hideRestoreOverlayIfNeeded() {
        guard let overlay = restoreOverlayView else { return }
        overlay.removeFromSuperview()
        restoreOverlayView = nil
    }

    private func ensureLeafHost(
        leafID: UUID,
        session: TerminalSession,
        workspaceID: UUID,
        snapshot: TerminalLeafSnapshot?,
        defaultDirectory: URL,
        initialCommand: String?,
        envVars: [String: String],
        restoreMode: SessionRestoreMode,
        preservePlaceholder: Bool,
        context: TerminalSurfaceContext
    ) {
        guard leafHosts[leafID] == nil, leafLaunches[leafID] == nil, !failedLeaves.contains(leafID) else { return }
        let initialDirectory = pendingWorkingDirectories.removeValue(forKey: leafID) ?? defaultDirectory
        leafSnapshots[leafID] = snapshot ?? TerminalLeafSnapshot(workingDirectoryPath: initialDirectory.path)
        showLeafMessage(leafID, text: "Подключение к терминалу…", canRetry: false)
        leafLaunches[leafID] = Task { [weak self] in
            guard let self else { return }
            defer { self.leafLaunches.removeValue(forKey: leafID) }
            do {
                let availability: PersistentTerminalAvailability
                if let reference = snapshot?.persistentReference {
                    availability = await self.persistentTerminals.availability(reference)
                } else {
                    availability = .missing
                }
                try Task.checkCancellation()
                let directoryExists = await Task.detached {
                    var directory: ObjCBool = false
                    return FileManager.default.fileExists(atPath: initialDirectory.path, isDirectory: &directory) && directory.boolValue
                }.value
                let launchDirectory = directoryExists ? initialDirectory : FileManager.default.homeDirectoryForCurrentUser
                var commandToStart = initialCommand
                let needsRestore = availability == .missing && (snapshot?.persistentReference != nil || session.pendingRestore != nil || preservePlaceholder)
                if needsRestore {
                    let descriptor = TerminalRestoreDescriptor(
                        agentKind: snapshot?.agentKind ?? (leafID == session.id ? session.pendingRestore?.agentKind : nil),
                        resumeSessionID: snapshot?.resumeSessionID ?? (leafID == session.id ? session.pendingRestore?.resumeSessionID : nil),
                        lastSummary: snapshot?.title,
                        savedWorkingDirectoryPath: initialDirectory.path, missingSavedDirectory: !directoryExists)
                    let automatic = session.pendingRestore != nil && restoreMode == .auto && !preservePlaceholder
                    guard let resumeAgent = self.approvedRestores[leafID] ?? (automatic ? true : nil) else {
                        self.showLeafRestore(leafID, session: session, descriptor: descriptor)
                        return
                    }
                    commandToStart = resumeAgent ? descriptor.resumeCommand ?? descriptor.agentLaunchFallbackCommand : nil
                }
                let (reference, attachment) = try await self.persistentTerminals.openLeaf(
                    leafID: leafID, sessionID: session.id, tabID: self.tabID, workspaceID: workspaceID,
                    directory: launchDirectory, initialCommand: commandToStart, environment: envVars,
                    reference: snapshot?.persistentReference,
                    replaceMissing: needsRestore,
                    agentKind: snapshot?.agentKind ?? session.detectedAgentKind ?? session.pendingRestore?.agentKind,
                    didReserve: { reference in
                        self.leafSnapshots[leafID]?.persistentReference = reference
                        if let value = self.leafSnapshots[leafID] { self.onLeafSnapshotChanged?(self.tabID, leafID, value) }
                    })
                guard !Task.isCancelled, self.renderedSplitRoot?.leafSessionIDs.contains(leafID) == true else { return }
                self.leafSnapshots[leafID]?.persistentReference = reference
                self.approvedRestores.removeValue(forKey: leafID)
                let script = "exec " + ([attachment.executableURL.path] + attachment.arguments)
                    .map(PluginActionService.shellQuote).joined(separator: " ")
                let command = "/bin/sh -c " + PluginActionService.shellQuote(script)
                self.installLeafHost(leafID: leafID, directory: launchDirectory, command: command,
                                     envVars: attachment.environment, context: context)
                self.leafPlaceholders.removeValue(forKey: leafID)?.removeFromSuperview()
                if let tree = self.renderedSplitRoot { self.rebuildSplitHierarchy(for: tree) }
                self.onLeafConnected?(self.tabID, leafID)
                self.startMetadataRefresh()
            } catch {
                guard !Task.isCancelled else { return }
                self.failedLeaves.insert(leafID)
                self.showLeafMessage(leafID, text: error.localizedDescription, canRetry: true)
                if let tree = self.renderedSplitRoot { self.rebuildSplitHierarchy(for: tree) }
            }
        }
    }

    private func showLeafRestore(_ leafID: UUID, session: TerminalSession, descriptor: TerminalRestoreDescriptor) {
        failedLeaves.insert(leafID)
        let overlay = TerminalRestoreOverlayView()
        overlay.configure(session: session, descriptor: descriptor)
        let restore: (Bool) -> Void = { [weak self] resumeAgent in
            guard let self, let snapshot = self.leafSnapshots[leafID] else { return }
            self.approvedRestores[leafID] = resumeAgent
            self.failedLeaves.remove(leafID)
            self.onLeafSnapshotChanged?(self.tabID, leafID, snapshot)
        }
        overlay.onResume = { restore(true) }
        overlay.onOpenShell = { restore(false) }
        leafPlaceholders.removeValue(forKey: leafID)?.removeFromSuperview()
        leafPlaceholders[leafID] = overlay
        if let tree = renderedSplitRoot { rebuildSplitHierarchy(for: tree) }
    }

    private func installLeafHost(leafID: UUID, directory: URL, command: String,
                                 envVars: [String: String], context: TerminalSurfaceContext) {
        let host = TerminalLeafHost(
            leafID: leafID,
            tabID: tabID,
            controller: controller,
            workingDirectory: directory,
            command: command,
            envVars: envVars,
            context: context
        )
        host.onTitleChanged = { [weak self] host, title in
            self?.handleTitleChanged(from: host, title: title)
        }
        host.onDirectoryChanged = { [weak self] host, url in
            self?.handleDirectoryChanged(from: host, url: url)
        }
        host.onBell = { [weak self] host in
            self?.handleBell(from: host)
        }
        host.onCommandFinished = { [weak self] host, exitCode, durationNanos in
            self?.onCommandFinished?(host.tabID, exitCode, durationNanos)
        }
        host.onProgressChanged = { [weak self] host, activity in
            self?.onProgressChanged?(host.tabID, activity)
        }
        host.onFocusChanged = { [weak self] host, focused in
            self?.handleFocusChanged(from: host, focused: focused)
        }
        host.onCloseRequested = { [weak self] host, processAlive in
            self?.handleClientClose(host, processAlive: processAlive)
        }
        host.onOpenFileLink = { [weak self] url, line, column in
            self?.onOpenFileLink?(url, line, column)
        }
        host.repositoryRoot = repositoryRoot

        leafHosts[leafID] = host
        host.terminalView.setSurfaceVisible(isActiveSurface)
    }

    private func showLeafMessage(_ leafID: UUID, text: String, canRetry: Bool) {
        let label = NSTextField(wrappingLabelWithString: text)
        label.textColor = .secondaryLabelColor
        label.alignment = .center
        let stack = NSStackView(views: [label])
        stack.orientation = .vertical
        stack.spacing = 12
        if canRetry {
            let retry = NSButton(title: "Повторить подключение", target: self, action: #selector(retryLeaf(_:)))
            retry.identifier = NSUserInterfaceItemIdentifier(leafID.uuidString)
            stack.addArrangedSubview(retry)
        }
        let container = NSView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualTo: container.widthAnchor, constant: -32),
        ])
        leafPlaceholders[leafID]?.removeFromSuperview()
        leafPlaceholders[leafID] = container
    }

    @objc private func retryLeaf(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue, let leafID = UUID(uuidString: raw),
              let snapshot = leafSnapshots[leafID] else { return }
        failedLeaves.remove(leafID)
        onLeafSnapshotChanged?(tabID, leafID, snapshot)
    }

    private func startMetadataRefresh() {
        guard metadataTask == nil else { return }
        let persistentTerminals = persistentTerminals
        metadataTask = Task { [weak self] in
            while !Task.isCancelled {
                guard self != nil else { return }
                if self?.isActiveSurface == true {
                    let references = self?.leafSnapshots.compactMapValues(\.persistentReference) ?? [:]
                    for (leafID, reference) in references {
                        guard let metadata = try? await persistentTerminals.metadata(reference),
                              let host = self?.leafHosts[leafID] else { continue }
                        self?.handleDirectoryChanged(from: host, url: URL(fileURLWithPath: metadata.workingDirectoryPath))
                    }
                }
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
    }

    private func handleClientClose(_ host: TerminalLeafHost, processAlive: Bool) {
        guard !isTornDown, !persistentTerminals.isClosing(tabID: tabID, leafID: host.leafID) else { return }
        if processAlive {
            onCloseLeaf?(tabID, host.leafID, true)
            return
        }
        guard let reference = leafSnapshots[host.leafID]?.persistentReference else { return }
        let persistentTerminals = persistentTerminals
        Task { [weak self, weak host] in
            let availability = await persistentTerminals.availability(reference)
            guard let self, let host, !self.isTornDown, self.leafHosts[host.leafID] === host,
                  !persistentTerminals.isClosing(tabID: self.tabID, leafID: host.leafID) else { return }
            if availability == .missing {
                self.onCloseLeaf?(self.tabID, host.leafID, false)
                return
            }
            host.terminalView.delegate = nil
            self.leafHosts.removeValue(forKey: host.leafID)
            self.failedLeaves.insert(host.leafID)
            self.showLeafMessage(host.leafID, text: "Подключение к терминалу прервано.", canRetry: true)
            if let tree = self.renderedSplitRoot { self.rebuildSplitHierarchy(for: tree) }
        }
    }

    private func rebuildSplitHierarchy(for splitRoot: TerminalSplitNode) {
        let existingResponderLeafID: UUID? = {
            guard let responder = window?.firstResponder as? HammertimeTerminalSurfaceView else { return nil }
            return leafHosts.values.first { $0.terminalView === responder }?.leafID
        }()

        splitHostContainer.subviews.forEach { $0.removeFromSuperview() }

        let rootView = buildSplitView(from: splitRoot)
        rootView.translatesAutoresizingMaskIntoConstraints = false
        splitHostContainer.addSubview(rootView)
        NSLayoutConstraint.activate([
            rootView.topAnchor.constraint(equalTo: splitHostContainer.topAnchor),
            rootView.leadingAnchor.constraint(equalTo: splitHostContainer.leadingAnchor),
            rootView.trailingAnchor.constraint(equalTo: splitHostContainer.trailingAnchor),
            rootView.bottomAnchor.constraint(equalTo: splitHostContainer.bottomAnchor),
        ])

        renderedSplitRoot = splitRoot

        if pendingFocusLeafID == nil,
           let restoreID = existingResponderLeafID,
           let host = leafHosts[restoreID] {
            DispatchQueue.main.async {
                _ = host.terminalView.acquireProgrammaticFocus()
            }
        }
    }

    var requestedPersistentReferences: [PersistentTerminalReference] {
        isActiveSurface ? leafSnapshots.values.compactMap(\.persistentReference) : []
    }

    #if DEBUG
    var attachmentDiagnostics: String {
        var ancestors: [String] = []
        var ancestor: NSView? = self
        while let view = ancestor {
            ancestors.append("\(type(of: view))=\(view.frame)")
            ancestor = view.superview
        }
        return "window=\(String(describing: window?.frame)) " + ancestors.joined(separator: " → ") + "\n" + leafSnapshots.keys.sorted { $0.uuidString < $1.uuidString }.map { id in
            let host = leafHosts[id]
            return "leaf=\(id) active=\(isActiveSurface) host=\(host != nil) frame=\(String(describing: host?.terminalView.frame)) parent=\(String(describing: host?.containerView.frame)) split=\(String(describing: host?.containerView.superview?.frame)) tab=\(frame) window=\(host?.terminalView.window != nil) surface=\(host?.terminalView.attachedSurface != nil) failed=\(failedLeaves.contains(id))"
        }.joined(separator: "\n")
    }
    #endif

    var hasUnprotectedTerminal: Bool {
        leafHosts.keys.contains { leafSnapshots[$0]?.persistentReference == nil }
    }

    private func buildSplitView(from node: TerminalSplitNode, path: [Bool] = []) -> NSView {
        switch node {
        case .leaf(let sessionID):
            return leafHosts[sessionID]?.containerView ?? leafPlaceholders[sessionID] ?? NSView()

        case .split(let axis, let ratio, let first, let second):
            let splitView = TerminalSplitView(axis: axis, initialRatio: ratio)
            splitView.addArrangedSubview(buildSplitView(from: first, path: path + [false]))
            splitView.addArrangedSubview(buildSplitView(from: second, path: path + [true]))
            splitView.onRatioChanged = { [weak self] ratio in
                guard let self, let root = self.renderedSplitRoot else { return }
                let updated = Self.updatingRatio(root, path: path[...], ratio: ratio)
                self.renderedSplitRoot = updated
                self.onSplitRootChanged?(self.tabID, updated)
            }
            return splitView
        }
    }

    private static func updatingRatio(_ node: TerminalSplitNode, path: ArraySlice<Bool>, ratio: Double) -> TerminalSplitNode {
        guard case .split(let axis, let oldRatio, let first, let second) = node else { return node }
        guard let next = path.first else { return .split(axis: axis, ratio: ratio, first: first, second: second) }
        return .split(axis: axis, ratio: oldRatio,
            first: next ? first : updatingRatio(first, path: path.dropFirst(), ratio: ratio),
            second: next ? updatingRatio(second, path: path.dropFirst(), ratio: ratio) : second)
    }

    private func handleTitleChanged(from host: TerminalLeafHost, title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        host.title = trimmed
        if leafSnapshots[host.leafID]?.title != trimmed {
            leafSnapshots[host.leafID]?.title = trimmed
            if let value = leafSnapshots[host.leafID] { onLeafSnapshotChanged?(tabID, host.leafID, value) }
        }
        let currentActive = activeLeafID
        if currentActive == nil || currentActive == host.leafID {
            onTitleChanged?(host.tabID, trimmed)
        }
    }

    private func handleDirectoryChanged(from host: TerminalLeafHost, url: URL) {
        host.workingDirectory = url
        if leafSnapshots[host.leafID]?.workingDirectoryPath != url.path {
            leafSnapshots[host.leafID]?.workingDirectoryPath = url.path
            if let value = leafSnapshots[host.leafID] { onLeafSnapshotChanged?(tabID, host.leafID, value) }
        }
        let currentActive = activeLeafID
        if currentActive == nil || currentActive == host.leafID {
            onDirectoryChanged?(host.tabID, url)
        }
    }

    private func handleBell(from host: TerminalLeafHost) {
        let isFocusedLeaf = (window?.firstResponder === host.terminalView) && isActiveSurface
        if !isFocusedLeaf {
            onBell?(host.tabID)
        }
    }

    private func handleFocusChanged(from host: TerminalLeafHost, focused: Bool) {
        guard focused else { return }
        activeLeafIDValue = host.leafID
        let leaves = renderedSplitRoot?.leafSessionIDs ?? []
        let isMultiPane = leaves.count > 1
        for leafID in leaves {
            leafHosts[leafID]?.containerView.updateFocusBorder(
                enabled: isMultiPane,
                focused: isMultiPane && leafID == host.leafID
            )
        }
        onLeafFocused?(host.tabID, host.leafID)
        if let title = host.title {
            onTitleChanged?(host.tabID, title)
        }
        onDirectoryChanged?(host.tabID, host.workingDirectory)
    }

}

@MainActor
private final class TerminalLeafHost:
    TerminalSurfaceTitleDelegate,
    TerminalSurfacePwdDelegate,
    TerminalSurfaceBellDelegate,
    TerminalSurfaceFocusDelegate,
    TerminalSurfaceCloseDelegate,
    TerminalSurfaceOpenURLDelegate,
    TerminalSurfaceCommandFinishedDelegate,
    TerminalSurfaceProgressReportDelegate,
    TerminalSurfaceLifecycleDelegate,
    TerminalSurfaceGridResizeDelegate
{
    let leafID: UUID
    let tabID: UUID
    var workingDirectory: URL
    var repositoryRoot: URL?
    var title: String?
    let containerView: TerminalPaneContainerView
    let terminalView: HammertimeTerminalSurfaceView

    var onTitleChanged: ((TerminalLeafHost, String) -> Void)?
    var onDirectoryChanged: ((TerminalLeafHost, URL) -> Void)?
    var onBell: ((TerminalLeafHost) -> Void)?
    var onCommandFinished: ((TerminalLeafHost, Int?, UInt64) -> Void)?
    var onProgressChanged: ((TerminalLeafHost, TerminalActivityState) -> Void)?
    var onFocusChanged: ((TerminalLeafHost, Bool) -> Void)?
    var onCloseRequested: ((TerminalLeafHost, Bool) -> Void)?
    var onOpenFileLink: ((URL, Int?, Int?) -> Void)?

    private var handledOpenURLInClick = false

    init(
        leafID: UUID,
        tabID: UUID,
        controller: TerminalController,
        workingDirectory: URL,
        command: String?,
        envVars: [String: String] = [:],
        context: TerminalSurfaceContext
    ) {
        self.leafID = leafID
        self.tabID = tabID
        self.workingDirectory = workingDirectory.standardizedFileURL

        let terminalView = HammertimeTerminalSurfaceView(frame: .zero)
        terminalView.translatesAutoresizingMaskIntoConstraints = false
        terminalView.controller = controller
        terminalView.configuration = TerminalSurfaceOptions(
            workingDirectory: workingDirectory.standardizedFileURL.path,
            envVars: envVars,
            command: command,
            waitAfterCommand: command == nil ? nil : false,
            context: context,
            resizeThrottleMilliseconds: 64
        )
        self.terminalView = terminalView
        self.containerView = TerminalPaneContainerView(terminalView: terminalView, controller: controller)
        terminalView.onPrepareCmdClick = { [weak self] in
            self?.handledOpenURLInClick = false
        }
        terminalView.consumeHandledOpenURL = { [weak self] in
            guard let self else { return false }
            let handled = self.handledOpenURLInClick
            self.handledOpenURLInClick = false
            return handled
        }
        terminalView.onDetectedFileLink = { [weak self] link in
            guard let self, let resolved = self.resolveExistingLink(link) else { return false }
            self.onOpenFileLink?(resolved, link.line, link.column)
            return true
        }
        terminalView.delegate = self
    }

    func terminalDidChangeTitle(_ title: String) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.onTitleChanged?(self, title)
        }
    }

    func terminalDidChangeWorkingDirectory(_ path: String) {
        let resolved: URL
        if path.hasPrefix("file://"), let parsed = URL(string: path), parsed.isFileURL {
            resolved = parsed.standardizedFileURL
        } else {
            resolved = URL(fileURLWithPath: path).standardizedFileURL
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.onDirectoryChanged?(self, resolved)
        }
    }

    func terminalDidRingBell() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.onBell?(self)
        }
    }

    func terminalDidFinishCommand(exitCode: Int?, durationNanos: UInt64) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.onCommandFinished?(self, exitCode, durationNanos)
        }
    }

    func terminalDidReportProgress(state: TerminalProgressState, percent: Int?) {
        let activity: TerminalActivityState
        switch state {
        case .set, .indeterminate:
            activity = .running
        case .remove, .error, .pause:
            activity = .idle
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.onProgressChanged?(self, activity)
        }
    }

    func terminalDidChangeFocus(_ focused: Bool) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.onFocusChanged?(self, focused)
        }
    }

    func terminalDidClose(processAlive: Bool) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.onCloseRequested?(self, processAlive)
        }
    }

    func terminalDidAttachSurface(_ surface: TerminalSurface) {
        terminalView.attachedSurface = surface
    }

    func terminalDidDetachSurface() {
        terminalView.attachedSurface = nil
    }

    func terminalDidResize(_ size: TerminalGridMetrics) {
        terminalView.gridMetrics = size
    }

    func terminalDidRequestOpenURL(_ url: String, kind _: TerminalOpenURLKind) {
        handledOpenURLInClick = true

        // Dispatch asynchronously to exit Ghostty's internal surface lock before
        // AppKit mutates tabs or calls ghostty_surface_set_occlusion (prevents re-entrant deadlock).
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if let parsed = TerminalLinkDetector.parseFileURL(url) {
                let fileURL = URL(fileURLWithPath: parsed.path).standardizedFileURL
                if FileManager.default.fileExists(atPath: fileURL.path) {
                    self.onOpenFileLink?(fileURL, parsed.line, parsed.column)
                    return
                }
            }

            if let link = TerminalLinkDetector.detectLinks(in: url).first,
               let resolved = self.resolveExistingLink(link) {
                self.onOpenFileLink?(resolved, link.line, link.column)
                return
            }

            if let webURL = URL(string: url),
               let scheme = webURL.scheme?.lowercased(),
               scheme == "http" || scheme == "https" {
                NSWorkspace.shared.open(webURL)
                return
            }

            let bareLink = TerminalFileLink(path: url, range: url.startIndex..<url.endIndex)
            if let resolved = self.resolveExistingLink(bareLink) {
                self.onOpenFileLink?(resolved, nil, nil)
            }
        }
    }

    private func resolveExistingLink(_ link: TerminalFileLink) -> URL? {
        let candidates = link.resolvedCandidates(
            workingDirectory: workingDirectory,
            repositoryRoot: repositoryRoot
        )
        return candidates.first {
            var isDir: ObjCBool = false
            return FileManager.default.fileExists(atPath: $0.path, isDirectory: &isDir) && !isDir.boolValue
        }
    }
}

@MainActor
final class HammertimeTerminalSurfaceView: AppTerminalView {
    var attachedSurface: TerminalSurface?
    var gridMetrics: TerminalGridMetrics?
    var onPrepareCmdClick: (() -> Void)?
    var consumeHandledOpenURL: (() -> Bool)?
    var onDetectedFileLink: ((TerminalFileLink) -> Bool)?
    private var suppressNextMouseUp = false

    override func mouseDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard mods == .command else {
            suppressNextMouseUp = false
            super.mouseDown(with: event)
            return
        }

        onPrepareCmdClick?()
        super.mouseDown(with: event)

        if consumeHandledOpenURL?() == true {
            releaseCmdClickState()
            return
        }

        if detectAndOpenPlainTextLink(with: event) {
            releaseCmdClickState()
        }
    }

    override func mouseUp(with event: NSEvent) {
        if suppressNextMouseUp {
            suppressNextMouseUp = false
            return
        }
        super.mouseUp(with: event)
    }

    private func detectAndOpenPlainTextLink(with event: NSEvent) -> Bool {
        guard let surface = attachedSurface else { return false }
        guard bounds.width > 1, bounds.height > 1 else { return false }

        let viewPoint = convert(event.locationInWindow, from: nil)
        let x = Double(viewPoint.x)
        let y = Double(bounds.height - viewPoint.y)

        surface.sendMousePos(x: x, y: y, modifiers: TerminalInputModifiers(from: event.modifierFlags))

        let row: UInt32
        let column: UInt32
        if let cell = surface.viewportCellAtCursor() {
            row = cell.row
            column = cell.column
        } else if let metrics = surface.gridMetrics() ?? gridMetrics,
                  metrics.columns > 0,
                  metrics.rows > 0 {
            let rawRow: Int
            let rawColumn: Int
            if metrics.cellWidthPixels > 0 && metrics.cellHeightPixels > 0 {
                let scale = Double(window?.backingScaleFactor ?? 1.0)
                let gridWidth = Double(metrics.columns) * Double(metrics.cellWidthPixels)
                let gridHeight = Double(metrics.rows) * Double(metrics.cellHeightPixels)
                let padX = max(0, (Double(metrics.widthPixels) - gridWidth) / 2.0)
                let padY = max(0, (Double(metrics.heightPixels) - gridHeight) / 2.0)
                rawColumn = Int((x * scale - padX) / Double(metrics.cellWidthPixels))
                rawRow = Int((y * scale - padY) / Double(metrics.cellHeightPixels))
            } else {
                rawColumn = Int((x / Double(bounds.width)) * Double(metrics.columns))
                rawRow = Int((y / Double(bounds.height)) * Double(metrics.rows))
            }
            row = UInt32(max(0, min(Int(metrics.rows) - 1, rawRow)))
            column = UInt32(max(0, min(Int(metrics.columns) - 1, rawColumn)))
        } else {
            return false
        }

        guard var line = surface.readViewportRow(row), !line.isEmpty else { return false }
        while line.last?.isNewline == true {
            line.removeLast()
        }
        guard !line.isEmpty else { return false }

        if let link = TerminalLinkDetector.detectLink(in: line, aroundColumn: Int(column))
            ?? TerminalLinkDetector.detectBarePath(in: line, atColumn: Int(column)) {
            return onDetectedFileLink?(link) ?? false
        }
        return false
    }

    private func releaseCmdClickState() {
        suppressNextMouseUp = true
        guard let surface = attachedSurface else { return }
        _ = surface.sendMouseButton(
            state: .init(rawValue: 0),
            button: .init(rawValue: 1),
            modifiers: []
        )
        surface.sendMousePos(x: -1, y: -1, modifiers: [])
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown {
            let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
            let lowerKey = event.charactersIgnoringModifiers?.lowercased() ?? ""
            if mods == .command && (lowerKey == "q" || event.keyCode == 12) {
                NSApp.terminate(nil)
                return true
            }
        }
        if shouldYieldToMainMenu(event) {
            return false
        }
        return super.performKeyEquivalent(with: event)
    }

    private func shouldYieldToMainMenu(_ event: NSEvent) -> Bool {
        TerminalShortcutYieldRegistry.shared.shouldYieldToMainMenu(event)
    }
}

@MainActor
private final class TerminalPaneContainerView: NSView {
    private let controller: TerminalController
    private var focusEnabled = false
    private var isFocused = false

    init(terminalView: NSView, controller: TerminalController) {
        self.controller = controller
        super.init(frame: .zero)
        wantsLayer = true
        applyAppearance()

        addSubview(terminalView)
        NSLayoutConstraint.activate([
            terminalView.topAnchor.constraint(equalTo: topAnchor, constant: 1),
            terminalView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 1),
            terminalView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -1),
            terminalView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    func updateFocusBorder(enabled: Bool, focused: Bool) {
        guard focusEnabled != enabled || isFocused != focused else { return }
        focusEnabled = enabled
        isFocused = focused
        applyAppearance()
    }

    private func applyAppearance() {
        layer?.backgroundColor = Self.nsColor(from: controller.backgroundColor).resolvedCGColor(in: self)
        guard focusEnabled else {
            layer?.borderWidth = 0
            layer?.borderColor = nil
            return
        }
        layer?.borderWidth = 1
        let border = isFocused ? HTColors.focusBorder : HTColors.hairline
        layer?.borderColor = border.resolvedCGColor(in: self)
    }

    private static func nsColor(from color: TerminalColor) -> NSColor {
        NSColor(
            srgbRed: CGFloat(color.red) / 255.0,
            green: CGFloat(color.green) / 255.0,
            blue: CGFloat(color.blue) / 255.0,
            alpha: 1
        )
    }
}

extension TerminalPaneContainerView: HTThemeRefreshable {
    func refreshTheme() {
        applyAppearance()
    }
}

@MainActor
private final class TerminalSplitView: HTSplitView {
    var onRatioChanged: ((Double) -> Void)?
    private var initialRatio: CGFloat
    private var didApplyInitialRatio = false
    private var lastLayoutSize: NSSize = .zero

    init(axis: TerminalSplitAxis, initialRatio: Double) {
        self.initialRatio = CGFloat(min(max(initialRatio, 0.1), 0.9))
        super.init(frame: .zero)
        isVertical = (axis == .vertical)
        dividerStyle = .thin
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        guard arrangedSubviews.count == 2, bounds.width > 40, bounds.height > 40,
              !didApplyInitialRatio || lastLayoutSize != bounds.size else { return }
        let total = isVertical ? bounds.width : bounds.height
        didApplyInitialRatio = true
        lastLayoutSize = bounds.size
        // Async leaf creation can first lay out a nested split at only a few
        // points high. Recompute both dimensions once its container expands.
        adjustSubviews()
        setPosition((total - dividerThickness) * initialRatio, ofDividerAt: 0)
    }

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        guard didApplyInitialRatio, let first = arrangedSubviews.first else { return }
        let total = isVertical ? bounds.width : bounds.height
        guard total > 0 else { return }
        let position = isVertical ? first.frame.maxX : first.frame.maxY
        initialRatio = min(max(position / max(1, total - dividerThickness), 0.1), 0.9)
        onRatioChanged?(Double(initialRatio))
    }
}

@MainActor
private final class TerminalRestoreOverlayView: NSView, HTThemeRefreshable {
    var onResume: (() -> Void)?
    var onOpenShell: (() -> Void)?

    private let card = HTIslandView(surfaceStep: .islandElevated, cornerRadius: HTDesignTokens.Radius.island, showsBorder: true)
    private let stack = NSStackView()
    private let badgesRow = NSStackView()
    private let agentBadge = NSTextField(labelWithString: "")
    private let isolationChip = HTIsolationChipView(mode: .local)
    private let titleLabel = NSTextField(labelWithString: "")
    private let summaryLabel = NSTextField(wrappingLabelWithString: "")
    private let pathLabel = NSTextField(labelWithString: "")
    private let warningLabel = NSTextField(wrappingLabelWithString: "")
    private let commandCard = NSView()
    private let commandLabel = NSTextField(labelWithString: "")
    private let buttonsRow = NSStackView()
    private let resumeButton = HTActionButton(
        title: "Продолжить сессию",
        role: .accent,
        symbolName: "play.fill",
        iconSize: 11,
        cornerRadius: 7,
        horizontalPadding: 12,
        verticalPadding: 5
    )
    private let shellButton = HTPillButton(
        title: "Открыть shell",
        symbolName: "terminal",
        lucideName: "terminal",
        iconSize: 12,
        symbolPointSize: 11.5,
        fontSize: 12,
        cornerRadius: 7,
        horizontalPadding: 11,
        verticalPadding: 5
    )

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setupUI()
        refreshTheme()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupUI() {
        addSubview(card)

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)

        badgesRow.orientation = .horizontal
        badgesRow.alignment = .centerY
        badgesRow.spacing = 6
        badgesRow.translatesAutoresizingMaskIntoConstraints = false

        agentBadge.font = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
        agentBadge.wantsLayer = true
        agentBadge.layer?.cornerRadius = 5
        agentBadge.layer?.cornerCurve = .continuous
        agentBadge.translatesAutoresizingMaskIntoConstraints = false

        badgesRow.addArrangedSubview(agentBadge)
        badgesRow.addArrangedSubview(isolationChip)

        titleLabel.font = NSFont.systemFont(ofSize: 15, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        summaryLabel.font = HTTypography.caption
        summaryLabel.maximumNumberOfLines = 2
        summaryLabel.lineBreakMode = .byTruncatingTail
        summaryLabel.translatesAutoresizingMaskIntoConstraints = false

        pathLabel.font = HTTypography.monoCaption
        pathLabel.lineBreakMode = .byTruncatingMiddle
        pathLabel.translatesAutoresizingMaskIntoConstraints = false

        warningLabel.font = HTTypography.caption
        warningLabel.maximumNumberOfLines = 2
        warningLabel.translatesAutoresizingMaskIntoConstraints = false

        commandCard.wantsLayer = true
        commandCard.layer?.cornerRadius = 6
        commandCard.layer?.cornerCurve = .continuous
        commandCard.layer?.borderWidth = 1
        commandCard.translatesAutoresizingMaskIntoConstraints = false

        commandLabel.font = HTTypography.monoCaption
        commandLabel.lineBreakMode = .byTruncatingMiddle
        commandLabel.isSelectable = true
        commandLabel.translatesAutoresizingMaskIntoConstraints = false
        commandCard.addSubview(commandLabel)

        resumeButton.target = self
        resumeButton.action = #selector(resumeTapped)

        shellButton.target = self
        shellButton.action = #selector(shellTapped)

        buttonsRow.orientation = .horizontal
        buttonsRow.alignment = .centerY
        buttonsRow.spacing = 8
        buttonsRow.translatesAutoresizingMaskIntoConstraints = false
        buttonsRow.addArrangedSubview(resumeButton)
        buttonsRow.addArrangedSubview(shellButton)

        stack.addArrangedSubview(badgesRow)
        stack.addArrangedSubview(titleLabel)
        stack.addArrangedSubview(summaryLabel)
        stack.addArrangedSubview(pathLabel)
        stack.addArrangedSubview(warningLabel)
        stack.addArrangedSubview(commandCard)
        stack.addArrangedSubview(buttonsRow)

        NSLayoutConstraint.activate([
            card.centerXAnchor.constraint(equalTo: centerXAnchor),
            card.centerYAnchor.constraint(equalTo: centerYAnchor),
            card.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 20),
            card.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -20),
            card.widthAnchor.constraint(lessThanOrEqualToConstant: 440),

            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 18),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -18),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -18),

            titleLabel.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor),
            summaryLabel.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor),
            pathLabel.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor),
            warningLabel.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor),
            commandCard.widthAnchor.constraint(equalTo: stack.widthAnchor),

            commandLabel.topAnchor.constraint(equalTo: commandCard.topAnchor, constant: 6),
            commandLabel.bottomAnchor.constraint(equalTo: commandCard.bottomAnchor, constant: -6),
            commandLabel.leadingAnchor.constraint(equalTo: commandCard.leadingAnchor, constant: 8),
            commandLabel.trailingAnchor.constraint(equalTo: commandCard.trailingAnchor, constant: -8),
        ])
    }

    func configure(session: TerminalSession, descriptor: TerminalRestoreDescriptor) {
        let displayTitle = session.manualTitle ?? session.title
        titleLabel.stringValue = displayTitle

        if let agent = descriptor.agentKind, agent.supportsResume {
            agentBadge.stringValue = " \(agent.displayName) "
        } else {
            agentBadge.stringValue = " Shell "
        }

        switch session.isolationMode {
        case .worktree(let meta):
            isolationChip.mode = .worktree
            isolationChip.customText = "WT · \(meta.branch)"
        case .local:
            isolationChip.mode = .local
            isolationChip.customText = "Local"
        }

        if let summary = descriptor.lastSummary?.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty {
            summaryLabel.stringValue = summary
            summaryLabel.isHidden = false
        } else {
            summaryLabel.isHidden = true
        }

        let homePath = FileManager.default.homeDirectoryForCurrentUser.path
        let rawPath = session.workingDirectory.path
        let prettyPath = rawPath.hasPrefix(homePath) ? "~" + rawPath.dropFirst(homePath.count) : rawPath
        pathLabel.stringValue = prettyPath
        pathLabel.toolTip = rawPath

        if descriptor.missingSavedDirectory {
            warningLabel.stringValue = "Сохранённая папка или worktree не найдена — запуск в корне воркспейса"
            warningLabel.isHidden = false
        } else {
            warningLabel.isHidden = true
        }

        if let cmd = descriptor.resumeCommand {
            commandLabel.stringValue = cmd
            commandCard.isHidden = false
            resumeButton.title = "Продолжить сессию"
            resumeButton.isHidden = false
            shellButton.isHidden = false
        } else if let fallback = descriptor.agentLaunchFallbackCommand, let agent = descriptor.agentKind {
            commandLabel.stringValue = fallback
            commandCard.isHidden = false
            resumeButton.title = "Запустить \(agent.shortTag)"
            resumeButton.isHidden = false
            shellButton.isHidden = false
        } else {
            commandCard.isHidden = true
            resumeButton.isHidden = true
            shellButton.isHidden = false
        }

        refreshTheme()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshTheme()
    }

    func refreshTheme() {
        layer?.backgroundColor = HTColors.terminalWell.resolvedCGColor(in: self)
        card.refreshTheme()
        agentBadge.textColor = HTColors.accent
        agentBadge.layer?.backgroundColor = HTColors.accent.withAlphaComponent(0.15).resolvedCGColor(in: agentBadge)
        isolationChip.refreshTheme()
        titleLabel.textColor = HTColors.textPrimary
        summaryLabel.textColor = HTColors.textSecondary
        pathLabel.textColor = HTColors.textTertiary
        warningLabel.textColor = HTColors.signalAttention
        commandCard.layer?.backgroundColor = HTColors.terminalWell.resolvedCGColor(in: commandCard)
        commandCard.layer?.borderColor = HTColors.hairline.resolvedCGColor(in: commandCard)
        commandLabel.textColor = HTColors.textPrimary
        resumeButton.refreshTheme()
        shellButton.refreshTheme()
    }

    @objc private func resumeTapped() {
        onResume?()
    }

    @objc private func shellTapped() {
        onOpenShell?()
    }
}
