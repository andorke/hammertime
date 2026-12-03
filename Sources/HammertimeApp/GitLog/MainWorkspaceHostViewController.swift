import AppKit
import HammertimeCore

enum GitLogDockMode: String, Equatable {
    case collapsed
    case docked
    case maximized
}

@MainActor
final class MainWorkspaceHostViewController: NSViewController, HTThemeRefreshable {
    var onDockModeChanged: ((GitLogDockMode) -> Void)?
    var onRightStageVisibilityChanged: ((Bool) -> Void)?

    private let primaryController: NSViewController
    let gitLogController: GitLogDockViewController

    private var rightStageController: NSViewController?
    private let topSplitViewController = NSSplitViewController()
    private let verticalSplitViewController = NSSplitViewController()

    private lazy var primarySplitItem: NSSplitViewItem = {
        let item = NSSplitViewItem(viewController: primaryController)
        item.canCollapse = false
        item.minimumThickness = 280
        item.holdingPriority = NSLayoutConstraint.Priority(230)
        return item
    }()

    private var rightStageSplitItem: NSSplitViewItem?

    private lazy var topStageSplitItem: NSSplitViewItem = {
        let item = NSSplitViewItem(viewController: topSplitViewController)
        item.canCollapse = true
        item.minimumThickness = 140
        item.holdingPriority = NSLayoutConstraint.Priority(240)
        return item
    }()

    private lazy var gitLogIslandController: GitLogIslandWrapperController = {
        GitLogIslandWrapperController(child: gitLogController)
    }()

    private lazy var gitLogSplitItem: NSSplitViewItem = {
        let item = NSSplitViewItem(viewController: gitLogIslandController)
        item.canCollapse = true
        item.minimumThickness = 200
        item.holdingPriority = NSLayoutConstraint.Priority(250)
        item.isCollapsed = true
        return item
    }()

    private let dockStripView = GitLogDockStripView()
    private(set) var dockMode: GitLogDockMode = .collapsed
    private var lastDockedHeight: CGFloat = 340
    private var isRightStageVisible = false
    private var lastRightStageWidth: CGFloat = 460
    private var isRightStageWide = false

