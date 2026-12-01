import AppKit
import HammertimeCore

@MainActor
final class ToolRailView: NSView {
    var onToggleSidebar: (() -> Void)?
    var onProject: (() -> Void)?
    var onWorkspaces: (() -> Void)?
    var onTerminals: (() -> Void)?
    var onGit: (() -> Void)?
    var onSearch: (() -> Void)?

    var onNewTerminal: (() -> Void)?
    var onLaunchAgent: ((AgentPreset) -> Void)?
    var onNewFile: (() -> Void)?
    var onOpenWorkspaceFolder: (() -> Void)?

    private var agents: [AgentPreset] = HammertimeConfig.defaultAgents
    private var isSidebarVisible = false

    private let frostedBackground = HTFrostedView(frame: .zero)
    private let topDragView = HTTitlebarDragView()
    private let topDivider = HTHairlineView(orientation: .horizontal)
    private var frostedTopFullConstraint: NSLayoutConstraint?
    private var frostedTopBelowHeaderConstraint: NSLayoutConstraint?
    private let stack = NSStackView()
    private let sidebarToggleButton = HTHoverButton(
        symbolName: "sidebar.left",
        lucideName: "panel-left",
        iconSize: 15,
        pointSize: 13.5,
        weight: .regular,
        cornerRadius: HTDesignTokens.Radius.s,
        toolTip: "Toggle Sidebar (Cmd+Shift+F12)"
    )
    private let workspacesButton = HTHoverButton(
        symbolName: "square.stack.3d.up",
        lucideName: "layers",
        iconSize: 15,
        pointSize: 14,
        weight: .regular,
        cornerRadius: HTDesignTokens.Radius.s,
        toolTip: "Workspaces"
    )
    private let terminalsButton = HTHoverButton(
        symbolName: "terminal",
        lucideName: "terminal",
        iconSize: 15,
        pointSize: 14,
        weight: .regular,
        cornerRadius: HTDesignTokens.Radius.s,
        toolTip: "Terminals (Cmd+2 / Opt+F12)"
    )
    private let gitButton = HTHoverButton(
        symbolName: "arrow.triangle.branch",
        lucideName: "git-branch",
        iconSize: 15,
        pointSize: 14,
        weight: .regular,
        cornerRadius: HTDesignTokens.Radius.s,
        toolTip: "Git (Cmd+9)"
    )
    private let sectionDivider = HTHairlineView(orientation: .horizontal)
    private let addButton = HTHoverButton(
        symbolName: "plus",
        lucideName: "plus",
        iconSize: 15,
        pointSize: 14,
        weight: .regular,
        cornerRadius: HTDesignTokens.Radius.s,
        toolTip: "Add..."
    )
    private let projectButton = HTHoverButton(
        symbolName: "folder",
        lucideName: "folder",
        iconSize: 15,
        pointSize: 14,
        weight: .regular,
        cornerRadius: HTDesignTokens.Radius.s,
        toolTip: "Project Files (Cmd+1)"
    )
    private let searchButton = HTHoverButton(
        symbolName: "magnifyingglass",
        lucideName: "search",
        iconSize: 15,
        pointSize: 14,
        weight: .regular,
        cornerRadius: HTDesignTokens.Radius.s,
        toolTip: "Find in Files (Cmd+Shift+F)"
    )
    private let separator = HTHairlineView(orientation: .vertical)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)

        frostedBackground.translatesAutoresizingMaskIntoConstraints = false
        topDragView.backgroundColorProvider = { [weak self] in
            (self?.isSidebarVisible ?? false) ? nil : HTColors.mainBackground
        }
        topDragView.translatesAutoresizingMaskIntoConstraints = false

        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = HTDesignTokens.Spacing.xs
        stack.translatesAutoresizingMaskIntoConstraints = false

        sidebarToggleButton.target = self
        sidebarToggleButton.action = #selector(toggleSidebarTapped)
        workspacesButton.target = self
        workspacesButton.action = #selector(workspacesTapped)
        terminalsButton.target = self
        terminalsButton.action = #selector(terminalsTapped)
        gitButton.target = self
        gitButton.action = #selector(gitTapped)
        addButton.target = self
        addButton.action = #selector(addButtonTapped)
        projectButton.target = self
        projectButton.action = #selector(projectTapped)
        searchButton.target = self
        searchButton.action = #selector(searchTapped)

        let sidebarButtons = [sidebarToggleButton, workspacesButton, terminalsButton, gitButton]
        let toolButtons = [addButton, projectButton, searchButton]

        for button in sidebarButtons {
            stack.addArrangedSubview(button)
            NSLayoutConstraint.activate([
                button.widthAnchor.constraint(equalToConstant: 30),
                button.heightAnchor.constraint(equalToConstant: 30),
            ])
        }

        stack.addArrangedSubview(sectionDivider)
        stack.setCustomSpacing(6, after: gitButton)
        stack.setCustomSpacing(6, after: sectionDivider)

        for button in toolButtons {
            stack.addArrangedSubview(button)
            NSLayoutConstraint.activate([
                button.widthAnchor.constraint(equalToConstant: 30),
                button.heightAnchor.constraint(equalToConstant: 30),
            ])
        }

        addSubview(frostedBackground)
        addSubview(topDragView)
        addSubview(topDivider)
        addSubview(stack)
        addSubview(separator)

        let topFull = frostedBackground.topAnchor.constraint(equalTo: topAnchor)
        let topBelow = frostedBackground.topAnchor.constraint(equalTo: topDragView.bottomAnchor)
        frostedTopFullConstraint = topFull
        frostedTopBelowHeaderConstraint = topBelow

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: HTDesignTokens.Metrics.toolRailWidth),

            topBelow,
            frostedBackground.leadingAnchor.constraint(equalTo: leadingAnchor),
            frostedBackground.trailingAnchor.constraint(equalTo: trailingAnchor),
            frostedBackground.bottomAnchor.constraint(equalTo: bottomAnchor),

            topDragView.topAnchor.constraint(equalTo: topAnchor),
            topDragView.leadingAnchor.constraint(equalTo: leadingAnchor),
            topDragView.trailingAnchor.constraint(equalTo: trailingAnchor),
            topDragView.heightAnchor.constraint(equalToConstant: HTDesignTokens.Metrics.titlebarHeight),

            topDivider.topAnchor.constraint(equalTo: topDragView.bottomAnchor),
            topDivider.leadingAnchor.constraint(equalTo: leadingAnchor),
            topDivider.trailingAnchor.constraint(equalTo: trailingAnchor),

            sectionDivider.widthAnchor.constraint(equalToConstant: 20),

            stack.topAnchor.constraint(equalTo: topAnchor, constant: HTDesignTokens.Metrics.titlebarHeight + 6),
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),

            separator.topAnchor.constraint(equalTo: topAnchor, constant: HTDesignTokens.Metrics.titlebarHeight),
            separator.bottomAnchor.constraint(equalTo: bottomAnchor),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor),
            separator.widthAnchor.constraint(equalToConstant: 1),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(
        isSidebarVisible: Bool,
        visibleSections: Set<SidebarSection>,
        focusedSection: SidebarSection?,
        isProjectTreeActive: Bool,
        agents: [AgentPreset] = HammertimeConfig.defaultAgents
    ) {
        self.agents = agents.isEmpty ? HammertimeConfig.defaultAgents : agents
        self.isSidebarVisible = isSidebarVisible
        sidebarToggleButton.isActiveState = isSidebarVisible

        if isSidebarVisible {
            frostedTopBelowHeaderConstraint?.isActive = false
            frostedTopFullConstraint?.isActive = true
            topDivider.isHidden = true
        } else {
            frostedTopFullConstraint?.isActive = false
            frostedTopBelowHeaderConstraint?.isActive = true
            topDivider.isHidden = false
        }
        topDragView.refreshTheme()

        let sectionAlpha: CGFloat = isSidebarVisible ? 1.0 : 0.45
        workspacesButton.alphaValue = sectionAlpha
        terminalsButton.alphaValue = sectionAlpha
        gitButton.alphaValue = sectionAlpha

        workspacesButton.isActiveState = isSidebarVisible && visibleSections.contains(.workspaces)
        terminalsButton.isActiveState = isSidebarVisible && visibleSections.contains(.terminals)
        gitButton.isActiveState = isSidebarVisible && visibleSections.contains(.git)

        projectButton.isActiveState = isProjectTreeActive
        searchButton.isActiveState = false
    }

    @objc private func toggleSidebarTapped() {
        onToggleSidebar?()
    }

    @objc private func addButtonTapped() {
        let menu = NSMenu()

        let termItem = NSMenuItem(title: "New Terminal", action: #selector(newTerminalTapped), keyEquivalent: "t")
        termItem.target = self
        menu.addItem(termItem)

        let agentRootItem = NSMenuItem(title: "Launch Agent", action: nil, keyEquivalent: "")
        let agentSubmenu = NSMenu(title: "Launch Agent")
        for (index, preset) in agents.enumerated() {
            let item = NSMenuItem(
                title: "\(preset.name)  (\(preset.command))",
                action: #selector(launchAgentMenuTapped(_:)),
                keyEquivalent: ""
            )
            item.tag = index
            item.target = self
            agentSubmenu.addItem(item)
        }
        agentRootItem.submenu = agentSubmenu
        menu.addItem(agentRootItem)

        menu.addItem(.separator())

        let newFileItem = NSMenuItem(title: "New File...", action: #selector(newFileTapped), keyEquivalent: "n")
        newFileItem.target = self
        menu.addItem(newFileItem)

        let openWorkspaceItem = NSMenuItem(
            title: "Open Workspace Folder...",
            action: #selector(openWorkspaceTapped),
            keyEquivalent: "o"
        )
        openWorkspaceItem.target = self
        menu.addItem(openWorkspaceItem)

        let anchor = NSPoint(x: 0, y: addButton.bounds.height + 4)
        menu.popUp(positioning: nil, at: anchor, in: addButton)
    }

    @objc private func newTerminalTapped() {
        onNewTerminal?()
    }

    @objc private func launchAgentMenuTapped(_ sender: NSMenuItem) {
        guard agents.indices.contains(sender.tag) else { return }
        onLaunchAgent?(agents[sender.tag])
    }

    @objc private func newFileTapped() {
        onNewFile?()
    }

    @objc private func openWorkspaceTapped() {
        onOpenWorkspaceFolder?()
    }

    @objc private func projectTapped() {
        onProject?()
    }

    @objc private func workspacesTapped() {
        onWorkspaces?()
    }

    @objc private func terminalsTapped() {
        onTerminals?()
    }

    @objc private func gitTapped() {
        onGit?()
    }

    @objc private func searchTapped() {
        onSearch?()
    }
}

extension ToolRailView: HTThemeRefreshable {
    func refreshTheme() {
        frostedBackground.refreshTheme()
        topDragView.refreshTheme()
        topDivider.refreshTheme()
        sectionDivider.refreshTheme()
        separator.refreshTheme()
        for button in [
            sidebarToggleButton,
            workspacesButton,
            terminalsButton,
            gitButton,
            addButton,
            projectButton,
            searchButton,
        ] {
            button.refreshTheme()
        }
    }
}
