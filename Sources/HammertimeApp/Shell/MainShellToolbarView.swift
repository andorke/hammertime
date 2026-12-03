import AppKit
import HammertimeCore

@MainActor
final class MainShellToolbarView: NSView, HTThemeRefreshable {
    var onSelectStageMode: ((MainStageLayoutMode) -> Void)?
    var onRestoreAllPendingTerminals: (() -> Void)?
    var onJumpAttention: (() -> Void)?
    var onOpenSessionRadar: (() -> Void)?
    var onToggleGitLog: (() -> Void)?
    var onToggleStagePanel: (() -> Void)?
    var onDropIntoStage: ((StageDropItem) -> Void)?
    var onOpenCommandPalette: (() -> Void)?
    var onOpenProjectMenu: ((NSView) -> Void)?
    var onBifrostTapped: (() -> Void)?

    private let leftStack = NSStackView()
    private let brandIcon = HTBifrostHammerView(style: .glyph)
    private let projectButton = HTHoverButton(
        symbolName: "chevron.down",
        iconSize: 10,
        pointSize: 10,
        weight: .medium,
        title: "Hammertime",
        cornerRadius: 6,
        toolTip: "Switch or manage projects"
    )
    private let splitFlapAnimator = HTSplitFlapAnimator()
    private var latestProjectTitle: String = "Hammertime"

    private let modeSwitcher = HTSegmentedPillView(
        items: [
            .init(id: MainStageLayoutMode.terminal.rawValue, title: "Terminal", lucideName: "terminal", symbolName: "terminal"),
            .init(id: MainStageLayoutMode.split.rawValue, title: "Split", lucideName: "columns-2", symbolName: "rectangle.split.2x1"),
            .init(id: MainStageLayoutMode.swarm.rawValue, title: "Swarm", lucideName: "layout-grid", symbolName: "square.grid.2x2"),
        ],
        selectedID: MainStageLayoutMode.terminal.rawValue
    )

    private let rightStack = NSStackView()
    private let restoreAllButton = HTActionButton(
        title: "Восстановить все",
        role: .accent,
        symbolName: "play.fill",
        iconSize: 10.5,
        cornerRadius: 7,
        horizontalPadding: 9,
        verticalPadding: 3,
        toolTip: "Восстановить все сохранённые терминалы и агентские сессии"
    )
    private let attentionBeacon = HTActionButton(
        title: "1 Input · ⌘J",
        role: .attention,
        symbolName: "bell.badge.fill",
        iconSize: 11,
        cornerRadius: 7,
        horizontalPadding: 9,
        verticalPadding: 3,
        toolTip: "Jump to next terminal needing input (⌘J)"
    )
    private let radarButton = HTActionButton(
        title: "Radar",
        role: .neutral,
        symbolName: "dot.radiowaves.left.and.right",
        iconSize: 11,
        cornerRadius: 7,
        horizontalPadding: 8,
        verticalPadding: 3,
        toolTip: "Live CLI Session Radar (⌘⇧A) — активные и недавние CLI-сессии"
    )
    private let stageDropHost = StageToolbarDropHostView()
    private let stageButton = HTHoverButton(
        symbolName: "sidebar.right",
        lucideName: "panel-right",
        iconSize: 13,
        pointSize: 12,
        weight: .medium,
        title: "Stage",
        cornerRadius: 6,
        toolTip: "Toggle Right Stage Panel (⌘E) — или перетащите сюда файл / diff / вкладку / URL"
    )
    private let gitLogButton = HTHoverButton(
        symbolName: "arrow.triangle.branch",
        lucideName: "git-branch",
        iconSize: 13,
        pointSize: 12,
        weight: .medium,
        cornerRadius: 6,
        toolTip: "Toggle Git Log Tree (⌘⇧9)"
    )
    private let paletteButton = HTHoverButton(
        symbolName: "command",
        lucideName: "command",
        iconSize: 13,
        pointSize: 12,
        weight: .medium,
        cornerRadius: 6,
        toolTip: "Command Palette (⌘⇧P)"
    )