    init(
        primaryController: NSViewController,
        gitLogController: GitLogDockViewController
    ) {
        self.primaryController = primaryController
        self.gitLogController = gitLogController
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 1080, height: 800))
        root.wantsLayer = true
        view = root

        let topSplit = HTSplitView()
        topSplit.isVertical = true
        topSplit.dividerStyle = .thin
        topSplitViewController.splitView = topSplit
        // Primary stage is ALWAYS index 0 (left), Right Stage is ALWAYS index 1 (right).
        if !topSplitViewController.splitViewItems.contains(primarySplitItem) {
            topSplitViewController.insertSplitViewItem(primarySplitItem, at: 0)
        }
        if let rightStageSplitItem, !topSplitViewController.splitViewItems.contains(rightStageSplitItem) {
            topSplitViewController.addSplitViewItem(rightStageSplitItem)
        }

        let verticalSplit = HTSplitView()
        verticalSplit.isVertical = false
        verticalSplit.dividerStyle = .thin
        verticalSplitViewController.splitView = verticalSplit
        verticalSplitViewController.addSplitViewItem(topStageSplitItem)
        verticalSplitViewController.addSplitViewItem(gitLogSplitItem)

        addChild(verticalSplitViewController)
        let vSplitView = verticalSplitViewController.view
        vSplitView.translatesAutoresizingMaskIntoConstraints = false
        dockStripView.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(vSplitView)
        view.addSubview(dockStripView)

        NSLayoutConstraint.activate([
            vSplitView.topAnchor.constraint(equalTo: view.topAnchor),
            vSplitView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            vSplitView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            vSplitView.bottomAnchor.constraint(equalTo: dockStripView.topAnchor),

            dockStripView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            dockStripView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            dockStripView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            dockStripView.heightAnchor.constraint(equalToConstant: 28),
        ])

        dockStripView.onToggleDock = { [weak self] in
            self?.toggleGitLogDock()
        }
        dockStripView.onToggleMaximize = { [weak self] in
            self?.toggleGitLogMaximize()
        }
        gitLogController.onToggleMaximize = { [weak self] in
            self?.toggleGitLogMaximize()
        }
        gitLogController.onCollapse = { [weak self] in
            self?.setDockMode(.collapsed)
        }
        gitLogController.onSummaryChanged = { [weak self] summary in
            guard let self else { return }
            self.dockStripView.update(summary: summary, mode: self.dockMode)
        }

        refreshTheme()
    }

    // MARK: - Git Log Dock Modes

    func toggleGitLogDock() {
        switch dockMode {
        case .collapsed:
            setDockMode(.docked)
        case .docked, .maximized:
            setDockMode(.collapsed)
        }
    }

    func toggleGitLogMaximize() {
        switch dockMode {
        case .maximized:
            setDockMode(.docked)
        case .collapsed, .docked:
            setDockMode(.maximized)
        }
    }

    func setDockMode(_ newMode: GitLogDockMode) {
        if dockMode == .docked {
            let currentDockH = gitLogController.view.bounds.height
            if currentDockH >= 200 {
                lastDockedHeight = currentDockH
            }
        }

        dockMode = newMode
        switch newMode {
        case .collapsed:
            topStageSplitItem.isCollapsed = false
            gitLogSplitItem.isCollapsed = true
        case .docked:
            topStageSplitItem.isCollapsed = false
            gitLogSplitItem.isCollapsed = false
            applyDockedSplitHeight()
        case .maximized:
            gitLogSplitItem.isCollapsed = false
            topStageSplitItem.isCollapsed = true
        }

        let isVisible = newMode != .collapsed
        gitLogController.setDockVisible(isVisible, isMaximized: newMode == .maximized)
        dockStripView.updateMode(newMode)
        onDockModeChanged?(newMode)
    }

    private func applyDockedSplitHeight() {
        if applyDockedSplitHeightNow() {
            return
        }
        DispatchQueue.main.async { [weak self] in
            _ = self?.applyDockedSplitHeightNow()
        }
    }

    @discardableResult
    private func applyDockedSplitHeightNow() -> Bool {
        guard dockMode == .docked else { return true }
        let split = verticalSplitViewController.splitView
        split.layoutSubtreeIfNeeded()
        let totalH = split.bounds.height
        guard totalH > 360 else { return false }
        let desiredDockH = min(max(240, lastDockedHeight), totalH * 0.6)
        split.setPosition(totalH - desiredDockH, ofDividerAt: 0)
        return true
    }

    // MARK: - Right Stage Panel Slot (Extension Point for Change 4)

    func attachRightStageController(_ controller: NSViewController) {
        guard rightStageController == nil else { return }
        rightStageController = controller
        let item = NSSplitViewItem(viewController: controller)
        item.canCollapse = true
        item.minimumThickness = 320
        item.holdingPriority = NSLayoutConstraint.Priority(260)
        item.isCollapsed = true
        rightStageSplitItem = item
        // Only append immediately if loadView() already installed primarySplitItem at index 0;
        // otherwise loadView() installs [primarySplitItem, rightStageSplitItem] in exact L->R order.
        if isViewLoaded {
            if !topSplitViewController.splitViewItems.contains(primarySplitItem) {
                topSplitViewController.insertSplitViewItem(primarySplitItem, at: 0)
            }
            topSplitViewController.addSplitViewItem(item)
        }
    }

    func setRightStageVisible(_ visible: Bool, wide: Bool? = nil) {
        guard let item = rightStageSplitItem else { return }
        if isRightStageVisible, !visible, let currentW = rightStageController?.view.bounds.width, currentW >= 320 {
            lastRightStageWidth = currentW
        }
        isRightStageVisible = visible
        if let wide { isRightStageWide = wide }
        if visible && dockMode == .maximized {
            setDockMode(.docked)
        }
        item.isCollapsed = !visible
        if visible {
            applyRightStageWidth()
        }
        onRightStageVisibilityChanged?(visible)
    }

    func toggleRightStage() {
        setRightStageVisible(!isRightStageVisible)
    }

    func toggleRightStageWide() {
        isRightStageWide.toggle()
        if isRightStageVisible {
            applyRightStageWidth()
        }
    }

    var isRightStageOpen: Bool { isRightStageVisible }
    var isRightStageWideMode: Bool { isRightStageWide }

    private func applyRightStageWidth() {
        if applyRightStageWidthNow() {
            return
        }
        DispatchQueue.main.async { [weak self] in
            _ = self?.applyRightStageWidthNow()
        }
    }

    @discardableResult
    private func applyRightStageWidthNow() -> Bool {
        guard isRightStageVisible else { return true }
        let split = topSplitViewController.splitView
        split.layoutSubtreeIfNeeded()
        let totalW = split.bounds.width
        guard totalW > 420 else { return false }
        let dividerW = split.dividerThickness
        let maxStageW = max(320, totalW - 280 - dividerW)
        let desiredRaw = isRightStageWide
            ? max(520, totalW * 0.56)
            : min(max(360, lastRightStageWidth), totalW * 0.44)
        let desired = min(desiredRaw, maxStageW)
        let dividerX = max(280, totalW - desired - dividerW)
        split.setPosition(dividerX, ofDividerAt: 0)
        return true
    }

    func refreshTheme() {
        view.layer?.backgroundColor = HTColors.canvasFrame.resolvedCGColor(in: view)
        dockStripView.refreshTheme()
        gitLogIslandController.refreshTheme()
        gitLogController.refreshTheme()
        (primaryController as? HTThemeRefreshable)?.refreshTheme()
        (rightStageController as? HTThemeRefreshable)?.refreshTheme()
    }
}

