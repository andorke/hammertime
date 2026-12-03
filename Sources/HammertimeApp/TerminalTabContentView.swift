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

    let tabID: UUID

    private let controller: TerminalController
    private var leafHosts: [UUID: TerminalLeafHost] = [:]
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
        controller: TerminalController = TerminalControllerPool.shared.controller
    ) {
        self.tabID = tabID
        self.controller = controller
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
        repositoryRoot: URL?,
        isActive: Bool,
        envVars: [String: String] = [:],
        isGitRepository: Bool = false
    ) {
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

        if let pendingRestore = session.pendingRestore {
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

        for leafID in leaves {
            let launchCommand: String? = (leafID == session.id) ? session.initialCommand : nil
            let host = ensureLeafHost(
                leafID: leafID,
                defaultDirectory: session.workingDirectory,
                initialCommand: launchCommand,
                envVars: envVars,
                context: isMultiPane ? .split : .window
            )
            host.repositoryRoot = self.repositoryRoot
        }

        if activeLeafIDValue.map({ !leaves.contains($0) }) ?? true {
            activeLeafIDValue = leaves.first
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
        defaultDirectory: URL,
        initialCommand: String?,
        envVars: [String: String],
        context: TerminalSurfaceContext
    ) -> TerminalLeafHost {
        if let existing = leafHosts[leafID] {
            return existing
        }

        let initialDirectory = pendingWorkingDirectories.removeValue(forKey: leafID) ?? defaultDirectory
        let resolvedCommand = initialCommand.flatMap { Self.loginShellCommand(for: $0) }
        let host = TerminalLeafHost(
            leafID: leafID,
            tabID: tabID,
            controller: controller,
            workingDirectory: initialDirectory,
            command: resolvedCommand,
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
            self?.onCloseLeaf?(host.tabID, host.leafID, processAlive)
        }
        host.onOpenFileLink = { [weak self] url, line, column in
            self?.onOpenFileLink?(url, line, column)
        }
        host.repositoryRoot = repositoryRoot

        leafHosts[leafID] = host
        return host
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

    private func buildSplitView(from node: TerminalSplitNode) -> NSView {
        switch node {
        case .leaf(let sessionID):
            return leafHosts[sessionID]?.containerView ?? NSView()

        case .split(let axis, let ratio, let first, let second):
            let splitView = TerminalSplitView(axis: axis, initialRatio: ratio)
            splitView.addArrangedSubview(buildSplitView(from: first))
            splitView.addArrangedSubview(buildSplitView(from: second))
            return splitView
        }
    }

    private func handleTitleChanged(from host: TerminalLeafHost, title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        host.title = trimmed
        let currentActive = activeLeafID
        if currentActive == nil || currentActive == host.leafID {
            onTitleChanged?(host.tabID, trimmed)
        }
    }

    private func handleDirectoryChanged(from host: TerminalLeafHost, url: URL) {
        host.workingDirectory = url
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

    private static func loginShellCommand(for rawCommand: String) -> String? {
        let trimmed = rawCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let script = "\(trimmed); exec zsh -il"
        let escaped = script.replacingOccurrences(of: "'", with: "'\\''")
        return "/bin/zsh -ilc '\(escaped)'"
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
    private let initialRatio: CGFloat
    private var didApplyInitialRatio = false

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
        guard !didApplyInitialRatio, arrangedSubviews.count == 2 else { return }
        let total = isVertical ? bounds.width : bounds.height
        guard total > 40 else { return }
        didApplyInitialRatio = true
        setPosition(total * initialRatio, ofDividerAt: 0)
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