    private var currentMode: MainStageLayoutMode = .terminal

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        setupUI()
        refreshTheme()
    }

    override var mouseDownCanMoveWindow: Bool { true }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupUI() {
        leftStack.orientation = .horizontal
        leftStack.alignment = .centerY
        leftStack.spacing = 6
        leftStack.translatesAutoresizingMaskIntoConstraints = false

        brandIcon.toolTip = "Hammertime"
        brandIcon.onTap = { [weak self] in
            self?.onBifrostTapped?()
        }

        projectButton.font = HTTypography.bodySemibold
        projectButton.imagePosition = .imageTrailing
        projectButton.target = self
        projectButton.action = #selector(projectMenuTapped)

        leftStack.addArrangedSubview(brandIcon)
        leftStack.addArrangedSubview(projectButton)

        modeSwitcher.onSelect = { [weak self] id in
            guard let mode = MainStageLayoutMode(rawValue: id) else { return }
            self?.currentMode = mode
            self?.onSelectStageMode?(mode)
        }

        rightStack.orientation = .horizontal
        rightStack.alignment = .centerY
        rightStack.spacing = 6
        rightStack.translatesAutoresizingMaskIntoConstraints = false

        restoreAllButton.target = self
        restoreAllButton.action = #selector(restoreAllTapped)
        restoreAllButton.isHidden = true

        attentionBeacon.target = self
        attentionBeacon.action = #selector(attentionTapped)
        attentionBeacon.isHidden = true

        radarButton.target = self
        radarButton.action = #selector(radarTapped)

        stageButton.font = HTTypography.control
        stageButton.target = self
        stageButton.action = #selector(stageTapped)

        stageDropHost.isHidden = true
        stageDropHost.onDropItem = { [weak self] item in
            self?.onDropIntoStage?(item)
        }
        stageDropHost.addSubview(stageButton)
        NSLayoutConstraint.activate([
            stageButton.topAnchor.constraint(equalTo: stageDropHost.topAnchor),
            stageButton.leadingAnchor.constraint(equalTo: stageDropHost.leadingAnchor),
            stageButton.trailingAnchor.constraint(equalTo: stageDropHost.trailingAnchor),
            stageButton.bottomAnchor.constraint(equalTo: stageDropHost.bottomAnchor),
        ])

        gitLogButton.target = self
        gitLogButton.action = #selector(gitLogTapped)

        paletteButton.target = self
        paletteButton.action = #selector(paletteTapped)

        rightStack.addArrangedSubview(restoreAllButton)
        rightStack.addArrangedSubview(attentionBeacon)
        rightStack.addArrangedSubview(radarButton)
        rightStack.addArrangedSubview(stageDropHost)
        rightStack.addArrangedSubview(gitLogButton)
        rightStack.addArrangedSubview(paletteButton)

        addSubview(leftStack)
        addSubview(modeSwitcher)
        addSubview(rightStack)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 38),

            leftStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 78),
            leftStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            brandIcon.widthAnchor.constraint(equalToConstant: 18),
            brandIcon.heightAnchor.constraint(equalToConstant: 18),
            projectButton.heightAnchor.constraint(equalToConstant: 24),

            modeSwitcher.centerXAnchor.constraint(equalTo: centerXAnchor),
            modeSwitcher.centerYAnchor.constraint(equalTo: centerYAnchor),
            modeSwitcher.leadingAnchor.constraint(greaterThanOrEqualTo: leftStack.trailingAnchor, constant: 12),

            rightStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            rightStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            rightStack.leadingAnchor.constraint(greaterThanOrEqualTo: modeSwitcher.trailingAnchor, constant: 12),

            stageButton.heightAnchor.constraint(equalToConstant: 24),
            gitLogButton.widthAnchor.constraint(equalToConstant: 26),
            gitLogButton.heightAnchor.constraint(equalToConstant: 24),
            paletteButton.widthAnchor.constraint(equalToConstant: 26),
            paletteButton.heightAnchor.constraint(equalToConstant: 24),
        ])
    }

    func update(
        projectName: String,
        activeWorkspaceName: String?,
        stageMode: MainStageLayoutMode,
        attentionCount: Int,
        isGitLogOpen: Bool,
        isStageOpen: Bool = false,
        showsStageButton: Bool = false,
        radarLiveCount: Int = 0,
        radarAttentionCount: Int = 0,
        radarExternalCount: Int = 0,
        pendingRestoreCount: Int = 0
    ) {
        let titleText: String
        if let activeWorkspaceName, !activeWorkspaceName.isEmpty, activeWorkspaceName != projectName {
            titleText = "\(projectName) · \(activeWorkspaceName)"
        } else {
            titleText = projectName
        }
        latestProjectTitle = titleText
        if !splitFlapAnimator.isAnimating {
            projectButton.title = titleText
        }

        if currentMode != stageMode {
            currentMode = stageMode
            modeSwitcher.select(id: stageMode.rawValue, notify: false)
        }

        if pendingRestoreCount > 0 {
            let nextRestoreTitle = "Восстановить все (\(pendingRestoreCount))"
            if restoreAllButton.title != nextRestoreTitle {
                restoreAllButton.title = nextRestoreTitle
            }
            restoreAllButton.isHidden = false
            restoreAllButton.refreshTheme()
        } else {
            restoreAllButton.isHidden = true
        }

        if attentionCount > 0 {
            attentionBeacon.title = "\(attentionCount) Input · ⌘J"
            attentionBeacon.isHidden = false
            attentionBeacon.refreshTheme()
        } else {
            attentionBeacon.isHidden = true
        }

        updateRadarCounts(live: radarLiveCount, attention: radarAttentionCount, external: radarExternalCount)

        stageDropHost.isHidden = !showsStageButton
        stageButton.isActiveState = isStageOpen
        gitLogButton.isActiveState = isGitLogOpen
    }

    func updateRadarCounts(live radarLiveCount: Int, attention radarAttentionCount: Int, external radarExternalCount: Int) {
        let nextRadarTitle: String
        let nextRadarRole: HTActionButton.Role
        if radarAttentionCount > 0 {
            nextRadarTitle = "\(radarAttentionCount) ждут · Radar"
            nextRadarRole = .attention
        } else if radarLiveCount > 0 {
            nextRadarTitle = "\(radarLiveCount) актив."
            nextRadarRole = .accent
        } else if radarExternalCount > 0 {
            nextRadarTitle = "Radar · \(radarExternalCount)"
            nextRadarRole = .primary
        } else {
            nextRadarTitle = "Radar"
            nextRadarRole = .neutral
        }
        if radarButton.title != nextRadarTitle || radarButton.role != nextRadarRole {
            radarButton.title = nextRadarTitle
            radarButton.role = nextRadarRole
            radarButton.refreshTheme()
        }
    }

    @objc private func projectMenuTapped() {
        onOpenProjectMenu?(projectButton)
    }

    @objc private func attentionTapped() {
        onJumpAttention?()
    }

    @objc private func restoreAllTapped() {
        onRestoreAllPendingTerminals?()
    }

    @objc private func radarTapped() {
        onOpenSessionRadar?()
    }

    @objc private func stageTapped() {
        onToggleStagePanel?()
    }

    @objc private func gitLogTapped() {
        onToggleGitLog?()
    }

    @objc private func paletteTapped() {
        onOpenCommandPalette?()
    }

    func playMolotilkaSplitFlap() {
        brandIcon.playSplitFlapNod()
        let baseTitle = latestProjectTitle
        splitFlapAnimator.run(
            originalText: baseTitle,
            targetText: "МОЛОТИЛКА",
            font: HTTypography.bodySemibold,
            baseColor: { HTColors.textPrimary },
            applyAttributed: { [weak self] attributed in
                self?.projectButton.attributedTitle = attributed
            },
            onFinish: { [weak self] in
                guard let self else { return }
                self.projectButton.title = self.latestProjectTitle
            }
        )
    }

    func refreshTheme() {
        layer?.backgroundColor = HTColors.canvasFrame.resolvedCGColor(in: self)
        brandIcon.refreshTheme()
        modeSwitcher.refreshTheme()
        restoreAllButton.refreshTheme()
        attentionBeacon.refreshTheme()
        radarButton.refreshTheme()
        projectButton.applyAppearance()
        stageButton.applyAppearance()
        gitLogButton.applyAppearance()
        paletteButton.applyAppearance()
    }
}