@MainActor
private final class GitLogIslandWrapperController: NSViewController, HTThemeRefreshable {
    private let childController: NSViewController
    private let island = HTIslandView(surfaceStep: .islandSurface, cornerRadius: HTDesignTokens.Radius.island, showsBorder: true)

    init(child: NSViewController) {
        self.childController = child
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        let root = NSView(frame: .zero)
        root.wantsLayer = true
        view = root

        addChild(childController)
        let childView = childController.view
        childView.translatesAutoresizingMaskIntoConstraints = false
        island.addSubview(childView)
        view.addSubview(island)

        NSLayoutConstraint.activate([
            island.topAnchor.constraint(equalTo: view.topAnchor, constant: 4),
            island.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            island.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            island.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -4),

            childView.topAnchor.constraint(equalTo: island.topAnchor),
            childView.leadingAnchor.constraint(equalTo: island.leadingAnchor),
            childView.trailingAnchor.constraint(equalTo: island.trailingAnchor),
            childView.bottomAnchor.constraint(equalTo: island.bottomAnchor),
        ])
        refreshTheme()
    }

    func refreshTheme() {
        view.layer?.backgroundColor = HTColors.canvasFrame.resolvedCGColor(in: view)
        island.refreshTheme()
    }
}

// MARK: - Always-Visible 28pt Bottom Git Log Dock Strip

@MainActor
private final class GitLogDockStripView: NSView, HTThemeRefreshable {
    var onToggleDock: (() -> Void)?
    var onToggleMaximize: (() -> Void)?

    private let topDivider = HTHairlineView()
    private let toggleButton = HTHoverButton(
        symbolName: "arrow.triangle.branch",
        title: "Git Log",
        cornerRadius: 5,
        toolTip: "Toggle Git Log Tree (⌘⇧9)"
    )
    private let branchBadgeLabel = NSTextField(labelWithString: "")
    private let metaLabel = NSTextField(labelWithString: "")
    private let filterBadgeLabel = NSTextField(labelWithString: "")
    private let shortcutLabel = NSTextField(labelWithString: "⌘⇧9")
    private let maximizeButton = HTHoverButton(
        symbolName: "arrow.up.left.and.arrow.down.right",
        toolTip: "Maximize / Restore Git Log"
    )

    private var summary = GitLogDockSummary()
    private var mode: GitLogDockMode = .collapsed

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
        topDivider.translatesAutoresizingMaskIntoConstraints = false
        toggleButton.font = HTTypography.bodyMedium
        toggleButton.target = self
        toggleButton.action = #selector(toggleTapped)

        branchBadgeLabel.translatesAutoresizingMaskIntoConstraints = false
        branchBadgeLabel.font = HTTypography.badge
        branchBadgeLabel.wantsLayer = true
        branchBadgeLabel.layer?.cornerRadius = 4
        branchBadgeLabel.isHidden = true

        metaLabel.translatesAutoresizingMaskIntoConstraints = false
        metaLabel.font = HTTypography.caption

        filterBadgeLabel.translatesAutoresizingMaskIntoConstraints = false
        filterBadgeLabel.font = HTTypography.badge
        filterBadgeLabel.isHidden = true

        shortcutLabel.translatesAutoresizingMaskIntoConstraints = false
        shortcutLabel.font = HTTypography.caption

        maximizeButton.target = self
        maximizeButton.action = #selector(maximizeTapped)
        maximizeButton.isHidden = true

        addSubview(topDivider)
        addSubview(toggleButton)
        addSubview(branchBadgeLabel)
        addSubview(metaLabel)
        addSubview(filterBadgeLabel)
        addSubview(shortcutLabel)
        addSubview(maximizeButton)

        NSLayoutConstraint.activate([
            topDivider.topAnchor.constraint(equalTo: topAnchor),
            topDivider.leadingAnchor.constraint(equalTo: leadingAnchor),
            topDivider.trailingAnchor.constraint(equalTo: trailingAnchor),
            topDivider.heightAnchor.constraint(equalToConstant: 1),

            toggleButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            toggleButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            toggleButton.heightAnchor.constraint(equalToConstant: 20),

            branchBadgeLabel.leadingAnchor.constraint(equalTo: toggleButton.trailingAnchor, constant: 8),
            branchBadgeLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            metaLabel.leadingAnchor.constraint(equalTo: branchBadgeLabel.trailingAnchor, constant: 8),
            metaLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            filterBadgeLabel.leadingAnchor.constraint(equalTo: metaLabel.trailingAnchor, constant: 8),
            filterBadgeLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            maximizeButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            maximizeButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            maximizeButton.widthAnchor.constraint(equalToConstant: 20),
            maximizeButton.heightAnchor.constraint(equalToConstant: 20),

            shortcutLabel.trailingAnchor.constraint(equalTo: maximizeButton.leadingAnchor, constant: -8),
            shortcutLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    func update(summary: GitLogDockSummary, mode: GitLogDockMode) {
        self.summary = summary
        self.mode = mode
        render()
    }

    func updateMode(_ mode: GitLogDockMode) {
        self.mode = mode
        render()
    }

    private func render() {
        toggleButton.isActiveState = (mode != .collapsed)
        maximizeButton.isHidden = (mode == .collapsed)
        maximizeButton.isActiveState = (mode == .maximized)

        if !summary.isGitRepository {
            branchBadgeLabel.isHidden = true
            metaLabel.stringValue = "No Git repository"
            filterBadgeLabel.isHidden = true
            return
        }

        if !summary.branchName.isEmpty {
            branchBadgeLabel.stringValue = "  \(summary.branchName)  "
            branchBadgeLabel.isHidden = false
        } else {
            branchBadgeLabel.isHidden = true
        }

        var parts: [String] = []
        if summary.isLoading {
            parts.append("Loading…")
        } else if summary.commitCount > 0 {
            parts.append("\(summary.commitCount) commits")
        }
        if summary.worktreeCount > 0 {
            parts.append("WT ×\(summary.worktreeCount)")
        }
        if summary.activeWipCount > 0 {
            parts.append("WIP ×\(summary.activeWipCount)")
        }
        metaLabel.stringValue = parts.joined(separator: " · ")

        if summary.activeFilterCount > 0 {
            filterBadgeLabel.stringValue = "Filtered (\(summary.activeFilterCount))"
            filterBadgeLabel.isHidden = false
        } else {
            filterBadgeLabel.isHidden = true
        }
    }

    @objc private func toggleTapped() {
        onToggleDock?()
    }

    @objc private func maximizeTapped() {
        onToggleMaximize?()
    }

    func refreshTheme() {
        layer?.backgroundColor = HTColors.tabBarBackground.resolvedCGColor(in: self)
        branchBadgeLabel.textColor = HTColors.accent
        branchBadgeLabel.layer?.backgroundColor = HTColors.accent.withAlphaComponent(0.14).resolvedCGColor(in: branchBadgeLabel)
        metaLabel.textColor = HTColors.textSecondary
        filterBadgeLabel.textColor = HTColors.accent
        shortcutLabel.textColor = HTColors.textTertiary
    }
}
