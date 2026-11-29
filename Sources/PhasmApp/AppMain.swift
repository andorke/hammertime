import AppKit
import PhasmCore

@main
@MainActor
final class PhasmAppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation, NSMenuDelegate {
    private var windowController: MainWindowController?
    private var pendingOpenURLs: [URL] = []
    private var claudeHooksSeparatorItem: NSMenuItem?
    private var terminalMenu: NSMenu?
    private var themeMenu: NSMenu?
    private var pluginHookMenuItems: [NSMenuItem] = []

    static func main() {
        let app = NSApplication.shared
        let delegate = PhasmAppDelegate()
        app.setActivationPolicy(.regular)
        app.delegate = delegate
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = makeMainMenu()
        let controller = MainWindowController()
        windowController = controller
        controller.showWindow(nil)
        let launchURLs = pendingOpenURLs + parseCLIURLs()
        pendingOpenURLs.removeAll()
        if !launchURLs.isEmpty {
            controller.openDroppedURLs(launchURLs)
        }
        NSApp.activate(ignoringOtherApps: true)
        if !OnboardingSheetController.hasCompletedOnboarding {
            DispatchQueue.main.async { [weak controller] in
                controller?.showOnboarding()
            }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard !urls.isEmpty else { return }
        if let windowController {
            windowController.openDroppedURLs(urls)
            NSApp.activate(ignoringOtherApps: true)
            windowController.window?.makeKeyAndOrderFront(nil)
        } else {
            pendingOpenURLs.append(contentsOf: urls)
        }
    }

    func application(_ sender: NSApplication, openFile filename: String) -> Bool {
        let url = URL(fileURLWithPath: filename).standardizedFileURL
        application(sender, open: [url])
        return true
    }

    func application(_ sender: NSApplication, openFiles filenames: [String]) {
        let urls = filenames.map { URL(fileURLWithPath: $0).standardizedFileURL }
        application(sender, open: urls)
        sender.reply(toOpenOrPrint: .success)
    }

    private func parseCLIURLs() -> [URL] {
        let fileManager = FileManager.default
        let currentDirectoryURL = URL(fileURLWithPath: fileManager.currentDirectoryPath, isDirectory: true)
        return CommandLine.arguments.dropFirst().compactMap { argument in
            guard !argument.isEmpty, !argument.hasPrefix("-") else { return nil }
            let expanded = (argument as NSString).expandingTildeInPath
            let candidateURL = expanded.hasPrefix("/")
                ? URL(fileURLWithPath: expanded)
                : URL(fileURLWithPath: expanded, relativeTo: currentDirectoryURL)
            let standardized = candidateURL.standardizedFileURL
            guard fileManager.fileExists(atPath: standardized.path) else { return nil }
            return standardized
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let windowController else { return .terminateNow }
        return windowController.confirmTermination() ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        windowController?.shutdownServices()
        windowController?.saveStateImmediately()
    }

    @objc private func newFile(_ sender: Any?) {
        windowController?.promptNewFile()
    }

    @objc private func openProject(_ sender: Any?) {
        windowController?.promptOpenProject()
    }

    @objc private func quickOpen(_ sender: Any?) {
        windowController?.showQuickOpen()
    }

    @objc private func showRecentAndAgentFiles(_ sender: Any?) {
        windowController?.showRecentAndAgentFiles()
    }

    @objc private func findInFiles(_ sender: Any?) {
        windowController?.showFindInFiles()
    }

    @objc private func sendSelectionToAgent(_ sender: Any?) {
        windowController?.sendSelectionToAgent()
    }

    @objc private func formatDocument(_ sender: Any?) {
        windowController?.formatActiveDocument()
    }

    @objc private func toggleLineComment(_ sender: Any?) {
        windowController?.toggleLineCommentInActiveEditor()
    }

    @objc private func moveLinesUp(_ sender: Any?) {
        windowController?.moveLinesInActiveEditor(.up)
    }

    @objc private func moveLinesDown(_ sender: Any?) {
        windowController?.moveLinesInActiveEditor(.down)
    }

    @objc private func saveActiveFile(_ sender: Any?) {
        windowController?.saveActiveFile()
    }

    @objc private func closeActiveTab(_ sender: Any?) {
        windowController?.closeActiveTab()
    }

    @objc private func commitChanges(_ sender: Any?) {
        windowController?.commitFromShortcut()
    }

    @objc private func gitFetch(_ sender: Any?) {
        windowController?.gitFetch()
    }

    @objc private func gitPull(_ sender: Any?) {
        windowController?.gitPull()
    }

    @objc private func gitPush(_ sender: Any?) {
        windowController?.gitPush()
    }

    @objc private func gitStageAll(_ sender: Any?) {
        windowController?.gitStageAll()
    }

    @objc private func gitUnstageAll(_ sender: Any?) {
        windowController?.gitUnstageAll()
    }

    @objc private func gitStashChanges(_ sender: Any?) {
        windowController?.promptStashChanges()
    }

    @objc private func gitPopLatestStash(_ sender: Any?) {
        windowController?.gitPopStash(reference: nil)
    }

    @objc private func gitNewBranch(_ sender: Any?) {
        windowController?.promptNewBranch()
    }

    @objc private func nextDiffChange(_ sender: Any?) {
        windowController?.nextDiffChange()
    }

    @objc private func previousDiffChange(_ sender: Any?) {
        windowController?.previousDiffChange()
    }

    @objc private func newTerminalTab(_ sender: Any?) {
        windowController?.newTerminalTabFromShortcut()
    }

    @objc private func splitTerminalVertically(_ sender: Any?) {
        windowController?.splitTerminalFromShortcut(axis: .vertical)
    }

    @objc private func splitTerminalHorizontally(_ sender: Any?) {
        windowController?.splitTerminalFromShortcut(axis: .horizontal)
    }

    @objc private func jumpToNextAttentionTerminal(_ sender: Any?) {
        windowController?.jumpToNextAttentionTerminal()
    }

    @objc private func toggleClaudeCodeHooks(_ sender: Any?) {
        windowController?.toggleClaudeCodeHooks(menuItem: sender as? NSMenuItem)
    }

    @objc private func toggleAntigravityHooks(_ sender: Any?) {
        windowController?.toggleAntigravityHooks(menuItem: sender as? NSMenuItem)
    }

    @objc private func toggleCodexHooks(_ sender: Any?) {
        windowController?.toggleCodexHooks(menuItem: sender as? NSMenuItem)
    }

    @objc private func showCommandPalette(_ sender: Any?) {
        windowController?.showCommandPalette()
    }

    @objc private func showOnboarding(_ sender: Any?) {
        windowController?.showOnboarding()
    }

    @objc private func showKeymaps(_ sender: Any?) {
        windowController?.showKeymaps()
    }

    @objc private func selectThemeMenuItem(_ sender: NSMenuItem) {
        guard let rawTheme = sender.representedObject as? String,
              let theme = PhasmTheme(rawValue: rawTheme) else { return }
        windowController?.selectTheme(theme)
    }

    @objc private func runPluginAgentInstallHooks(_ sender: NSMenuItem) {
        guard let agent = sender.representedObject as? AgentPreset else { return }
        windowController?.runPluginAgentHooks(agent: agent, install: true)
    }

    @objc private func runPluginAgentUninstallHooks(_ sender: NSMenuItem) {
        guard let agent = sender.representedObject as? AgentPreset else { return }
        windowController?.runPluginAgentHooks(agent: agent, install: false)
    }

    @objc private func openProjectTree(_ sender: Any?) {
        windowController?.openProjectTreeInActiveWorkspace()
    }

    @objc private func toggleTerminalsSidebar(_ sender: Any?) {
        windowController?.toggleSidebar(section: .terminals)
    }

    @objc private func toggleGitSidebar(_ sender: Any?) {
        windowController?.toggleSidebar(section: .git)
    }

    @objc private func splitMainPaneRight(_ sender: Any?) {
        windowController?.splitActiveMainGroup(axis: .vertical)
    }

    @objc private func splitMainPaneDown(_ sender: Any?) {
        windowController?.splitActiveMainGroup(axis: .horizontal)
    }

    private func makeMainMenu() -> NSMenu {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit Phasm", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let fileMenuItem = NSMenuItem()
        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(withTitle: "New File...", action: #selector(newFile(_:)), keyEquivalent: "n")
        fileMenu.addItem(withTitle: "Open...", action: #selector(openProject(_:)), keyEquivalent: "o")
        let quickOpenItem = fileMenu.addItem(withTitle: "Quick Open...", action: #selector(quickOpen(_:)), keyEquivalent: "o")
        quickOpenItem.keyEquivalentModifierMask = [.command, .shift]
        let recentFilesItem = fileMenu.addItem(withTitle: "Recent & Agent Files...", action: #selector(showRecentAndAgentFiles(_:)), keyEquivalent: "e")
        recentFilesItem.keyEquivalentModifierMask = [.command]
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "Save", action: #selector(saveActiveFile(_:)), keyEquivalent: "s")
        fileMenu.addItem(withTitle: "Close Tab", action: #selector(closeActiveTab(_:)), keyEquivalent: "w")
        fileMenuItem.submenu = fileMenu
        mainMenu.addItem(fileMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenu.addItem(.separator())
        let findItem = editMenu.addItem(
            withTitle: "Find...",
            action: #selector(NSResponder.performTextFinderAction(_:)),
            keyEquivalent: "f"
        )
        findItem.tag = NSTextFinder.Action.showFindInterface.rawValue
        let replaceItem = editMenu.addItem(
            withTitle: "Find and Replace...",
            action: #selector(NSResponder.performTextFinderAction(_:)),
            keyEquivalent: "f"
        )
        replaceItem.keyEquivalentModifierMask = [.command, .option]
        replaceItem.tag = NSTextFinder.Action.showReplaceInterface.rawValue
        let findNextItem = editMenu.addItem(
            withTitle: "Find Next",
            action: #selector(NSResponder.performTextFinderAction(_:)),
            keyEquivalent: "g"
        )
        findNextItem.tag = NSTextFinder.Action.nextMatch.rawValue
        let findPrevItem = editMenu.addItem(
            withTitle: "Find Previous",
            action: #selector(NSResponder.performTextFinderAction(_:)),
            keyEquivalent: "g"
        )
        findPrevItem.keyEquivalentModifierMask = [.command, .shift]
        findPrevItem.tag = NSTextFinder.Action.previousMatch.rawValue
        let findInFilesItem = editMenu.addItem(
            withTitle: "Find in Files...",
            action: #selector(findInFiles(_:)),
            keyEquivalent: "f"
        )
        findInFilesItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(.separator())
        let sendSelectionItem = editMenu.addItem(
            withTitle: "Send Selection to Agent",
            action: #selector(sendSelectionToAgent(_:)),
            keyEquivalent: "l"
        )
        sendSelectionItem.keyEquivalentModifierMask = [.command, .shift]
        let formatDocumentItem = editMenu.addItem(
            withTitle: "Format Document",
            action: #selector(formatDocument(_:)),
            keyEquivalent: "f"
        )
        formatDocumentItem.keyEquivalentModifierMask = [.option, .shift]
        editMenu.addItem(.separator())
        let toggleCommentItem = editMenu.addItem(
            withTitle: "Toggle Comment",
            action: #selector(toggleLineComment(_:)),
            keyEquivalent: "/"
        )
        toggleCommentItem.keyEquivalentModifierMask = [.command]
        let upArrowKey = String(UnicodeScalar(NSUpArrowFunctionKey)!)
        let moveLineUpItem = editMenu.addItem(
            withTitle: "Move Line Up",
            action: #selector(moveLinesUp(_:)),
            keyEquivalent: upArrowKey
        )
        moveLineUpItem.keyEquivalentModifierMask = [.option]
        let downArrowKey = String(UnicodeScalar(NSDownArrowFunctionKey)!)
        let moveLineDownItem = editMenu.addItem(
            withTitle: "Move Line Down",
            action: #selector(moveLinesDown(_:)),
            keyEquivalent: downArrowKey
        )
        moveLineDownItem.keyEquivalentModifierMask = [.option]
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        let viewMenuItem = NSMenuItem()
        let viewMenu = NSMenu(title: "View")
        let commandPaletteItem = viewMenu.addItem(
            withTitle: "Command Palette...",
            action: #selector(showCommandPalette(_:)),
            keyEquivalent: "p"
        )
        commandPaletteItem.keyEquivalentModifierMask = [.command, .shift]
        let themeMenuItem = NSMenuItem(title: "Theme", action: nil, keyEquivalent: "")
        let themeMenu = NSMenu(title: "Theme")
        themeMenu.delegate = self
        self.themeMenu = themeMenu
        themeMenuItem.submenu = themeMenu
        viewMenu.addItem(themeMenuItem)
        viewMenu.addItem(.separator())
        viewMenu.addItem(withTitle: "Project Files", action: #selector(openProjectTree(_:)), keyEquivalent: "1")
        viewMenu.addItem(withTitle: "Terminals", action: #selector(toggleTerminalsSidebar(_:)), keyEquivalent: "2")
        viewMenu.addItem(withTitle: "Git", action: #selector(toggleGitSidebar(_:)), keyEquivalent: "9")
        viewMenu.addItem(.separator())
        viewMenu.addItem(withTitle: "Split Pane Right", action: #selector(splitMainPaneRight(_:)), keyEquivalent: "\\")
        let splitDownItem = viewMenu.addItem(withTitle: "Split Pane Down", action: #selector(splitMainPaneDown(_:)), keyEquivalent: "\\")
        splitDownItem.keyEquivalentModifierMask = [.command, .shift]
        viewMenuItem.submenu = viewMenu
        mainMenu.addItem(viewMenuItem)

        let gitMenuItem = NSMenuItem()
        let gitMenu = NSMenu(title: "Git")
        gitMenu.addItem(withTitle: "Commit", action: #selector(commitChanges(_:)), keyEquivalent: "k")
        gitMenu.addItem(.separator())
        gitMenu.addItem(withTitle: "Fetch", action: #selector(gitFetch(_:)), keyEquivalent: "")
        gitMenu.addItem(withTitle: "Pull", action: #selector(gitPull(_:)), keyEquivalent: "")
        gitMenu.addItem(withTitle: "Push", action: #selector(gitPush(_:)), keyEquivalent: "")
        gitMenu.addItem(.separator())
        gitMenu.addItem(withTitle: "Stage All", action: #selector(gitStageAll(_:)), keyEquivalent: "")
        gitMenu.addItem(withTitle: "Unstage All", action: #selector(gitUnstageAll(_:)), keyEquivalent: "")
        gitMenu.addItem(.separator())
        gitMenu.addItem(withTitle: "Stash Changes...", action: #selector(gitStashChanges(_:)), keyEquivalent: "")
        gitMenu.addItem(withTitle: "Pop Latest Stash", action: #selector(gitPopLatestStash(_:)), keyEquivalent: "")
        gitMenu.addItem(.separator())
        gitMenu.addItem(withTitle: "New Branch...", action: #selector(gitNewBranch(_:)), keyEquivalent: "")
        gitMenu.addItem(.separator())
        let f7Key = String(UnicodeScalar(NSF7FunctionKey)!)
        let nextChangeItem = gitMenu.addItem(
            withTitle: "Next Change",
            action: #selector(nextDiffChange(_:)),
            keyEquivalent: f7Key
        )
        nextChangeItem.keyEquivalentModifierMask = []
        let prevChangeItem = gitMenu.addItem(
            withTitle: "Previous Change",
            action: #selector(previousDiffChange(_:)),
            keyEquivalent: f7Key
        )
        prevChangeItem.keyEquivalentModifierMask = [.shift]
        gitMenuItem.submenu = gitMenu
        mainMenu.addItem(gitMenuItem)

        let terminalMenuItem = NSMenuItem()
        let terminalMenu = NSMenu(title: "Terminal")
        terminalMenu.addItem(withTitle: "New Terminal Tab", action: #selector(newTerminalTab(_:)), keyEquivalent: "t")
        terminalMenu.addItem(withTitle: "Split Vertically", action: #selector(splitTerminalVertically(_:)), keyEquivalent: "d")
        let splitHorizItem = terminalMenu.addItem(
            withTitle: "Split Horizontally",
            action: #selector(splitTerminalHorizontally(_:)),
            keyEquivalent: "d"
        )
        splitHorizItem.keyEquivalentModifierMask = [.command, .shift]
        terminalMenu.addItem(.separator())
        terminalMenu.addItem(
            withTitle: "Next Attention Terminal",
            action: #selector(jumpToNextAttentionTerminal(_:)),
            keyEquivalent: "j"
        )
        let claudeHooksSeparator = NSMenuItem.separator()
        terminalMenu.addItem(claudeHooksSeparator)
        self.claudeHooksSeparatorItem = claudeHooksSeparator
        terminalMenu.addItem(
            withTitle: "Install Claude Code Hooks",
            action: #selector(toggleClaudeCodeHooks(_:)),
            keyEquivalent: ""
        )
        terminalMenu.addItem(
            withTitle: "Install Antigravity Hooks",
            action: #selector(toggleAntigravityHooks(_:)),
            keyEquivalent: ""
        )
        terminalMenu.addItem(
            withTitle: "Install Codex Hooks",
            action: #selector(toggleCodexHooks(_:)),
            keyEquivalent: ""
        )
        terminalMenu.delegate = self
        self.terminalMenu = terminalMenu
        terminalMenuItem.submenu = terminalMenu
        mainMenu.addItem(terminalMenuItem)

        let helpMenuItem = NSMenuItem()
        let helpMenu = NSMenu(title: "Help")
        helpMenu.addItem(withTitle: "Welcome Guide", action: #selector(showOnboarding(_:)), keyEquivalent: "")
        helpMenu.addItem(withTitle: "Keyboard Shortcuts", action: #selector(showKeymaps(_:)), keyEquivalent: "")
        helpMenuItem.submenu = helpMenu
        mainMenu.addItem(helpMenuItem)
        NSApp.helpMenu = helpMenu

        return mainMenu
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(sendSelectionToAgent(_:)) {
            return windowController?.canSendSelectionToAgent ?? false
        }
        if menuItem.action == #selector(formatDocument(_:)) {
            return windowController?.canFormatActiveDocument ?? false
        }
        if menuItem.action == #selector(toggleLineComment(_:))
            || menuItem.action == #selector(moveLinesUp(_:))
            || menuItem.action == #selector(moveLinesDown(_:)) {
            return windowController?.canEditActiveDocument ?? false
        }
        if menuItem.action == #selector(nextDiffChange(_:))
            || menuItem.action == #selector(previousDiffChange(_:)) {
            return windowController?.canNavigateDiffChanges ?? false
        }
        if menuItem.action == #selector(gitFetch(_:))
            || menuItem.action == #selector(gitPull(_:))
            || menuItem.action == #selector(gitPush(_:)) {
            return windowController?.canRunGitRemoteOperation ?? false
        }
        if menuItem.action == #selector(gitStageAll(_:)) {
            return windowController?.canStageAllGitChanges ?? false
        }
        if menuItem.action == #selector(gitUnstageAll(_:)) {
            return windowController?.canUnstageAllGitChanges ?? false
        }
        if menuItem.action == #selector(gitStashChanges(_:)) {
            return windowController?.canStashGitChanges ?? false
        }
        if menuItem.action == #selector(gitPopLatestStash(_:)) {
            return windowController?.canPopGitStash ?? false
        }
        if menuItem.action == #selector(gitNewBranch(_:)) {
            return windowController?.hasActiveGitRepository ?? false
        }
        if menuItem.action == #selector(toggleClaudeCodeHooks(_:)) {
            let enabled = windowController?.isAgentControlEnabled ?? false
            let installed = enabled && ClaudeHooksInstaller.isInstalled()
            claudeHooksSeparatorItem?.isHidden = !enabled
            menuItem.isHidden = !enabled
            menuItem.title = installed ? "Uninstall Claude Code Hooks" : "Install Claude Code Hooks"
            menuItem.state = .off
            return enabled
        }
        if menuItem.action == #selector(toggleAntigravityHooks(_:)) {
            let enabled = windowController?.isAgentControlEnabled ?? false
            let installed = enabled && AgyHooksInstaller.isInstalled()
            claudeHooksSeparatorItem?.isHidden = !enabled
            menuItem.isHidden = !enabled
            menuItem.title = installed ? "Uninstall Antigravity Hooks" : "Install Antigravity Hooks"
            menuItem.state = .off
            return enabled
        }
        if menuItem.action == #selector(toggleCodexHooks(_:)) {
            let enabled = windowController?.isAgentControlEnabled ?? false
            let installed = enabled && CodexHooksInstaller.isInstalled()
            claudeHooksSeparatorItem?.isHidden = !enabled
            menuItem.isHidden = !enabled
            menuItem.title = installed ? "Uninstall Codex Hooks" : "Install Codex Hooks"
            menuItem.state = .off
            return enabled
        }
        if menuItem.action == #selector(runPluginAgentInstallHooks(_:))
            || menuItem.action == #selector(runPluginAgentUninstallHooks(_:)) {
            return windowController?.isAgentControlEnabled ?? false
        }
        return true
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === themeMenu {
            populateThemeMenu(menu)
            return
        }
        guard menu === terminalMenu else { return }
        for item in pluginHookMenuItems {
            menu.removeItem(item)
        }
        pluginHookMenuItems.removeAll()

        guard windowController?.isAgentControlEnabled == true else { return }
        let hookAgents = windowController?.pluginAgentsWithHooks() ?? []
        guard !hookAgents.isEmpty else { return }

        let sep = NSMenuItem.separator()
        menu.addItem(sep)
        pluginHookMenuItems.append(sep)

        for agent in hookAgents {
            if agent.installHooksCommand != nil {
                let installItem = NSMenuItem(
                    title: "Install \(agent.name) Hooks",
                    action: #selector(runPluginAgentInstallHooks(_:)),
                    keyEquivalent: ""
                )
                installItem.target = self
                installItem.representedObject = agent
                menu.addItem(installItem)
                pluginHookMenuItems.append(installItem)
            }
            if agent.uninstallHooksCommand != nil {
                let uninstallItem = NSMenuItem(
                    title: "Uninstall \(agent.name) Hooks",
                    action: #selector(runPluginAgentUninstallHooks(_:)),
                    keyEquivalent: ""
                )
                uninstallItem.target = self
                uninstallItem.representedObject = agent
                menu.addItem(uninstallItem)
                pluginHookMenuItems.append(uninstallItem)
            }
        }
    }

    private func populateThemeMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        let currentTheme = windowController?.currentTheme ?? .system

        let modes: [(title: String, theme: PhasmTheme)] = [
            ("System", .system),
            ("Dark", .dark),
            ("Light", .light),
            ("Ghostty (Auto)", .ghostty),
        ]
        for mode in modes {
            let item = NSMenuItem(
                title: mode.title,
                action: #selector(selectThemeMenuItem(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = mode.theme.rawValue
            item.state = (currentTheme == mode.theme) ? .on : .off
            menu.addItem(item)
        }

        let palettes = (windowController?.availableThemePalettes ?? PhasmThemePresets.all)
            .filter { $0.id.caseInsensitiveCompare("ghostty") != .orderedSame }
        guard !palettes.isEmpty else { return }

        menu.addItem(.separator())
        for palette in palettes {
            let theme = PhasmTheme.preset(palette.id)
            let item = NSMenuItem(
                title: palette.name,
                action: #selector(selectThemeMenuItem(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = theme.rawValue
            item.state = (currentTheme == theme) ? .on : .off
            menu.addItem(item)
        }
    }
}

@MainActor
final class MainWindowController: NSWindowController, NSWindowDelegate {
    private let projectStore: PhasmProjectStore
    private var currentProject: PhasmProject
    private var appState: AppWorkspaceState
    private var sectionHeightRatios: [SidebarSection: Double]
    private var globalConfig: PhasmConfig
    private let gitService = GitService()
    private var pendingSaveWorkItem: DispatchWorkItem?
    private var hasFinishedInit = false
    private var hasConfirmedTermination = false

    private var fileWatchers: [UUID: FileWatcher] = [:]
    private var gitStatuses: [UUID: GitRepositoryStatus] = [:]
    private var gitBranches: [UUID: [String]] = [:]
    private var gitStashes: [UUID: [GitStashEntry]] = [:]
    private var busyGitRemoteWorkspaces: Set<UUID> = []
    private var gitRefreshGenerations: [UUID: UInt64] = [:]
    private var configs: [UUID: PhasmConfig] = [:]
    private var diffCache: [UUID: (diff: GitFileDiff?, isUntracked: Bool)] = [:]
    private var formattingTabIDs: Set<UUID> = []
    private var controlServer: ControlSocketServer?
    private let notificationManager = AgentNotificationManager()
    private var temporaryHookSettingsURLs: [URL] = []

    private var rootController: RootContainerViewController?
    private let toolRail = ToolRailView()
    private let splitViewController = PhasmSplitViewController()
    private let leftController = LeftSidebarViewController()
    private let mainAreaController = MainAreaViewController()
    private let quickOpenController = QuickOpenPanelController()
    private let findInFilesController = FindInFilesPanelController()
    private let commandPaletteController = CommandPalettePanelController()
    private var onboardingController: OnboardingSheetController?
    private var keymapsController: KeymapsWindowController?

    private lazy var leftItem: NSSplitViewItem = {
        let item = NSSplitViewItem(viewController: leftController)
        item.canCollapse = true
        item.minimumThickness = 220
        item.maximumThickness = 540
        item.holdingPriority = NSLayoutConstraint.Priority(260)
        return item
    }()

    private lazy var mainItem: NSSplitViewItem = {
        let item = NSSplitViewItem(viewController: mainAreaController)
        item.canCollapse = false
        item.minimumThickness = 280
        item.holdingPriority = NSLayoutConstraint.Priority(240)
        return item
    }()

    init(projectStore: PhasmProjectStore = PhasmProjectStore()) {
        let initialConfig = PhasmConfigLoader.load()
        self.globalConfig = initialConfig
        self.projectStore = projectStore

        let restoredProject: PhasmProject
        let restoredState: AppWorkspaceState
        let restoredRatios: [SidebarSection: Double]

        if let existing = projectStore.loadLastProject() ?? projectStore.listProjects().first {
            let restored = existing.restoreAppState()
            restoredProject = existing
            restoredState = restored.appState
            restoredRatios = restored.sectionHeightRatios
        } else {
            let defaultDirectory = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
            let folderName = defaultDirectory.lastPathComponent
            let projectName = folderName.isEmpty ? "Phasm" : folderName
            let initialWorkspace = WorkspaceContext(rootURL: defaultDirectory)
            let initialState = AppWorkspaceState(
                workspaces: [initialWorkspace],
                activeWorkspaceID: initialWorkspace.id,
                isSidebarVisible: true,
                focusedSection: .workspaces,
                sidebarWidth: initialConfig.leftSidebarWidth
            )
            let defaultRatios: [SidebarSection: Double] = [
                .workspaces: 0.27,
                .terminals: 0.27,
                .git: 0.46,
            ]
            let created = PhasmProject.snapshot(
                name: projectName,
                appState: initialState,
                sectionHeightRatios: defaultRatios
            )
            try? projectStore.saveProject(created)
            try? projectStore.setLastProjectID(created.id)
            restoredProject = created
            restoredState = initialState
            restoredRatios = defaultRatios
        }

        self.currentProject = restoredProject
        self.appState = restoredState
        self.sectionHeightRatios = restoredRatios
        for index in self.appState.workspaces.indices {
            let workspace = self.appState.workspaces[index]
            let wsConfig = PhasmConfigLoader.load(projectRoot: workspace.rootURL)
            self.configs[workspace.id] = wsConfig
            self.appState.workspaces[index].tabLimit = wsConfig.tabLimit
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1360, height: 840),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Phasm"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.backgroundColor = PhasmColors.mainBackground

        super.init(window: window)
        window.delegate = self

        setupLayout()
        leftController.applySectionHeightRatios(sectionHeightRatios)
        window.setContentSize(NSSize(width: 1360, height: 840))
        window.center()

        applyTheme(activeConfig.theme)
        let targetWidth = max(PhasmDesign.defaultSidebarWidth, CGFloat(appState.sidebarWidth))
        leftItem.maximumThickness = max(540, targetWidth)
        startWatchersAndRefreshWorkspaces()
        syncAgentControlServices()
        hasFinishedInit = true
        syncUI()
        try? projectStore.setLastProjectID(currentProject.id)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        confirmTermination()
    }

    func windowWillClose(_ notification: Notification) {
        shutdownServices()
        saveStateImmediately()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        guard hasFinishedInit else { return }
        refreshActiveGitState()
        if let activeWorkspace = appState.activeWorkspace {
            refreshOpenDiffTabs(in: activeWorkspace)
        }
    }

    func confirmTermination() -> Bool {
        if hasConfirmedTermination {
            return true
        }

        let dirtyTabs = dirtyFileTabs()
        let alert = NSAlert()
        alert.messageText = "Quit Phasm?"

        if dirtyTabs.isEmpty {
            alert.informativeText = "Are you sure you want to quit Phasm?"
            alert.addButton(withTitle: "Quit")
            alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
            alert.hideAppIcon()

            guard alert.runModal() == .alertFirstButtonReturn else {
                return false
            }
        } else {
            let fileWord = dirtyTabs.count == 1 ? "file" : "files"
            alert.informativeText = "You have \(dirtyTabs.count) unsaved \(fileWord). Do you want to save your changes before quitting?"
            alert.addButton(withTitle: "Save & Quit")
            alert.addButton(withTitle: "Don't Save")
            alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
            alert.hideAppIcon()

            switch alert.runModal() {
            case .alertFirstButtonReturn:
                guard saveDirtyTabs(dirtyTabs) else {
                    return false
                }
            case .alertSecondButtonReturn:
                break
            default:
                return false
            }
        }

        hasConfirmedTermination = true
        saveStateImmediately()
        return true
    }

    func saveStateImmediately() {
        saveCurrentProjectNow(force: true)
    }

    func shutdownServices() {
        controlServer?.stop()
        controlServer = nil
        let fm = FileManager.default
        for url in temporaryHookSettingsURLs {
            try? fm.removeItem(at: url)
        }
        temporaryHookSettingsURLs.removeAll()
    }

    var isAgentControlEnabled: Bool {
        globalConfig.enableAgentControl || configs.values.contains(where: \.enableAgentControl)
    }

    func toggleClaudeCodeHooks(menuItem: NSMenuItem? = nil) {
        guard isAgentControlEnabled else { return }
        do {
            if ClaudeHooksInstaller.isInstalled() {
                try ClaudeHooksInstaller.uninstall()
                menuItem?.title = "Install Claude Code Hooks"
                menuItem?.state = .off
                showAlert(
                    title: "Claude Code Hooks Uninstalled",
                    message: "Removed Phasm hooks from \(ClaudeHooksInstaller.defaultSettingsURL.path)."
                )
            } else {
                guard let phasmPath = resolvePhasmCLIPath() else {
                    showAlert(
                        title: "Cannot Install Claude Code Hooks",
                        message: "Could not locate the phasm CLI binary next to the app executable.",
                        style: .warning
                    )
                    return
                }
                try ClaudeHooksInstaller.install(phasmExecutablePath: phasmPath)
                menuItem?.title = "Uninstall Claude Code Hooks"
                menuItem?.state = .off
                showAlert(
                    title: "Claude Code Hooks Installed",
                    message: "Added Phasm hooks to \(ClaudeHooksInstaller.defaultSettingsURL.path)."
                )
            }
        } catch {
            showErrorAlert(error)
        }
    }

    func toggleAntigravityHooks(menuItem: NSMenuItem? = nil) {
        guard isAgentControlEnabled else { return }
        do {
            if AgyHooksInstaller.isInstalled() {
                try AgyHooksInstaller.uninstall()
                menuItem?.title = "Install Antigravity Hooks"
                menuItem?.state = .off
                showAlert(
                    title: "Antigravity Hooks Uninstalled",
                    message: "Removed Phasm hooks from \(AgyHooksInstaller.defaultHooksURL.path)."
                )
            } else {
                guard let phasmPath = resolvePhasmCLIPath() else {
                    showAlert(
                        title: "Cannot Install Antigravity Hooks",
                        message: "Could not locate the phasm CLI binary next to the app executable.",
                        style: .warning
                    )
                    return
                }
                try AgyHooksInstaller.install(phasmExecutablePath: phasmPath)
                menuItem?.title = "Uninstall Antigravity Hooks"
                menuItem?.state = .off
                showAlert(
                    title: "Antigravity Hooks Installed",
                    message: "Added Phasm hooks to \(AgyHooksInstaller.defaultHooksURL.path)."
                )
            }
        } catch {
            showErrorAlert(error)
        }
    }

    func toggleCodexHooks(menuItem: NSMenuItem? = nil) {
        guard isAgentControlEnabled else { return }
        do {
            let hooksURL = CodexHooksInstaller.defaultHooksURL
            if CodexHooksInstaller.isInstalled(hooksURL: hooksURL) {
                try CodexHooksInstaller.uninstall(hooksURL: hooksURL)
                menuItem?.title = "Install Codex Hooks"
                menuItem?.state = .off
                showAlert(
                    title: "Codex Hooks Uninstalled",
                    message: "Removed Phasm hooks from \(hooksURL.path)."
                )
            } else {
                guard let phasmPath = resolvePhasmCLIPath() else {
                    showAlert(
                        title: "Cannot Install Codex Hooks",
                        message: "Could not locate the phasm CLI binary next to the app executable.",
                        style: .warning
                    )
                    return
                }
                try CodexHooksInstaller.install(hooksURL: hooksURL, phasmExecutablePath: phasmPath)
                menuItem?.title = "Uninstall Codex Hooks"
                menuItem?.state = .off
                showAlert(
                    title: "Codex Hooks Installed",
                    message: "Added Phasm hooks to \(hooksURL.path)."
                )
            }
        } catch {
            showErrorAlert(error)
        }
    }

    func toggleAgentHookFromOnboarding(_ provider: OnboardingAgentHookProvider) -> Result<Bool, Error> {
        if !isAgentControlEnabled {
            globalConfig.enableAgentControl = true
            syncAgentControlServices()
        }

        do {
            switch provider {
            case .claudeCode:
                if ClaudeHooksInstaller.isInstalled() {
                    try ClaudeHooksInstaller.uninstall()
                    return .success(false)
                }
                guard let phasmPath = resolvePhasmCLIPath() else {
                    return .failure(NSError(
                        domain: "PhasmOnboardingHooks",
                        code: 1,
                        userInfo: [NSLocalizedDescriptionKey: "Could not locate the phasm CLI binary next to the app executable."]
                    ))
                }
                try ClaudeHooksInstaller.install(phasmExecutablePath: phasmPath)
                return .success(true)

            case .codex:
                let hooksURL = CodexHooksInstaller.defaultHooksURL
                if CodexHooksInstaller.isInstalled(hooksURL: hooksURL) {
                    try CodexHooksInstaller.uninstall(hooksURL: hooksURL)
                    return .success(false)
                }
                guard let phasmPath = resolvePhasmCLIPath() else {
                    return .failure(NSError(
                        domain: "PhasmOnboardingHooks",
                        code: 1,
                        userInfo: [NSLocalizedDescriptionKey: "Could not locate the phasm CLI binary next to the app executable."]
                    ))
                }
                try CodexHooksInstaller.install(hooksURL: hooksURL, phasmExecutablePath: phasmPath)
                return .success(true)

            case .antigravity:
                if AgyHooksInstaller.isInstalled() {
                    try AgyHooksInstaller.uninstall()
                    return .success(false)
                }
                guard let phasmPath = resolvePhasmCLIPath() else {
                    return .failure(NSError(
                        domain: "PhasmOnboardingHooks",
                        code: 1,
                        userInfo: [NSLocalizedDescriptionKey: "Could not locate the phasm CLI binary next to the app executable."]
                    ))
                }
                try AgyHooksInstaller.install(phasmExecutablePath: phasmPath)
                return .success(true)
            }
        } catch {
            return .failure(error)
        }
    }

    func pluginAgentsWithHooks() -> [AgentPreset] {
        activeConfig.agents.filter {
            $0.installHooksCommand != nil || $0.uninstallHooksCommand != nil
        }
    }

    func runPluginAgentHooks(agent: AgentPreset, install: Bool) {
        guard isAgentControlEnabled else { return }
        guard let command = install ? agent.installHooksCommand : agent.uninstallHooksCommand else { return }
        let workspaceRoot = appState.activeWorkspace?.rootURL
        let socketPath = controlServer?.socketURL.path
        let cliPath = resolvePhasmCLIPath()

        Task {
            do {
                let result = try await PluginActionService.runHookCommand(
                    command,
                    agent: agent,
                    workspaceRoot: workspaceRoot,
                    socketPath: socketPath,
                    cliPath: cliPath
                )
                await MainActor.run {
                    let actionWord = install ? "Installed" : "Uninstalled"
                    let output = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
                    let message = output.isEmpty
                        ? "\(agent.name) hooks \(actionWord.lowercased()) successfully."
                        : output
                    self.showAlert(title: "\(agent.name) Hooks \(actionWord)", message: message)
                }
            } catch {
                await MainActor.run {
                    let actionWord = install ? "Install" : "Uninstall"
                    self.showAlert(
                        title: "Failed to \(actionWord) \(agent.name) Hooks",
                        message: error.localizedDescription,
                        style: .warning
                    )
                }
            }
        }
    }

    private func syncAgentControlServices() {
        guard isAgentControlEnabled else {
            controlServer?.stop()
            controlServer = nil
            return
        }

        notificationManager.onSelectTerminal = { [weak self] workspaceID, tabID in
            self?.focusTerminalWork(workspaceID: workspaceID, tabID: tabID)
            self?.window?.makeKeyAndOrderFront(nil)
        }
        notificationManager.activateIfSupported()

        guard controlServer == nil else { return }
        let server = ControlSocketServer { [weak self] request in
            await MainActor.run {
                guard let self else {
                    return ControlResponse.failure("app shutting down")
                }
                return self.handleControlRequest(request)
            }
        }
        do {
            try server.start()
            controlServer = server
        } catch {
            controlServer = nil
        }
    }

    private func resolvePhasmCLIPath() -> String? {
        if let execURL = Bundle.main.executableURL {
            let candidate = execURL.deletingLastPathComponent().appendingPathComponent("phasm")
            if FileManager.default.isExecutableFile(atPath: candidate.path) {
                return candidate.path
            }
        }
        if let firstArg = CommandLine.arguments.first {
            let execURL = URL(fileURLWithPath: firstArg).standardizedFileURL
            let candidate = execURL.deletingLastPathComponent().appendingPathComponent("phasm")
            if FileManager.default.isExecutableFile(atPath: candidate.path) {
                return candidate.path
            }
        }
        return nil
    }

    private func terminalControlEnvironment(
        for workspace: WorkspaceContext,
        session: TerminalSession
    ) -> [String: String] {
        guard isAgentControlEnabled, let socketPath = controlServer?.socketURL.path else {
            return [:]
        }

        var env: [String: String] = [
            "PHASM_SOCKET": socketPath,
            "PHASM_SESSION_ID": session.id.uuidString,
            "PHASM_WORKSPACE_ID": workspace.id.uuidString,
        ]

        if let phasmPath = resolvePhasmCLIPath() {
            let binDir = URL(fileURLWithPath: phasmPath).deletingLastPathComponent().path
            let existingPath = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
            let pathComponents = existingPath.split(separator: ":").map(String.init)
            if !pathComponents.contains(binDir) {
                env["PATH"] = "\(binDir):\(existingPath)"
            }
        }

        return env
    }

    private func writeClaudeHookSettings(sessionID: UUID, phasmPath: String) -> URL? {
        guard let data = try? ClaudeHooksConfig.settingsJSONData(
            phasmExecutablePath: phasmPath,
            sessionID: sessionID,
            socketPath: controlServer?.socketURL.path
        ) else {
            return nil
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("phasm-claude-hooks-\(sessionID.uuidString).json", isDirectory: false)
        do {
            try data.write(to: url, options: .atomic)
            temporaryHookSettingsURLs.append(url)
            return url
        } catch {
            return nil
        }
    }

    private func handleControlRequest(_ request: ControlRequest) -> ControlResponse {
        switch request {
        case .event(let event):
            let transition: (workspaceID: UUID, tabID: UUID, previousStatus: AgentSessionStatus, newStatus: AgentSessionStatus)?
            if let sessionID = event.sessionID {
                transition = appState.applyAgentEvent(event, matchingSessionID: sessionID)
            } else if let cwd = event.cwd {
                transition = appState.applyAgentEvent(event, matchingCWD: cwd, preferredAgentHint: "codex")
            } else {
                transition = nil
            }
            guard let transition else {
                return .failure("unknown session_id")
            }

            let isFocused = NSApp.isActive
                && appState.activeWorkspaceID == transition.workspaceID
                && appState.activeWorkspace?.activeTab?.id == transition.tabID

            let shouldNotify = !isFocused
                && transition.previousStatus != transition.newStatus
                && (transition.newStatus == .needsInput || transition.newStatus == .done || transition.newStatus == .error)

            if shouldNotify {
                let work = appState.allTerminalWorks().first { $0.tabID == transition.tabID }
                let terminalTitle = work?.session.title ?? "Agent"
                let notifTitle: String
                let notifBody: String?
                switch transition.newStatus {
                case .needsInput:
                    notifTitle = "\(terminalTitle) needs input"
                    notifBody = work?.session.agentState.attentionReason ?? work?.session.agentState.currentTask
                case .done:
                    notifTitle = "\(terminalTitle) finished"
                    notifBody = work?.session.agentState.currentTask
                case .error:
                    notifTitle = "\(terminalTitle) encountered an error"
                    notifBody = work?.session.agentState.attentionReason ?? work?.session.agentState.currentTask
                case .idle, .working:
                    notifTitle = terminalTitle
                    notifBody = nil
                }
                notificationManager.post(
                    title: notifTitle,
                    body: notifBody,
                    workspaceID: transition.workspaceID,
                    tabID: transition.tabID
                )
            }

            syncUI()
            return .success

        case .open(let path, let line, let column, let sessionID):
            let fileURL = URL(fileURLWithPath: path).standardizedFileURL
            guard let workspaceID = resolveWorkspaceID(forFileURL: fileURL, sessionID: sessionID) else {
                return .failure("no workspace available")
            }
            appState.selectWorkspace(id: workspaceID)
            appState.updateWorkspace(id: workspaceID) { context in
                _ = context.openFile(fileURL, line: line, column: column)
            }
            applyTheme(activeConfig.theme)
            syncUI()
            NSApp.activate(ignoringOtherApps: true)
            window?.makeKeyAndOrderFront(nil)
            return .success

        case .diff(let path, let sessionID):
            let fileURL = URL(fileURLWithPath: path).standardizedFileURL
            guard let workspaceID = resolveWorkspaceID(forFileURL: fileURL, sessionID: sessionID) else {
                return .failure("no workspace available")
            }
            appState.selectWorkspace(id: workspaceID)
            var createdTab: MainTabItem?
            appState.updateWorkspace(id: workspaceID) { context in
                createdTab = context.openDiff(fileURL, staged: false)
            }
            applyTheme(activeConfig.theme)
            syncUI()
            if let createdTab {
                loadDiff(for: createdTab, in: workspaceID)
            }
            NSApp.activate(ignoringOtherApps: true)
            window?.makeKeyAndOrderFront(nil)
            return .success

        case .notify(let sessionID, let title, let body):
            var workspaceID: UUID?
            var tabID: UUID?
            if let sessionID,
               let match = appState.allTerminalWorks().first(where: {
                   $0.session.id == sessionID
                       || $0.tabID == sessionID
                       || $0.session.splitRoot.leafSessionIDs.contains(sessionID)
               }) {
                workspaceID = match.workspaceID
                tabID = match.tabID
            }
            notificationManager.post(
                title: title,
                body: body,
                workspaceID: workspaceID,
                tabID: tabID
            )
            return .success
        }
    }

    private func resolveWorkspaceID(forFileURL fileURL: URL, sessionID: UUID?) -> UUID? {
        if let sessionID, let wsID = appState.workspaceID(forSessionID: sessionID) {
            return wsID
        }
        let resolvedFilePath = fileURL.resolvingSymlinksInPath().path
        if let match = appState.workspaces.first(where: { ws in
            let rootPath = ws.rootURL.resolvingSymlinksInPath().path
            let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
            return resolvedFilePath == rootPath || resolvedFilePath.hasPrefix(prefix)
        }) {
            return match.id
        }
        return appState.activeWorkspaceID ?? appState.workspaces.first?.id
    }

    func jumpToNextAttentionTerminal() {
        guard isAgentControlEnabled else { return }
        let currentTabID = appState.activeWorkspace?.activeTab?.id
        guard let next = appState.nextAttentionTerminal(after: currentTabID) else {
            return
        }
        focusTerminalWork(workspaceID: next.workspaceID, tabID: next.tabID)
    }

    private func dirtyFileTabs(in workspaceID: UUID? = nil) -> [(workspaceID: UUID, tabID: UUID, fileURL: URL)] {
        var result: [(workspaceID: UUID, tabID: UUID, fileURL: URL)] = []
        var seenTabIDs = Set<UUID>()
        for workspace in appState.workspaces where workspaceID == nil || workspace.id == workspaceID {
            for group in workspace.mainPaneRoot.allTabGroups {
                for tab in group.tabs {
                    if case .file = tab.kind, tab.isDirty, let fileURL = tab.fileURL, seenTabIDs.insert(tab.id).inserted {
                        result.append((workspace.id, tab.id, fileURL))
                    }
                }
            }
        }
        return result
    }

    private func saveDirtyTabs(_ dirtyTabs: [(workspaceID: UUID, tabID: UUID, fileURL: URL)]) -> Bool {
        for item in dirtyTabs {
            guard let wsIndex = appState.workspaces.firstIndex(where: { $0.id == item.workspaceID }),
                  let content = mainAreaController.currentText(for: item.tabID)
            else { continue }

            do {
                try writeTabContent(content, to: item.fileURL, tabID: item.tabID, workspaceIndex: wsIndex)
            } catch {
                syncUI()
                showErrorAlert(error)
                return false
            }
        }
        syncUI()
        return true
    }

    private func writeTabContent(_ content: String, to fileURL: URL, tabID: UUID, workspaceIndex: Int) throws {
        appState.workspaces[workspaceIndex].agentTracker.recordEditorSave(for: fileURL)
        appState.workspaces[workspaceIndex].agentTracker.clearAgentTouch(for: fileURL)
        try content.write(to: fileURL, atomically: true, encoding: .utf8)
        appState.workspaces[workspaceIndex].markTabDirty(id: tabID, isDirty: false)
    }

    private var activeConfig: PhasmConfig {
        guard let wsID = appState.activeWorkspaceID else { return globalConfig }
        return configs[wsID] ?? globalConfig
    }

    func promptOpenProject() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Open"

        guard panel.runModal() == .OK, let url = panel.url else { return }
        openDroppedURLs([url])
    }

    func promptNewFile() {
        if appState.activeWorkspace == nil {
            let home = FileManager.default.homeDirectoryForCurrentUser
            _ = openOrSelectWorkspace(home, openDefaultTreeIfEmpty: false)
        }
        guard let workspace = appState.activeWorkspace else { return }

        guard let rawPath = PhasmNamePrompt.run(
            title: "New File",
            subtitle: workspace.name,
            placeholder: "filename.swift",
            confirmTitle: "Create",
            relativeTo: window
        ) else { return }

        let relativePath = rawPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !relativePath.isEmpty else { return }

        let targetURL = workspace.rootURL.appendingPathComponent(relativePath).standardizedFileURL
        let parentDir = targetURL.deletingLastPathComponent()
        do {
            appState.updateActiveWorkspace { context in
                context.agentTracker.recordEditorSave(for: targetURL)
            }
            try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: targetURL.path) {
                try Data().write(to: targetURL)
            }
            appState.updateActiveWorkspace { context in
                context.openFile(targetURL)
            }
            syncUI()
            if let tab = appState.activeWorkspace?.activeTab {
                mainAreaController.focusEditor(for: tab.id)
            }
            mainAreaController.refreshProjectTrees(in: workspace)
            refreshGitState(for: workspace.id)
        } catch {
            showErrorAlert(error)
        }
    }

    func openDroppedURLs(_ urls: [URL]) {
        guard !urls.isEmpty else { return }

        var directories: [URL] = []
        var filesToOpen: [URL] = []

        for rawURL in urls {
            let url = rawURL.standardizedFileURL
            let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? url.hasDirectoryPath
            if isDirectory {
                directories.append(url)
            } else {
                filesToOpen.append(url)
            }
        }

        for dirURL in directories {
            _ = openOrSelectWorkspace(dirURL, openDefaultTreeIfEmpty: true)
        }

        if !filesToOpen.isEmpty {
            if appState.activeWorkspace == nil, let parent = filesToOpen.first?.deletingLastPathComponent() {
                _ = openOrSelectWorkspace(parent, openDefaultTreeIfEmpty: false)
            }
            appState.updateActiveWorkspace { context in
                for fileURL in filesToOpen {
                    context.openFile(fileURL)
                }
            }
        }

        syncUI()
    }

    func showQuickOpen() {
        guard let workspace = appState.activeWorkspace else { return }
        let entries = ProjectFileIndex.collectFiles(
            in: workspace.rootURL,
            ignoredNames: Set(activeConfig.ignoredDirectories)
        )
        quickOpenController.show(
            mode: .projectFiles,
            relativeTo: window,
            rootURL: workspace.rootURL,
            entries: entries,
            recentAndAgentFiles: workspace.recentAndAgentFiles(),
            agentTouchedURLs: workspace.agentTracker.agentTouchedURLs
        )
    }

    func showRecentAndAgentFiles() {
        guard let workspace = appState.activeWorkspace else { return }
        quickOpenController.show(
            mode: .recentAndAgent,
            relativeTo: window,
            rootURL: workspace.rootURL,
            entries: [],
            recentAndAgentFiles: workspace.recentAndAgentFiles(),
            agentTouchedURLs: workspace.agentTracker.agentTouchedURLs
        )
    }

    func showFindInFiles() {
        guard let workspace = appState.activeWorkspace else { return }
        findInFilesController.show(
            relativeTo: window,
            rootURL: workspace.rootURL,
            ignoredDirectories: activeConfig.ignoredDirectories
        )
    }

    func showCommandPalette() {
        let workspace = appState.activeWorkspace
        let socketPath = controlServer?.socketURL.path
        let context: PluginActionContextData
        if let workspace,
           let editorContext = mainAreaController.activeEditorActionContext(in: workspace, socketPath: socketPath) {
            context = editorContext
        } else {
            context = PluginActionContextData(
                workspaceRoot: workspace?.rootURL,
                socketPath: socketPath
            )
        }

        var activeContexts: Set<PluginActionContext> = [.global]
        if context.fileURL != nil {
            activeContexts.insert(.editor)
        }
        let matching = activeConfig.actions.filter {
            $0.matches(contexts: activeContexts, fileURL: context.fileURL)
        }
        commandPaletteController.show(
            relativeTo: window,
            actions: matching,
            themes: availableThemePalettes,
            activeTheme: currentTheme
        )
    }

    private func runPluginActionFromPalette(_ action: PluginAction) {
        let workspace = appState.activeWorkspace
        let socketPath = controlServer?.socketURL.path
        let context: PluginActionContextData
        if let workspace,
           let editorContext = mainAreaController.activeEditorActionContext(in: workspace, socketPath: socketPath) {
            context = editorContext
        } else {
            context = PluginActionContextData(
                workspaceRoot: workspace?.rootURL,
                socketPath: socketPath
            )
        }
        runPluginAction(action, context: context)
    }

    private func runEditorPluginAction(editorTabID: UUID, action: PluginAction) {
        guard let workspace = appState.workspaces.first(where: { $0.mainPaneRoot.tab(withID: editorTabID) != nil }) else {
            return
        }
        let context = mainAreaController.editorActionContext(
            for: editorTabID,
            in: workspace,
            socketPath: controlServer?.socketURL.path
        ) ?? PluginActionContextData(
            workspaceRoot: workspace.rootURL,
            socketPath: controlServer?.socketURL.path
        )
        runPluginAction(action, context: context)
    }

    private func runFileTreePluginAction(_ action: PluginAction, targetURL: URL?) {
        let workspace = appState.activeWorkspace
        let context = PluginActionContextData(
            workspaceRoot: workspace?.rootURL,
            fileURL: targetURL,
            socketPath: controlServer?.socketURL.path
        )
        runPluginAction(action, context: context)
    }

    private func runPluginAction(_ action: PluginAction, context: PluginActionContextData) {
        if action.inTerminal {
            let cmd = PluginActionService.terminalCommand(for: action, context: context)
            if let workspace = appState.activeWorkspace,
               let tabID = workspace.preferredTerminalTabID() {
                _ = pasteTextToTerminal(cmd + "\n", tabID: tabID, in: workspace.id)
                return
            }

            if appState.activeWorkspace == nil {
                _ = openOrSelectWorkspace(
                    context.workspaceRoot ?? FileManager.default.homeDirectoryForCurrentUser,
                    openDefaultTreeIfEmpty: false
                )
            }
            guard let workspace = appState.activeWorkspace else { return }
            let session = TerminalSession(
                title: action.name,
                workingDirectory: context.workspaceRoot ?? workspace.rootURL,
                foregroundProcess: action.name,
                activity: .running,
                initialCommand: cmd
            )
            var createdTabID: UUID?
            appState.updateActiveWorkspace { ctx in
                let tab = ctx.openTerminal(session)
                createdTabID = tab.id
            }
            syncUI()
            if let createdTabID {
                mainAreaController.requestTerminalFocus(tabID: createdTabID, leafID: session.id)
            }
            return
        }

        Task {
            do {
                _ = try await PluginActionService.runBackground(action: action, context: context)
            } catch {
                await MainActor.run {
                    self.showAlert(
                        title: "Action Failed: \(action.name)",
                        message: error.localizedDescription,
                        style: .warning
                    )
                }
            }
        }
    }

    func saveActiveFile() {
        guard let workspace = appState.activeWorkspace else { return }
        mainAreaController.saveActiveDocument(in: workspace)
    }

    func closeActiveTab() {
        guard let workspace = appState.activeWorkspace else { return }
        if mainAreaController.isTerminalFirstResponder,
           let pair = mainAreaController.activeTerminalTabAndLeaf(in: workspace) {
            closeTerminalLeaf(tabID: pair.tabID, leafID: pair.leafID, requireConfirmation: true)
            return
        }
        guard let activeGroup = workspace.activeGroup,
              let activeTab = activeGroup.activeTab
        else { return }
        closeTab(groupID: activeGroup.id, tabID: activeTab.id)
    }

    func commitFromShortcut() {
        guard let workspace = appState.activeWorkspace else { return }
        if mainAreaController.isTerminalFirstResponder {
            mainAreaController.clearActiveTerminal(in: workspace)
            return
        }
        if !appState.isSidebarVisible || !appState.visibleSections.contains(.git) {
            appState.isSidebarVisible = true
            appState.visibleSections.insert(.git)
            appState.focusedSection = .git
            syncUI()
            leftController.focusCommitInput()
            return
        }
        leftController.submitCommitFromShortcut()
    }

    var canSendSelectionToAgent: Bool {
        guard let workspace = appState.activeWorkspace else { return false }
        return !mainAreaController.isTerminalFirstResponder && mainAreaController.canSendEditorSelection(in: workspace)
    }

    var canFormatActiveDocument: Bool {
        guard let workspace = appState.activeWorkspace else { return false }
        return !mainAreaController.isTerminalFirstResponder && mainAreaController.canFormatActiveDocument(in: workspace)
    }

    var canEditActiveDocument: Bool {
        canFormatActiveDocument
    }

    func toggleLineCommentInActiveEditor() {
        guard let workspace = appState.activeWorkspace, !mainAreaController.isTerminalFirstResponder else { return }
        mainAreaController.toggleLineComment(in: workspace)
    }

    func moveLinesInActiveEditor(_ direction: LineMoveDirection) {
        guard let workspace = appState.activeWorkspace, !mainAreaController.isTerminalFirstResponder else { return }
        mainAreaController.moveLines(direction, in: workspace)
    }

    func formatActiveDocument() {
        guard let workspace = appState.activeWorkspace,
              let tabID = mainAreaController.activeEditorTabID(in: workspace),
              let tab = workspace.mainPaneRoot.tab(withID: tabID),
              let fileURL = tab.fileURL,
              let content = mainAreaController.currentText(for: tabID)
        else { return }

        guard !formattingTabIDs.contains(tabID) else { return }

        let wsID = workspace.id
        let rootURL = workspace.rootURL
        let config = configs[wsID] ?? globalConfig

        guard let formatter = config.formatter(for: fileURL, forSave: false) else {
            let ext = fileURL.pathExtension.isEmpty ? fileURL.lastPathComponent : ".\(fileURL.pathExtension)"
            showAlert(
                title: "No Formatter Configured",
                message: "No formatter is configured for \(ext). Add a [[formatters]] entry in ~/.config/phasm/config.toml or .phasm.toml."
            )
            return
        }

        formattingTabIDs.insert(tabID)
        Task { @MainActor [weak self] in
            defer { self?.formattingTabIDs.remove(tabID) }
            do {
                let formatted = try await CLIFormatterService.format(
                    text: content,
                    fileURL: fileURL,
                    workspaceRoot: rootURL,
                    formatter: formatter
                )
                guard let self else { return }
                guard self.mainAreaController.currentText(for: tabID) == content else { return }
                if formatted != content {
                    self.mainAreaController.replaceBufferTextPreservingCursor(
                        for: tabID,
                        text: formatted,
                        markDirty: true
                    )
                }
            } catch {
                self?.showAlert(
                    title: "Formatter Failed (\(formatter.name))",
                    message: error.localizedDescription,
                    style: .warning
                )
            }
        }
    }

    func sendSelectionToAgent() {
        guard let workspace = appState.activeWorkspace,
              let reference = mainAreaController.activeEditorSelectionReference(in: workspace) else {
            return
        }
        guard let targetTabID = workspace.preferredTerminalTabID() else {
            showAlert(
                title: "No Open Terminal",
                message: "Open a terminal in this workspace before sending an editor selection to an agent."
            )
            return
        }
        _ = pasteTextToTerminal(reference, tabID: targetTabID, in: workspace.id)
    }

    private func sendEditorSelectionToTerminal(editorTabID: UUID, targetTerminalTabID: UUID) {
        guard let workspace = appState.workspaces.first(where: { $0.mainPaneRoot.tab(withID: editorTabID) != nil }),
              let reference = mainAreaController.editorSelectionReference(for: editorTabID, in: workspace) else {
            return
        }
        _ = pasteTextToTerminal(reference, tabID: targetTerminalTabID, in: workspace.id)
    }

    private func sendReferenceToTerminal(_ reference: String, targetTabID: UUID) {
        guard let workspace = appState.workspaces.first(where: { $0.mainPaneRoot.tab(withID: targetTabID) != nil })
            ?? appState.activeWorkspace else {
            return
        }
        _ = pasteTextToTerminal(reference, tabID: targetTabID, in: workspace.id)
    }

    private func sendFileURLsToTerminal(_ urls: [URL], fromTabID tabID: UUID? = nil, targetTerminalTabID: UUID) {
        let workspace = tabID.flatMap { id in
            appState.workspaces.first(where: { $0.mainPaneRoot.tab(withID: id) != nil })
        } ?? appState.workspaces.first(where: { $0.mainPaneRoot.tab(withID: targetTerminalTabID) != nil })
          ?? appState.activeWorkspace
        guard let workspace,
              let reference = InlineReviewFormatter.formatFileReferences(
                  fileURLs: urls,
                  workspaceRoot: workspace.rootURL
              ) else {
            return
        }
        _ = pasteTextToTerminal(reference, tabID: targetTerminalTabID, in: workspace.id)
    }

    private func revealFileInProjectTree(_ fileURL: URL, fromEditorTabID editorTabID: UUID) {
        guard let workspace = appState.workspaces.first(where: { $0.mainPaneRoot.tab(withID: editorTabID) != nil })
            ?? appState.activeWorkspace else {
            return
        }
        var treeTabID: UUID?
        appState.selectWorkspace(id: workspace.id)
        appState.updateWorkspace(id: workspace.id) { context in
            let treeTab = context.openProjectTree()
            treeTabID = treeTab.id
        }
        syncUI()
        if let treeTabID {
            mainAreaController.revealFile(at: fileURL, inProjectTreeTab: treeTabID)
        }
    }

    private func sendReviewCommentsToTerminal(targetTabID: UUID?) {
        guard let workspace = appState.activeWorkspace,
              let prompt = InlineReviewFormatter.formatReviewPrompt(comments: workspace.reviewComments) else {
            return
        }
        guard let resolvedTabID = targetTabID ?? workspace.preferredTerminalTabID() else {
            showAlert(
                title: "No Open Terminal",
                message: "Open a terminal in this workspace before sending review comments to an agent."
            )
            return
        }
        if pasteTextToTerminal(prompt, tabID: resolvedTabID, in: workspace.id) {
            appState.updateWorkspace(id: workspace.id) { context in
                context.clearReviewComments()
            }
            syncUI()
        }
    }

    var canNavigateDiffChanges: Bool {
        guard let workspace = appState.activeWorkspace else { return false }
        return !mainAreaController.isTerminalFirstResponder && mainAreaController.isShowingDiff(in: workspace)
    }

    func nextDiffChange() {
        guard let workspace = appState.activeWorkspace, canNavigateDiffChanges else { return }
        mainAreaController.selectNextDiffHunk(in: workspace)
        syncUI()
    }

    func previousDiffChange() {
        guard let workspace = appState.activeWorkspace, canNavigateDiffChanges else { return }
        mainAreaController.selectPreviousDiffHunk(in: workspace)
        syncUI()
    }

    func newTerminalTabFromShortcut() {
        addTerminalSession()
    }

    func splitTerminalFromShortcut(axis: TerminalSplitAxis) {
        splitActiveTerminal(axis: axis)
    }

    func openProjectTreeInActiveWorkspace() {
        if appState.activeWorkspace == nil {
            _ = openOrSelectWorkspace(FileManager.default.homeDirectoryForCurrentUser, openDefaultTreeIfEmpty: false)
        }
        appState.updateActiveWorkspace { context in
            _ = context.openProjectTree()
        }
        syncUI()
    }

    func toggleSidebar(section: SidebarSection?) {
        appState.toggleSidebar(section: section)
        syncUI()
        if appState.isSidebarVisible && appState.visibleSections.contains(.git) && (section == .git || section == nil) {
            refreshActiveGitState()
        }
    }

    func splitActiveMainGroup(axis: TerminalSplitAxis) {
        guard let workspace = appState.activeWorkspace else { return }
        appState.updateActiveWorkspace { context in
            _ = context.splitGroup(id: workspace.activeGroupID, axis: axis)
        }
        syncUI()
    }

    private func openOrSelectWorkspace(_ url: URL, openDefaultTreeIfEmpty: Bool) -> WorkspaceContext {
        let normalized = url.standardizedFileURL
        let context = appState.addOrSelectWorkspace(rootURL: normalized)
        let wsConfig = PhasmConfigLoader.load(projectRoot: context.rootURL)
        configs[context.id] = wsConfig
        appState.updateWorkspace(id: context.id) { ws in
            ws.tabLimit = wsConfig.tabLimit
        }

        if context.id == appState.activeWorkspaceID {
            applyTheme(wsConfig.theme)
        }

        if openDefaultTreeIfEmpty {
            let hasAnyTabs = context.mainPaneRoot.allTabGroups.contains { !$0.tabs.isEmpty }
            if !hasAnyTabs {
                appState.updateWorkspace(id: context.id) { ws in
                    _ = ws.openProjectTree()
                }
            }
        }

        startWatcherIfNeeded(for: context.id, rootURL: context.rootURL)
        refreshGitState(for: context.id)
        syncAgentControlServices()
        return appState.workspaces.first(where: { $0.id == context.id }) ?? context
    }

    private func closeWorkspace(id workspaceID: UUID) {
        guard confirmCloseWorkspace(id: workspaceID) else { return }
        if let watcher = fileWatchers.removeValue(forKey: workspaceID) {
            watcher.stop()
        }
        if let workspace = appState.workspaces.first(where: { $0.id == workspaceID }) {
            for group in workspace.mainPaneRoot.allTabGroups {
                for tab in group.tabs {
                    diffCache.removeValue(forKey: tab.id)
                }
            }
        }
        gitStatuses.removeValue(forKey: workspaceID)
        gitBranches.removeValue(forKey: workspaceID)
        gitStashes.removeValue(forKey: workspaceID)
        busyGitRemoteWorkspaces.remove(workspaceID)
        gitRefreshGenerations.removeValue(forKey: workspaceID)
        configs.removeValue(forKey: workspaceID)
        appState.removeWorkspace(id: workspaceID)
        applyTheme(activeConfig.theme)
        syncUI()
    }

    private func selectWorkspace(id workspaceID: UUID) {
        appState.selectWorkspace(id: workspaceID)
        applyTheme(activeConfig.theme)
        syncUI()
        refreshGitState(for: workspaceID)
    }

    var currentTheme: PhasmTheme {
        activeConfig.theme
    }

    var availableThemePalettes: [PhasmColorPalette] {
        activeConfig.availableThemes()
    }

    func showOnboarding() {
        guard onboardingController == nil else {
            onboardingController?.window?.makeKeyAndOrderFront(nil)
            return
        }
        let controller = OnboardingSheetController(
            currentTheme: currentTheme,
            availablePalettes: availableThemePalettes
        )
        controller.onSelectTheme = { [weak self] theme in
            self?.selectTheme(theme)
        }
        controller.onToggleAgentHook = { [weak self] provider in
            guard let self else {
                return .failure(NSError(
                    domain: "PhasmOnboardingHooks",
                    code: 2,
                    userInfo: [NSLocalizedDescriptionKey: "Window controller is no longer available."]
                ))
            }
            return self.toggleAgentHookFromOnboarding(provider)
        }
        controller.onOpenFolder = { [weak self] in
            self?.promptOpenProject()
        }
        controller.onDismiss = { [weak self] in
            self?.onboardingController = nil
        }
        onboardingController = controller
        controller.present(relativeTo: window)
    }

    func showKeymaps() {
        guard keymapsController == nil else {
            keymapsController?.window?.makeKeyAndOrderFront(nil)
            return
        }
        let controller = KeymapsWindowController()
        controller.onDismiss = { [weak self] in
            self?.keymapsController = nil
        }
        keymapsController = controller
        controller.present(relativeTo: window)
    }

    func selectTheme(_ theme: PhasmTheme) {
        globalConfig.theme = theme
        for workspaceID in Array(configs.keys) {
            configs[workspaceID]?.theme = theme
        }
        applyTheme(theme)
        syncUI()
    }

    private func applyTheme(_ theme: PhasmTheme) {
        let palette = activeConfig.resolvePalette(for: theme)
        PhasmColors.activePalette = palette

        switch theme {
        case .system:
            NSApp.appearance = nil
        case .dark:
            NSApp.appearance = NSAppearance(named: .darkAqua)
        case .light:
            NSApp.appearance = NSAppearance(named: .aqua)
        case .ghostty, .preset:
            if let palette {
                NSApp.appearance = NSAppearance(named: palette.appearance == .dark ? .darkAqua : .aqua)
            } else {
                NSApp.appearance = nil
            }
        }

        window?.appearance = NSApp.appearance

        TerminalControllerPool.shared.applyTheme(theme, palette: palette)
        if let window {
            window.backgroundColor = PhasmColors.mainBackground.resolvedColor(for: window.effectiveAppearance)
        }
        mainAreaController.refreshTheme(theme: theme, palette: palette)
        refreshPhasmThemeHierarchy(in: window?.contentView)
        onboardingController?.updateSelectedTheme(theme)
        keymapsController?.refreshTheme()
    }

    private func applyConfiguredSidebarWidth() {
        let splitView = splitViewController.splitView
        splitView.layoutSubtreeIfNeeded()
        guard splitView.bounds.width > 400 else { return }
        if appState.isSidebarVisible {
            let targetWidth = max(PhasmDesign.defaultSidebarWidth, CGFloat(appState.sidebarWidth))
            leftItem.maximumThickness = max(540, targetWidth)
            splitView.setPosition(targetWidth, ofDividerAt: 0)
        }
    }

    private func startWatchersAndRefreshWorkspaces() {
        for workspace in appState.workspaces {
            guard FileManager.default.fileExists(atPath: workspace.rootURL.path) else { continue }
            startWatcherIfNeeded(for: workspace.id, rootURL: workspace.rootURL)
            refreshGitState(for: workspace.id)
            refreshOpenDiffTabs(in: workspace)
        }
    }

    private func scheduleProjectSave() {
        guard hasFinishedInit else { return }
        pendingSaveWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.saveCurrentProjectNow(force: false)
        }
        pendingSaveWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: item)
    }

    private func saveCurrentProjectNow(force: Bool) {
        pendingSaveWorkItem?.cancel()
        pendingSaveWorkItem = nil

        let snapshot = PhasmProject.snapshot(
            id: currentProject.id,
            name: currentProject.name,
            appState: appState,
            sectionHeightRatios: sectionHeightRatios,
            updatedAt: Date()
        )

        if !force && snapshot.hasSameLayout(as: currentProject) {
            return
        }

        currentProject = snapshot
        try? projectStore.saveProject(snapshot)
        try? projectStore.setLastProjectID(snapshot.id)
    }

    private func switchToProject(id: UUID) {
        guard id != currentProject.id else { return }
        saveCurrentProjectNow(force: true)
        guard let target = projectStore.loadProject(id: id) else { return }
        applyLoadedProject(target)
    }

    private func applyLoadedProject(_ project: PhasmProject) {
        for watcher in fileWatchers.values {
            watcher.stop()
        }
        fileWatchers.removeAll()
        gitStatuses.removeAll()
        gitBranches.removeAll()
        gitStashes.removeAll()
        busyGitRemoteWorkspaces.removeAll()
        gitRefreshGenerations.removeAll()
        configs.removeAll()
        diffCache.removeAll()

        mainAreaController.tearDownAll()

        let restored = project.restoreAppState()
        currentProject = project
        appState = restored.appState
        sectionHeightRatios = restored.sectionHeightRatios
        for index in appState.workspaces.indices {
            let workspace = appState.workspaces[index]
            let wsConfig = PhasmConfigLoader.load(projectRoot: workspace.rootURL)
            configs[workspace.id] = wsConfig
            appState.workspaces[index].tabLimit = wsConfig.tabLimit
        }

        try? projectStore.setLastProjectID(project.id)
        applyTheme(activeConfig.theme)
        leftController.applySectionHeightRatios(sectionHeightRatios)
        applyConfiguredSidebarWidth()
        startWatchersAndRefreshWorkspaces()
        syncAgentControlServices()
        syncUI()
    }

    private func newProjectPrompt() {
        let alert = NSAlert()
        alert.messageText = "New Project"
        alert.informativeText = "Enter a name for the new project:"
        alert.addButton(withTitle: "Create")
        alert.addButton(withTitle: "Cancel")

        let existingCount = projectStore.listProjects().count
        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        input.stringValue = "Project \(existingCount + 1)"
        alert.accessoryView = input
        alert.window.initialFirstResponder = input
        alert.hideAppIcon()

        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let trimmed = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let projectName = trimmed.isEmpty ? "Project \(existingCount + 1)" : trimmed

        saveCurrentProjectNow(force: true)

        let newState = AppWorkspaceState(
            workspaces: [],
            activeWorkspaceID: nil,
            isSidebarVisible: true,
            visibleSections: Set(SidebarSection.allCases),
            focusedSection: .workspaces,
            sidebarWidth: appState.sidebarWidth
        )
        let newProject = PhasmProject.snapshot(
            name: projectName,
            appState: newState,
            sectionHeightRatios: sectionHeightRatios
        )
        try? projectStore.saveProject(newProject)
        applyLoadedProject(newProject)
    }

    private func renameCurrentProjectPrompt() {
        let alert = NSAlert()
        alert.messageText = "Rename Project"
        alert.informativeText = "Enter a new name for \"\(currentProject.name)\":"
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")

        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        input.stringValue = currentProject.name
        alert.accessoryView = input
        alert.window.initialFirstResponder = input
        alert.hideAppIcon()

        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let trimmed = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != currentProject.name else { return }

        currentProject.name = trimmed
        saveCurrentProjectNow(force: true)
        syncUI()
    }

    private func deleteCurrentProject() {
        let allProjects = projectStore.listProjects()
        guard allProjects.count > 1 else { return }

        let deletedID = currentProject.id
        try? projectStore.deleteProject(id: deletedID)

        let remaining = projectStore.listProjects()
        guard let nextProject = remaining.first else { return }
        applyLoadedProject(nextProject)
    }

    private func startWatcherIfNeeded(for workspaceID: UUID, rootURL: URL) {
        guard FileWatcher.shouldWatchRoot(rootURL) else { return }
        guard fileWatchers[workspaceID] == nil else { return }
        let watcher = FileWatcher(
            rootURL: rootURL,
            debounceInterval: 0.15,
            onGitMetadataChange: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.handleGitMetadataChange(in: workspaceID)
                }
            },
            onChange: { [weak self] changedURLs in
                Task { @MainActor [weak self] in
                    self?.handleWatchedChanges(changedURLs, in: workspaceID)
                }
            }
        )
        watcher.start()
        fileWatchers[workspaceID] = watcher
    }

    private func handleGitMetadataChange(in workspaceID: UUID) {
        refreshGitState(for: workspaceID)
        if let workspace = appState.workspaces.first(where: { $0.id == workspaceID }) {
            refreshOpenDiffTabs(in: workspace)
        }
    }

    private func handleWatchedChanges(_ urls: [URL], in workspaceID: UUID) {
        var reloadPairs: [(tabID: UUID, content: String)] = []
        appState.updateWorkspace(id: workspaceID) { context in
            for url in urls {
                let action = context.applyExternalFileChange(at: url)
                if case .autoReload(let tabID) = action,
                   let content = self.readFileText(at: url) {
                    reloadPairs.append((tabID, content))
                }
            }
        }
        for pair in reloadPairs {
            mainAreaController.reloadBuffer(for: pair.tabID, content: pair.content)
        }
        if let workspace = appState.workspaces.first(where: { $0.id == workspaceID }) {
            mainAreaController.refreshProjectTrees(in: workspace)
            refreshOpenDiffTabs(in: workspace)
        }
        syncUI()
        refreshGitState(for: workspaceID)
    }

    private func setupLayout() {
        splitViewController.addSplitViewItem(leftItem)
        splitViewController.addSplitViewItem(mainItem)

        wireCallbacks()

        let root = RootContainerViewController(
            toolRail: toolRail,
            splitViewController: splitViewController
        )
        root.onDropURLs = { [weak self] urls in
            self?.openDroppedURLs(urls)
        }
        root.onFirstAppear = { [weak self] in
            self?.applyConfiguredSidebarWidth()
        }
        rootController = root
        window?.contentViewController = root
    }

    private func wireCallbacks() {
        toolRail.onToggleSidebar = { [weak self] in
            self?.toggleSidebar(section: nil)
        }
        toolRail.onNewTerminal = { [weak self] in
            self?.addTerminalSession()
        }
        toolRail.onLaunchAgent = { [weak self] preset in
            self?.launchAgent(preset)
        }
        toolRail.onNewFile = { [weak self] in
            self?.promptNewFile()
        }
        toolRail.onOpenWorkspaceFolder = { [weak self] in
            self?.promptOpenProject()
        }
        toolRail.onProject = { [weak self] in
            self?.openProjectTreeInActiveWorkspace()
        }
        toolRail.onWorkspaces = { [weak self] in
            self?.toggleSidebar(section: .workspaces)
        }
        toolRail.onTerminals = { [weak self] in
            self?.toggleSidebar(section: .terminals)
        }
        toolRail.onGit = { [weak self] in
            self?.toggleSidebar(section: .git)
        }
        toolRail.onSearch = { [weak self] in
            self?.showFindInFiles()
        }

        splitViewController.onSidebarWidthChanged = { [weak self] width in
            guard let self, self.hasFinishedInit, self.appState.isSidebarVisible else { return }
            guard abs(self.appState.sidebarWidth - width) >= 1 else { return }
            self.appState.sidebarWidth = width
            self.scheduleProjectSave()
        }

        leftController.onFocusSection = { [weak self] section in
            guard let self, self.appState.focusedSection != section else { return }
            self.appState.focusedSection = section
            self.syncUI()
        }
        leftController.onSelectProject = { [weak self] projectID in
            self?.switchToProject(id: projectID)
        }
        leftController.onNewProject = { [weak self] in
            self?.newProjectPrompt()
        }
        leftController.onRenameProject = { [weak self] in
            self?.renameCurrentProjectPrompt()
        }
        leftController.onDeleteProject = { [weak self] in
            self?.deleteCurrentProject()
        }
        leftController.onOpenWorkspaceFolder = { [weak self] in
            self?.promptOpenProject()
        }
        leftController.onSectionRatiosChanged = { [weak self] ratios in
            guard let self else { return }
            self.sectionHeightRatios = ratios
            self.scheduleProjectSave()
        }
        leftController.onSelectWorkspace = { [weak self] workspaceID in
            self?.selectWorkspace(id: workspaceID)
        }
        leftController.onCloseWorkspace = { [weak self] workspaceID in
            self?.closeWorkspace(id: workspaceID)
        }
        leftController.onFocusTerminalWork = { [weak self] workspaceID, tabID in
            self?.focusTerminalWork(workspaceID: workspaceID, tabID: tabID)
        }
        leftController.onCloseTerminalWork = { [weak self] workspaceID, tabID in
            self?.closeTerminalWork(workspaceID: workspaceID, tabID: tabID)
        }
        leftController.onOpenDiff = { [weak self] url, staged in
            guard let self, let wsID = self.appState.activeWorkspaceID else { return }
            var createdTab: MainTabItem?
            self.appState.updateActiveWorkspace { context in
                createdTab = context.openDiff(url, staged: staged)
            }
            self.syncUI()
            if let createdTab {
                self.loadDiff(for: createdTab, in: wsID)
            }
        }
        leftController.onOpenFile = { [weak self] url in
            self?.appState.updateActiveWorkspace { context in
                context.openFile(url)
            }
            self?.syncUI()
        }
        leftController.openTerminalTargetsProvider = { [weak self] in
            guard let workspace = self?.appState.activeWorkspace else { return [] }
            return workspace.terminalTabs().map { (tabID: $0.id, title: $0.title) }
        }
        leftController.onSendFileToTerminal = { [weak self] fileURL, targetTerminalTabID in
            self?.sendFileURLsToTerminal([fileURL], targetTerminalTabID: targetTerminalTabID)
        }
        leftController.onStagePath = { [weak self] path in
            self?.runGitMutation(failureTitle: "Stage Failed") { repoURL, service in
                try await service.stage(in: repoURL, path: path)
            }
        }
        leftController.onUnstagePath = { [weak self] path in
            self?.runGitMutation(failureTitle: "Unstage Failed") { repoURL, service in
                try await service.unstage(in: repoURL, path: path)
            }
        }
        leftController.onDiscardPath = { [weak self] path, isUntracked in
            self?.runGitMutation(failureTitle: "Discard Failed") { repoURL, service in
                try await service.discard(in: repoURL, path: path, isUntracked: isUntracked)
            }
        }
        leftController.onCommit = { [weak self] message in
            self?.performCommit(message: message)
        }
        leftController.onSwitchBranch = { [weak self] branch in
            self?.runGitMutation(failureTitle: "Switch Branch Failed") { repoURL, service in
                try await service.switchBranch(in: repoURL, name: branch)
            }
        }
        leftController.onNewBranch = { [weak self] in
            self?.promptNewBranch()
        }
        leftController.onFetch = { [weak self] in
            self?.gitFetch()
        }
        leftController.onPull = { [weak self] in
            self?.gitPull()
        }
        leftController.onPush = { [weak self] in
            self?.gitPush()
        }
        leftController.onStageAll = { [weak self] in
            self?.gitStageAll()
        }
        leftController.onUnstageAll = { [weak self] in
            self?.gitUnstageAll()
        }
        leftController.onStashChanges = { [weak self] in
            self?.promptStashChanges()
        }
        leftController.onPopStash = { [weak self] reference in
            self?.gitPopStash(reference: reference)
        }
        leftController.onApplyStash = { [weak self] reference in
            self?.gitApplyStash(reference: reference)
        }
        leftController.onDropStash = { [weak self] reference in
            self?.gitDropStash(reference: reference)
        }

        mainAreaController.onActivateGroup = { [weak self] groupID in
            guard let self else { return }
            guard self.appState.activeWorkspace?.activeGroupID != groupID else { return }
            self.appState.updateActiveWorkspace { $0.activeGroupID = groupID }
            self.syncUI()
        }
        mainAreaController.onSelectTab = { [weak self] groupID, tabID in
            guard let self, let wsID = self.appState.activeWorkspaceID else { return }
            self.appState.updateActiveWorkspace { context in
                _ = context.selectTab(id: tabID, inGroup: groupID)
            }
            self.clearTerminalBell(tabID: tabID, syncAfter: false)
            _ = self.appState.clearDoneAgentStatus(tabID: tabID)
            self.syncUI()
            if let tab = self.appState.activeWorkspace?.mainPaneRoot.tab(withID: tabID) {
                switch tab.kind {
                case .diff:
                    self.loadDiff(for: tab, in: wsID)
                case .terminal:
                    self.mainAreaController.focusActiveTerminal(in: self.appState.activeWorkspace!)
                case .file, .projectTree:
                    break
                }
            }
        }
        mainAreaController.onCloseTab = { [weak self] groupID, tabID in
            self?.closeTab(groupID: groupID, tabID: tabID)
        }
        mainAreaController.onMoveTab = { [weak self] tabID, sourceGroupID, targetGroupID, targetIndex in
            guard let self else { return }
            self.appState.updateActiveWorkspace { context in
                _ = context.moveTab(id: tabID, from: sourceGroupID, to: targetGroupID, at: targetIndex)
            }
            self.syncUI()
        }
        mainAreaController.onSplitGroup = { [weak self] groupID, axis in
            self?.appState.updateActiveWorkspace { context in
                _ = context.splitGroup(id: groupID, axis: axis)
            }
            self?.syncUI()
        }
        mainAreaController.onNewFile = { [weak self] in
            self?.promptNewFile()
        }
        mainAreaController.onNewTerminal = { [weak self] in
            self?.addTerminalSession()
        }
        mainAreaController.onLaunchAgent = { [weak self] preset in
            self?.launchAgent(preset)
        }
        mainAreaController.onOpenWorkspaceFolder = { [weak self] in
            self?.promptOpenProject()
        }
        mainAreaController.onQuickOpen = { [weak self] in
            self?.showQuickOpen()
        }
        mainAreaController.onOpenFile = { [weak self] url in
            self?.appState.updateActiveWorkspace { context in
                context.openFile(url)
            }
            self?.syncUI()
        }
        mainAreaController.onOpenInTerminal = { [weak self] directoryURL in
            self?.addTerminalSession(workingDirectory: directoryURL)
        }
        mainAreaController.onWillMutateFileTreePaths = { [weak self] urls in
            self?.recordUserFileMutations(urls)
        }
        mainAreaController.onDidRenameFileTreeItem = { [weak self] oldURL, newURL in
            self?.handleFileTreeRenamedItem(from: oldURL, to: newURL)
        }
        mainAreaController.onDidDeleteFileTreeItems = { [weak self] urls in
            self?.handleFileTreeDeletedItems(at: urls)
        }
        mainAreaController.onMarkDirty = { [weak self] tabID, isDirty in
            self?.updateTabAcrossWorkspaces(tabID: tabID) { context in
                context.markTabDirty(id: tabID, isDirty: isDirty)
            }
            self?.syncUI()
        }
        mainAreaController.onSaveTab = { [weak self] tabID, content in
            self?.saveTab(id: tabID, content: content)
        }
        mainAreaController.onReloadExternalChange = { [weak self] tabID in
            self?.reloadExternalChange(tabID: tabID)
        }
        mainAreaController.onKeepLocalChanges = { [weak self] tabID in
            self?.updateTabAcrossWorkspaces(tabID: tabID) { context in
                context.clearExternalUpdate(id: tabID)
            }
            self?.syncUI()
        }
        mainAreaController.onEditorTabCreated = { [weak self] tabID in
            self?.refreshGitGutter(for: tabID)
        }
        mainAreaController.terminalTargetsProvider = { [weak self] editorTabID in
            guard let self,
                  let workspace = self.appState.workspaces.first(where: { $0.mainPaneRoot.tab(withID: editorTabID) != nil }) else {
                return []
            }
            return workspace.terminalTabs().map { (tabID: $0.id, title: $0.title) }
        }
        mainAreaController.onSendEditorSelectionToTerminal = { [weak self] editorTabID, targetTerminalTabID in
            self?.sendEditorSelectionToTerminal(editorTabID: editorTabID, targetTerminalTabID: targetTerminalTabID)
        }
        mainAreaController.onSendFileTreeURLsToTerminal = { [weak self] treeTabID, urls, targetTerminalTabID in
            self?.sendFileURLsToTerminal(urls, fromTabID: treeTabID, targetTerminalTabID: targetTerminalTabID)
        }
        mainAreaController.onRevealFileInProjectTree = { [weak self] editorTabID, fileURL in
            self?.revealFileInProjectTree(fileURL, fromEditorTabID: editorTabID)
        }
        mainAreaController.editorPluginActionsProvider = { [weak self] editorTabID, fileURL in
            guard let self else { return [] }
            let config: PhasmConfig
            if let workspace = self.appState.workspaces.first(where: { $0.mainPaneRoot.tab(withID: editorTabID) != nil }),
               let wsConfig = self.configs[workspace.id] {
                config = wsConfig
            } else {
                config = self.activeConfig
            }
            return config.actions.filter { $0.matches(context: .editor, fileURL: fileURL) }
        }
        mainAreaController.onRunEditorPluginAction = { [weak self] editorTabID, action in
            self?.runEditorPluginAction(editorTabID: editorTabID, action: action)
        }
        mainAreaController.fileTreePluginActionsProvider = { [weak self] targetURL in
            guard let self else { return [] }
            return self.activeConfig.actions.filter { $0.matches(context: .fileTree, fileURL: targetURL) }
        }
        mainAreaController.onRunFileTreePluginAction = { [weak self] action, targetURL in
            self?.runFileTreePluginAction(action, targetURL: targetURL)
        }
        mainAreaController.onStageHunk = { [weak self] diff, hunkIndex in
            self?.applyHunk(diff: diff, hunkIndex: hunkIndex, cached: true, reverse: false)
        }
        mainAreaController.onUnstageHunk = { [weak self] diff, hunkIndex in
            self?.applyHunk(diff: diff, hunkIndex: hunkIndex, cached: true, reverse: true)
        }
        mainAreaController.onRevertHunk = { [weak self] diff, hunkIndex in
            self?.applyHunk(diff: diff, hunkIndex: hunkIndex, cached: false, reverse: true)
        }
        mainAreaController.onOpenFileAtLine = { [weak self] url, line in
            self?.appState.updateActiveWorkspace { context in
                context.openFile(url, line: line, column: 1)
            }
            self?.syncUI()
        }
        mainAreaController.onAddReviewComment = { [weak self] comment in
            self?.appState.updateActiveWorkspace { context in
                context.addReviewComment(comment)
            }
            self?.syncUI()
        }
        mainAreaController.onUpdateReviewComment = { [weak self] commentID, body in
            self?.appState.updateActiveWorkspace { context in
                _ = context.updateReviewComment(id: commentID, body: body)
            }
            self?.syncUI()
        }
        mainAreaController.onDeleteReviewComment = { [weak self] commentID in
            self?.appState.updateActiveWorkspace { context in
                _ = context.removeReviewComment(id: commentID)
            }
            self?.syncUI()
        }
        mainAreaController.onClearReviewComments = { [weak self] in
            self?.appState.updateActiveWorkspace { context in
                context.clearReviewComments()
            }
            self?.syncUI()
        }
        mainAreaController.onSendReviewToTerminal = { [weak self] targetTabID in
            self?.sendReviewCommentsToTerminal(targetTabID: targetTabID)
        }
        mainAreaController.onSendReferenceToTerminal = { [weak self] reference, targetTabID in
            self?.sendReferenceToTerminal(reference, targetTabID: targetTabID)
        }

        mainAreaController.onTerminalTitleChanged = { [weak self] tabID, title in
            self?.updateTerminalTitle(tabID: tabID, title: title)
        }
        mainAreaController.onTerminalDirectoryChanged = { [weak self] tabID, url in
            self?.updateTerminalDirectory(tabID: tabID, url: url)
        }
        mainAreaController.onTerminalBell = { [weak self] tabID in
            self?.markTerminalBell(tabID: tabID)
        }
        mainAreaController.onTerminalCommandFinished = { [weak self] tabID, exitCode, durationNanos in
            self?.updateTerminalCommandFinished(tabID: tabID, exitCode: exitCode, durationNanos: durationNanos)
        }
        mainAreaController.onTerminalProgressChanged = { [weak self] tabID, activity in
            self?.updateTerminalActivity(tabID: tabID, activity: activity)
        }
        mainAreaController.onTerminalLeafFocused = { [weak self] tabID, _ in
            guard let self else { return }
            self.appState.updateActiveWorkspace { context in
                context.recordFocusedTerminal(tabID: tabID)
            }
            let clearedDone = self.appState.clearDoneAgentStatus(tabID: tabID)
            self.clearTerminalBell(tabID: tabID, syncAfter: !clearedDone)
            if clearedDone {
                self.syncUI()
            }
        }
        mainAreaController.onTerminalCloseLeaf = { [weak self] tabID, leafID, processAlive in
            self?.closeTerminalLeaf(tabID: tabID, leafID: leafID, requireConfirmation: processAlive)
        }
        mainAreaController.onTerminalOpenFileLink = { [weak self] url, line, column in
            self?.appState.updateActiveWorkspace { context in
                context.openFile(url, line: line, column: column)
            }
            self?.syncUI()
        }

        quickOpenController.onSelectFile = { [weak self] url in
            self?.appState.updateActiveWorkspace { context in
                context.openFile(url)
            }
            self?.syncUI()
        }

        findInFilesController.onSelectMatch = { [weak self] match in
            self?.appState.updateActiveWorkspace { context in
                context.openFile(match.url, line: match.line, column: match.column)
            }
            self?.syncUI()
        }

        commandPaletteController.onSelectAction = { [weak self] action in
            self?.runPluginActionFromPalette(action)
        }
        commandPaletteController.onSelectTheme = { [weak self] theme in
            self?.selectTheme(theme)
        }
    }

    private func closeTab(groupID: UUID, tabID: UUID) {
        if let workspace = appState.activeWorkspace,
           let tab = workspace.mainPaneRoot.tab(withID: tabID),
           case .terminal(let session) = tab.kind,
           !confirmCloseTerminal(session: session, closingPaneOnly: false) {
            return
        }
        diffCache.removeValue(forKey: tabID)
        appState.updateActiveWorkspace { context in
            _ = context.closeTab(id: tabID, inGroup: groupID)
        }
        syncUI()
    }

    private func closeTerminalWork(workspaceID: UUID, tabID: UUID) {
        if let workspace = appState.workspaces.first(where: { $0.id == workspaceID }),
           let tab = workspace.mainPaneRoot.tab(withID: tabID),
           case .terminal(let session) = tab.kind,
           !confirmCloseTerminal(session: session, closingPaneOnly: false) {
            return
        }
        diffCache.removeValue(forKey: tabID)
        appState.updateWorkspace(id: workspaceID) { context in
            for group in context.mainPaneRoot.allTabGroups where group.tabs.contains(where: { $0.id == tabID }) {
                _ = context.closeTab(id: tabID, inGroup: group.id)
                break
            }
        }
        syncUI()
    }

    private func saveTab(id tabID: UUID, content: String) {
        guard let wsIndex = appState.workspaces.firstIndex(where: { $0.mainPaneRoot.tab(withID: tabID) != nil }),
              let tab = appState.workspaces[wsIndex].mainPaneRoot.tab(withID: tabID),
              let fileURL = tab.fileURL
        else { return }

        let wsID = appState.workspaces[wsIndex].id
        let rootURL = appState.workspaces[wsIndex].rootURL
        let config = configs[wsID] ?? globalConfig

        if !formattingTabIDs.contains(tabID),
           let formatter = config.formatter(for: fileURL, forSave: true) {
            formattingTabIDs.insert(tabID)
            Task { @MainActor [weak self] in
                defer { self?.formattingTabIDs.remove(tabID) }
                do {
                    let formatted = try await CLIFormatterService.format(
                        text: content,
                        fileURL: fileURL,
                        workspaceRoot: rootURL,
                        formatter: formatter
                    )
                    guard let self,
                          let currentWSIndex = self.appState.workspaces.firstIndex(where: { $0.mainPaneRoot.tab(withID: tabID) != nil })
                    else { return }

                    let currentBuffer = self.mainAreaController.currentText(for: tabID)
                    let textToWrite: String
                    if currentBuffer == content {
                        if formatted != content {
                            self.mainAreaController.replaceBufferTextPreservingCursor(
                                for: tabID,
                                text: formatted,
                                markDirty: false
                            )
                        }
                        textToWrite = formatted
                    } else {
                        textToWrite = currentBuffer ?? content
                    }

                    self.finishSavingTab(
                        content: textToWrite,
                        to: fileURL,
                        tabID: tabID,
                        workspaceIndex: currentWSIndex
                    )
                } catch {
                    guard let self else { return }
                    if let currentWSIndex = self.appState.workspaces.firstIndex(where: { $0.mainPaneRoot.tab(withID: tabID) != nil }) {
                        self.finishSavingTab(
                            content: content,
                            to: fileURL,
                            tabID: tabID,
                            workspaceIndex: currentWSIndex
                        )
                    }
                    self.showAlert(
                        title: "Formatter Failed (\(formatter.name))",
                        message: error.localizedDescription,
                        style: .warning
                    )
                }
            }
            return
        }

        finishSavingTab(content: content, to: fileURL, tabID: tabID, workspaceIndex: wsIndex)
    }

    private func finishSavingTab(content: String, to fileURL: URL, tabID: UUID, workspaceIndex: Int) {
        let wsID = appState.workspaces[workspaceIndex].id
        do {
            try writeTabContent(content, to: fileURL, tabID: tabID, workspaceIndex: workspaceIndex)
            syncUI()
            refreshGitState(for: wsID)
            refreshOpenDiffTabs(in: appState.workspaces[workspaceIndex])
        } catch {
            showErrorAlert(error)
        }
    }

    private func reloadExternalChange(tabID: UUID) {
        guard let wsIndex = appState.workspaces.firstIndex(where: { $0.mainPaneRoot.tab(withID: tabID) != nil }),
              let tab = appState.workspaces[wsIndex].mainPaneRoot.tab(withID: tabID),
              let fileURL = tab.fileURL,
              let content = readFileText(at: fileURL)
        else { return }

        appState.workspaces[wsIndex].markTabDirty(id: tabID, isDirty: false)
        mainAreaController.reloadBuffer(for: tabID, content: content)
        refreshGitGutter(for: tabID)
        syncUI()
    }

    private func applyHunk(diff: GitFileDiff, hunkIndex: Int, cached: Bool, reverse: Bool) {
        guard let patch = diff.buildPatch(for: hunkIndex) else { return }
        runGitMutation { repoURL, service in
            try await service.applyPatch(in: repoURL, patch: patch, cached: cached, reverse: reverse)
        }
    }

    var hasActiveGitRepository: Bool {
        guard let wsID = appState.activeWorkspaceID else { return false }
        return gitStatuses[wsID] != nil
    }

    var canRunGitRemoteOperation: Bool {
        guard let wsID = appState.activeWorkspaceID, gitStatuses[wsID] != nil else { return false }
        return !busyGitRemoteWorkspaces.contains(wsID)
    }

    var canStageAllGitChanges: Bool {
        guard let wsID = appState.activeWorkspaceID, let status = gitStatuses[wsID] else { return false }
        return status.entries.contains { $0.isUnstaged || $0.isUntracked }
    }

    var canUnstageAllGitChanges: Bool {
        guard let wsID = appState.activeWorkspaceID, let status = gitStatuses[wsID] else { return false }
        return !status.stagedEntries.isEmpty
    }

    var canStashGitChanges: Bool {
        guard let wsID = appState.activeWorkspaceID, let status = gitStatuses[wsID] else { return false }
        return !status.entries.isEmpty
    }

    var canPopGitStash: Bool {
        guard let wsID = appState.activeWorkspaceID, gitStatuses[wsID] != nil else { return false }
        return !(gitStashes[wsID]?.isEmpty ?? true)
    }

    func gitFetch() {
        runGitMutation(failureTitle: "Fetch Failed", isRemote: true) { repoURL, service in
            try await service.fetch(in: repoURL)
        }
    }

    func gitPull() {
        runGitMutation(failureTitle: "Pull Failed", isRemote: true) { repoURL, service in
            try await service.pull(in: repoURL)
        }
    }

    func gitPush() {
        runGitMutation(failureTitle: "Push Failed", isRemote: true) { repoURL, service in
            try await service.push(in: repoURL)
        }
    }

    func gitStageAll() {
        runGitMutation(failureTitle: "Stage All Failed") { repoURL, service in
            try await service.stageAll(in: repoURL)
        }
    }

    func gitUnstageAll() {
        runGitMutation(failureTitle: "Unstage All Failed") { repoURL, service in
            try await service.unstageAll(in: repoURL)
        }
    }

    func promptNewBranch() {
        guard let workspace = appState.activeWorkspace, gitStatuses[workspace.id] != nil else { return }
        let currentBranch = gitStatuses[workspace.id]?.branch.head
        guard let name = PhasmNamePrompt.run(
            title: "New Branch",
            subtitle: currentBranch.map { "From \($0)" },
            placeholder: "feature/my-branch",
            confirmTitle: "Create",
            relativeTo: window
        ) else { return }

        runGitMutation(failureTitle: "Create Branch Failed") { repoURL, service in
            try await service.createBranch(in: repoURL, name: name)
        }
    }

    func promptStashChanges() {
        guard let workspace = appState.activeWorkspace,
              let status = gitStatuses[workspace.id],
              !status.entries.isEmpty
        else { return }

        guard let message = PhasmNamePrompt.run(
            title: "Stash Changes",
            subtitle: workspace.name,
            placeholder: "Optional stash message",
            confirmTitle: "Stash",
            allowEmpty: true,
            relativeTo: window
        ) else { return }

        runGitMutation(failureTitle: "Stash Failed") { repoURL, service in
            try await service.stashPush(
                in: repoURL,
                message: message.isEmpty ? nil : message,
                includeUntracked: true
            )
        }
    }

    func gitPopStash(reference: String?) {
        runGitMutation(failureTitle: "Pop Stash Failed") { repoURL, service in
            try await service.stashPop(in: repoURL, reference: reference)
        }
    }

    func gitApplyStash(reference: String) {
        runGitMutation(failureTitle: "Apply Stash Failed") { repoURL, service in
            try await service.stashApply(in: repoURL, reference: reference)
        }
    }

    func gitDropStash(reference: String) {
        runGitMutation(failureTitle: "Drop Stash Failed") { repoURL, service in
            try await service.stashDrop(in: repoURL, reference: reference)
        }
    }

    private func performCommit(message: String) {
        guard let workspace = appState.activeWorkspace else { return }
        let wsID = workspace.id
        let rootURL = workspace.rootURL
        let service = gitService
        Task { [weak self] in
            do {
                try await service.commit(in: rootURL, message: message)
                await MainActor.run {
                    guard let self else { return }
                    self.leftController.clearCommitMessage()
                    self.refreshGitState(for: wsID)
                    if let ws = self.appState.workspaces.first(where: { $0.id == wsID }) {
                        self.refreshOpenDiffTabs(in: ws)
                    }
                }
            } catch {
                await MainActor.run {
                    self?.showAlert(
                        title: "Commit Failed",
                        message: error.localizedDescription,
                        style: .warning
                    )
                }
            }
        }
    }

    private func runGitMutation(
        failureTitle: String = "Git Operation Failed",
        isRemote: Bool = false,
        _ operation: @escaping @Sendable (URL, GitService) async throws -> Void
    ) {
        guard let workspace = appState.activeWorkspace else { return }
        let wsID = workspace.id
        if isRemote {
            guard !busyGitRemoteWorkspaces.contains(wsID) else { return }
            busyGitRemoteWorkspaces.insert(wsID)
            syncUI()
        }
        let rootURL = workspace.rootURL
        let service = gitService
        Task { [weak self] in
            do {
                try await operation(rootURL, service)
                await MainActor.run {
                    guard let self else { return }
                    if isRemote {
                        self.busyGitRemoteWorkspaces.remove(wsID)
                    }
                    if let ws = self.appState.workspaces.first(where: { $0.id == wsID }) {
                        self.mainAreaController.refreshProjectTrees(in: ws)
                        self.refreshOpenDiffTabs(in: ws)
                        self.reloadCleanOpenFiles(in: ws)
                    }
                    self.refreshGitState(for: wsID)
                    if isRemote {
                        self.syncUI()
                    }
                }
            } catch {
                await MainActor.run {
                    guard let self else { return }
                    if isRemote {
                        self.busyGitRemoteWorkspaces.remove(wsID)
                        self.syncUI()
                    }
                    self.showAlert(
                        title: failureTitle,
                        message: error.localizedDescription,
                        style: .warning
                    )
                }
            }
        }
    }

    private func refreshActiveGitState() {
        guard let wsID = appState.activeWorkspaceID else { return }
        refreshGitState(for: wsID)
    }

    private func refreshGitState(for workspaceID: UUID) {
        guard let workspace = appState.workspaces.first(where: { $0.id == workspaceID }) else { return }
        let generation = (gitRefreshGenerations[workspaceID] ?? 0) &+ 1
        gitRefreshGenerations[workspaceID] = generation

        let rootURL = workspace.rootURL
        if !FileWatcher.shouldWatchRoot(rootURL),
           !FileManager.default.fileExists(atPath: rootURL.appendingPathComponent(".git").path) {
            gitStatuses.removeValue(forKey: workspaceID)
            gitBranches.removeValue(forKey: workspaceID)
            gitStashes.removeValue(forKey: workspaceID)
            return
        }
        let service = gitService

        Task { [weak self] in
            do {
                async let statusTask = service.status(in: rootURL)
                async let branchesTask = service.branches(in: rootURL)
                async let stashesTask: [GitStashEntry] = (try? await service.stashList(in: rootURL)) ?? []
                let (status, branches, stashes) = try await (statusTask, branchesTask, stashesTask)
                await MainActor.run {
                    guard let self,
                          self.gitRefreshGenerations[workspaceID] == generation
                    else { return }
                    self.gitStatuses[workspaceID] = status
                    self.gitBranches[workspaceID] = branches
                    self.gitStashes[workspaceID] = stashes
                    self.syncUI()
                    if let ws = self.appState.workspaces.first(where: { $0.id == workspaceID }) {
                        self.refreshOpenEditorGutters(in: ws)
                    }
                }
            } catch {
                await MainActor.run {
                    guard let self,
                          self.gitRefreshGenerations[workspaceID] == generation
                    else { return }
                    self.gitStatuses.removeValue(forKey: workspaceID)
                    self.gitBranches.removeValue(forKey: workspaceID)
                    self.gitStashes.removeValue(forKey: workspaceID)
                    self.syncUI()
                    if let ws = self.appState.workspaces.first(where: { $0.id == workspaceID }) {
                        self.clearOpenEditorGutters(in: ws)
                    }
                }
            }
        }
    }

    private func refreshOpenEditorGutters(in workspace: WorkspaceContext) {
        for group in workspace.mainPaneRoot.allTabGroups {
            for tab in group.tabs {
                if case .file = tab.kind {
                    refreshGitGutter(for: tab.id, in: workspace)
                }
            }
        }
    }

    private func clearOpenEditorGutters(in workspace: WorkspaceContext) {
        for group in workspace.mainPaneRoot.allTabGroups {
            for tab in group.tabs {
                if case .file = tab.kind {
                    mainAreaController.setGitGutterMarkers([:], for: tab.id)
                }
            }
        }
    }

    private func refreshGitGutter(for tabID: UUID) {
        guard let workspace = appState.workspaces.first(where: { $0.mainPaneRoot.tab(withID: tabID) != nil }) else {
            return
        }
        refreshGitGutter(for: tabID, in: workspace)
    }

    private func refreshGitGutter(for tabID: UUID, in workspace: WorkspaceContext) {
        guard let tab = workspace.mainPaneRoot.tab(withID: tabID),
              case .file = tab.kind,
              let fileURL = tab.fileURL,
              let relPath = relativePath(for: fileURL, rootURL: workspace.rootURL)
        else {
            mainAreaController.setGitGutterMarkers([:], for: tabID)
            return
        }

        let rootURL = workspace.rootURL
        guard FileWatcher.shouldWatchRoot(rootURL)
            || FileManager.default.fileExists(atPath: rootURL.appendingPathComponent(".git").path)
        else {
            mainAreaController.setGitGutterMarkers([:], for: tabID)
            return
        }

        let service = gitService
        Task { [weak self] in
            let diffOutput = await service.diffAgainstHead(in: rootURL, path: relPath)
            let markers: [Int: GitGutterLineKind]
            if let diffOutput, let fileDiff = GitDiffParser.parseSingle(diffOutput) {
                markers = GitGutterDiff.markers(from: fileDiff)
            } else {
                markers = [:]
            }
            await MainActor.run {
                self?.mainAreaController.setGitGutterMarkers(markers, for: tabID)
            }
        }
    }

    private func refreshOpenDiffTabs(in workspace: WorkspaceContext) {
        for group in workspace.mainPaneRoot.allTabGroups {
            for tab in group.tabs {
                if case .diff = tab.kind {
                    loadDiff(for: tab, in: workspace.id)
                }
            }
        }
    }

    private func reloadCleanOpenFiles(in workspace: WorkspaceContext) {
        for group in workspace.mainPaneRoot.allTabGroups {
            for tab in group.tabs where !tab.isDirty {
                if case .file = tab.kind, let fileURL = tab.fileURL, let text = readFileText(at: fileURL) {
                    mainAreaController.reloadBuffer(for: tab.id, content: text)
                }
            }
        }
    }

    private func loadDiff(for tab: MainTabItem, in workspaceID: UUID) {
        guard let workspace = appState.workspaces.first(where: { $0.id == workspaceID }),
              case .diff(let staged) = tab.kind,
              let fileURL = tab.fileURL,
              let relPath = relativePath(for: fileURL, rootURL: workspace.rootURL)
        else { return }

        let isUntracked = !staged && (gitStatuses[workspaceID]?.entries.first { $0.path == relPath }?.isUntracked ?? false)
        let service = gitService
        let tabID = tab.id
        let rootURL = workspace.rootURL

        Task { [weak self] in
            do {
                let rawDiff: String
                if isUntracked {
                    rawDiff = try await service.untrackedDiff(in: rootURL, path: relPath)
                } else {
                    rawDiff = try await service.diff(in: rootURL, path: relPath, staged: staged)
                }
                let parsed = GitDiffParser.parseSingle(rawDiff)
                await MainActor.run {
                    self?.diffCache[tabID] = (parsed, isUntracked)
                    self?.syncUI()
                }
            } catch {
                await MainActor.run {
                    self?.diffCache[tabID] = (nil, isUntracked)
                    self?.syncUI()
                }
            }
        }
    }

    private func relativePath(for fileURL: URL, rootURL: URL) -> String? {
        let rootPath = rootURL.resolvingSymlinksInPath().path
        let filePath = fileURL.resolvingSymlinksInPath().path
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        guard filePath.hasPrefix(prefix) else { return nil }
        return String(filePath.dropFirst(prefix.count))
    }

    private func readFileText(at url: URL) -> String? {
        try? String(contentsOf: url, encoding: .utf8)
    }

    private func recordUserFileMutations(_ urls: [URL]) {
        appState.updateActiveWorkspace { context in
            for url in urls {
                context.agentTracker.recordEditorSave(for: url)
            }
        }
    }

    private func handleFileTreeRenamedItem(from oldURL: URL, to newURL: URL) {
        guard let wsID = appState.activeWorkspaceID else { return }
        appState.updateActiveWorkspace { context in
            context.agentTracker.recordEditorSave(for: newURL)
            _ = context.handleRenamedItem(from: oldURL, to: newURL)
        }
        syncUI()
        if let workspace = appState.workspaces.first(where: { $0.id == wsID }) {
            mainAreaController.refreshProjectTrees(in: workspace)
            refreshOpenDiffTabs(in: workspace)
        }
        refreshGitState(for: wsID)
    }

    private func handleFileTreeDeletedItems(at urls: [URL]) {
        guard let wsID = appState.activeWorkspaceID else { return }
        var closedTabIDs: [UUID] = []
        appState.updateActiveWorkspace { context in
            closedTabIDs = context.handleDeletedItems(at: urls)
        }
        for tabID in closedTabIDs {
            diffCache.removeValue(forKey: tabID)
        }
        syncUI()
        if let workspace = appState.workspaces.first(where: { $0.id == wsID }) {
            mainAreaController.refreshProjectTrees(in: workspace)
            refreshOpenDiffTabs(in: workspace)
        }
        refreshGitState(for: wsID)
    }

    private func addTerminalSession(workingDirectory: URL? = nil) {
        if appState.activeWorkspace == nil {
            _ = openOrSelectWorkspace(FileManager.default.homeDirectoryForCurrentUser, openDefaultTreeIfEmpty: false)
        }
        guard let workspace = appState.activeWorkspace else { return }
        let terminalCount = workspace.mainPaneRoot.allTabGroups
            .flatMap(\.tabs)
            .filter { if case .terminal = $0.kind { return true }; return false }
            .count
        let session = TerminalSession(
            title: "zsh \(terminalCount + 1)",
            workingDirectory: workingDirectory ?? workspace.rootURL,
            foregroundProcess: "zsh",
            activity: .idle
        )
        var createdTabID: UUID?
        appState.updateActiveWorkspace { context in
            let tab = context.openTerminal(session)
            createdTabID = tab.id
        }
        syncUI()
        if let createdTabID {
            mainAreaController.requestTerminalFocus(tabID: createdTabID, leafID: session.id)
        }
    }

    private func launchAgent(_ preset: AgentPreset) {
        if appState.activeWorkspace == nil {
            _ = openOrSelectWorkspace(FileManager.default.homeDirectoryForCurrentUser, openDefaultTreeIfEmpty: false)
        }
        guard let workspace = appState.activeWorkspace else { return }
        let sessionID = UUID()
        var launchCommand = preset.command
        if isAgentControlEnabled,
           ClaudeHooksConfig.isClaudePreset(id: preset.id, command: preset.command),
           !ClaudeHooksInstaller.isInstalled(),
           let phasmPath = resolvePhasmCLIPath(),
           let settingsURL = writeClaudeHookSettings(sessionID: sessionID, phasmPath: phasmPath) {
            launchCommand = ClaudeHooksConfig.commandWithSettings(launchCommand, settingsFilePath: settingsURL.path)
        }
        var envPreset = preset
        envPreset.command = launchCommand
        launchCommand = PluginActionService.agentLaunchCommand(for: envPreset)
        let session = TerminalSession(
            id: sessionID,
            title: preset.name,
            workingDirectory: workspace.rootURL,
            foregroundProcess: preset.name,
            activity: .running,
            initialCommand: launchCommand
        )
        var createdTabID: UUID?
        appState.updateActiveWorkspace { context in
            let tab = context.openTerminal(session)
            createdTabID = tab.id
        }
        syncUI()
        if let createdTabID {
            mainAreaController.requestTerminalFocus(tabID: createdTabID, leafID: session.id)
        }
    }

    private func focusTerminalWork(workspaceID: UUID, tabID: UUID) {
        appState.focusTerminal(tabID: tabID, in: workspaceID)
        applyTheme(activeConfig.theme)
        clearTerminalBell(tabID: tabID, syncAfter: false)
        syncUI()
        if let workspace = appState.activeWorkspace {
            mainAreaController.focusActiveTerminal(in: workspace)
        }
    }

    @discardableResult
    private func pasteTextToTerminal(_ text: String, tabID: UUID, in workspaceID: UUID) -> Bool {
        focusTerminalWork(workspaceID: workspaceID, tabID: tabID)
        return mainAreaController.pasteText(text, intoTerminalTab: tabID)
    }

    private func splitActiveTerminal(axis: TerminalSplitAxis) {
        guard let workspace = appState.activeWorkspace,
              let pair = mainAreaController.activeTerminalTabAndLeaf(in: workspace)
        else {
            addTerminalSession()
            return
        }

        let cwd = mainAreaController.workingDirectory(forTab: pair.tabID, leafID: pair.leafID) ?? workspace.rootURL
        var newLeafID: UUID?
        appState.updateActiveWorkspace { context in
            newLeafID = context.splitTerminalLeaf(
                tabID: pair.tabID,
                targetLeafID: pair.leafID,
                axis: axis
            )
        }
        guard let newLeafID else { return }
        mainAreaController.setInitialWorkingDirectory(cwd, forTab: pair.tabID, leafID: newLeafID)
        syncUI()
        mainAreaController.requestTerminalFocus(tabID: pair.tabID, leafID: newLeafID)
    }

    private func closeTerminalLeaf(tabID: UUID, leafID: UUID, requireConfirmation: Bool = false) {
        guard let wsIndex = appState.workspaces.firstIndex(where: { $0.mainPaneRoot.tab(withID: tabID) != nil }) else {
            return
        }
        if requireConfirmation,
           let tab = appState.workspaces[wsIndex].mainPaneRoot.tab(withID: tabID),
           case .terminal(let session) = tab.kind {
            let isMultiPane = session.splitRoot.leafSessionIDs.count > 1
            guard confirmCloseTerminal(session: session, closingPaneOnly: isMultiPane) else {
                return
            }
        }
        let outcome = appState.workspaces[wsIndex].closeTerminalLeaf(tabID: tabID, leafID: leafID)
        switch outcome {
        case .closedLeaf(_, let nextFocusLeafID):
            syncUI()
            if appState.workspaces[wsIndex].id == appState.activeWorkspaceID {
                mainAreaController.requestTerminalFocus(tabID: tabID, leafID: nextFocusLeafID)
            }
        case .closedTab(_, _):
            diffCache.removeValue(forKey: tabID)
            syncUI()
            if appState.workspaces[wsIndex].id == appState.activeWorkspaceID,
               let ws = appState.activeWorkspace {
                mainAreaController.focusActiveTerminal(in: ws)
            }
        case .notFound:
            return
        }
    }

    private func confirmCloseTerminal(session: TerminalSession, closingPaneOnly: Bool) -> Bool {
        let copy = TerminalCloseConfirmation.make(session: session, closingPaneOnly: closingPaneOnly)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = copy.title
        alert.informativeText = copy.message
        alert.addButton(withTitle: copy.confirmButtonTitle)
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        alert.hideAppIcon()
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func confirmCloseWorkspace(id workspaceID: UUID) -> Bool {
        guard let workspace = appState.workspaces.first(where: { $0.id == workspaceID }) else {
            return false
        }
        let dirtyTabs = dirtyFileTabs(in: workspaceID)
        let summary = workspace.closeSummary(dirtyFileCountOverride: dirtyTabs.count)
        let copy = WorkspaceCloseConfirmation.make(workspaceName: workspace.name, summary: summary)

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = copy.title
        alert.informativeText = copy.message

        if dirtyTabs.isEmpty {
            alert.addButton(withTitle: "Close")
            alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
            alert.hideAppIcon()
            return alert.runModal() == .alertFirstButtonReturn
        }

        alert.addButton(withTitle: "Save & Close")
        alert.addButton(withTitle: "Don't Save")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        alert.hideAppIcon()

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            return saveDirtyTabs(dirtyTabs)
        case .alertSecondButtonReturn:
            return true
        default:
            return false
        }
    }

    private func updateTabAcrossWorkspaces(tabID: UUID, _ operation: (inout WorkspaceContext) -> Void) {
        guard let wsIndex = appState.workspaces.firstIndex(where: { $0.mainPaneRoot.tab(withID: tabID) != nil }) else {
            return
        }
        operation(&appState.workspaces[wsIndex])
    }

    private func updateTerminalTitle(tabID: UUID, title: String) {
        var didChange = false
        updateTabAcrossWorkspaces(tabID: tabID) { context in
            didChange = context.updateTerminalSession(tabID: tabID) { session in
                if session.title != title {
                    session.title = title
                }
            }
        }
        if didChange {
            syncUI()
        }
    }

    private func updateTerminalDirectory(tabID: UUID, url: URL) {
        let normalized = url.standardizedFileURL
        var didChange = false
        updateTabAcrossWorkspaces(tabID: tabID) { context in
            didChange = context.updateTerminalSession(tabID: tabID) { session in
                if session.workingDirectory != normalized {
                    session.workingDirectory = normalized
                }
            }
        }
        if didChange {
            syncUI()
        }
    }

    private func markTerminalBell(tabID: UUID) {
        var didChange = false
        updateTabAcrossWorkspaces(tabID: tabID) { context in
            didChange = context.updateTerminalSession(tabID: tabID) { session in
                if session.activity != .bell {
                    session.activity = .bell
                }
            }
        }
        if didChange {
            syncUI()
        }
    }

    private func clearTerminalBell(tabID: UUID, syncAfter: Bool = true) {
        var didChange = false
        updateTabAcrossWorkspaces(tabID: tabID) { context in
            didChange = context.updateTerminalSession(tabID: tabID) { session in
                if session.activity == .bell {
                    session.activity = .idle
                }
            }
        }
        if didChange && syncAfter {
            syncUI()
        }
    }

    private func updateTerminalActivity(tabID: UUID, activity: TerminalActivityState) {
        updateTabAcrossWorkspaces(tabID: tabID) { context in
            _ = context.updateTerminalSession(tabID: tabID) { session in
                if session.activity != .bell {
                    session.activity = activity
                }
            }
        }
        syncUI()
    }

    private func updateTerminalCommandFinished(tabID: UUID, exitCode: Int?, durationNanos: UInt64) {
        updateTabAcrossWorkspaces(tabID: tabID) { context in
            _ = context.updateTerminalSession(tabID: tabID) { session in
                session.lastExitCode = exitCode
                session.lastCommandDurationNanos = durationNanos
                if session.activity != .bell {
                    session.activity = .idle
                }
            }
        }
        syncUI()
    }

    private func syncUI() {
        let activeWorkspace = appState.activeWorkspace
        window?.title = activeWorkspace.map { "Phasm — \($0.name)" } ?? "Phasm"

        leftItem.isCollapsed = !appState.isSidebarVisible

        let isProjectTreeActive: Bool = {
            guard let activeTab = activeWorkspace?.activeTab, case .projectTree = activeTab.kind else {
                return false
            }
            return true
        }()
        toolRail.update(
            isSidebarVisible: appState.isSidebarVisible,
            visibleSections: appState.visibleSections,
            focusedSection: appState.focusedSection,
            isProjectTreeActive: isProjectTreeActive,
            agents: activeConfig.agents
        )

        let activeGitStatus = activeWorkspace.flatMap { gitStatuses[$0.id] }
        let activeBranches = activeWorkspace.flatMap { gitBranches[$0.id] } ?? []
        let activeStashes = activeWorkspace.flatMap { gitStashes[$0.id] } ?? []
        let isGitRemoteBusy = activeWorkspace.map { busyGitRemoteWorkspaces.contains($0.id) } ?? false
        let agentControlEnabled = isAgentControlEnabled
        leftController.update(
            appState: appState,
            projects: projectStore.listProjects(),
            activeProjectID: currentProject.id,
            activeProjectName: currentProject.name,
            gitStatus: activeGitStatus,
            branches: activeBranches,
            stashes: activeStashes,
            isGitRemoteBusy: isGitRemoteBusy,
            showAgentStatus: agentControlEnabled
        )

        mainAreaController.update(
            appState: appState,
            configs: configs,
            agents: activeConfig.agents,
            gitStatuses: gitStatuses,
            diffCache: diffCache,
            terminalEnvProvider: { [weak self] workspace, session in
                self?.terminalControlEnvironment(for: workspace, session: session) ?? [:]
            },
            fileContentProvider: { [weak self] _, tab in
                guard let url = tab.fileURL else { return nil }
                return self?.readFileText(at: url)
            }
        )

        scheduleProjectSave()
    }

    private func showAlert(
        title: String,
        message: String,
        style: NSAlert.Style = .informational
    ) {
        let alert = NSAlert()
        alert.alertStyle = style
        alert.messageText = title
        alert.informativeText = message
        alert.hideAppIcon()
        if let window {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    private func showErrorAlert(_ error: Error) {
        let alert = NSAlert(error: error)
        alert.hideAppIcon()
        if let window {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }
}

@MainActor
private final class PhasmSplitViewController: NSSplitViewController {
    var onSidebarWidthChanged: ((Double) -> Void)?

    override func loadView() {
        let customSplit = PhasmSplitView()
        customSplit.isVertical = true
        customSplit.dividerStyle = .thin
        self.splitView = customSplit
        super.loadView()
    }

    override func splitViewDidResizeSubviews(_ notification: Notification) {
        super.splitViewDidResizeSubviews(notification)
        guard splitViewItems.count >= 1, !splitViewItems[0].isCollapsed else { return }
        let width = splitViewItems[0].viewController.view.bounds.width
        if width >= 200 {
            onSidebarWidthChanged?(Double(width))
        }
    }
}

@MainActor
private final class RootContainerViewController: NSViewController {
    var onDropURLs: (([URL]) -> Void)?
    var onFirstAppear: (() -> Void)?

    private let toolRail: ToolRailView
    private let splitViewController: NSSplitViewController
    private var hasAppeared = false

    init(toolRail: ToolRailView, splitViewController: NSSplitViewController) {
        self.toolRail = toolRail
        self.splitViewController = splitViewController
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        let dropView = DropTargetView(frame: NSRect(x: 0, y: 0, width: 1360, height: 840))
        dropView.onDropURLs = { [weak self] urls in
            self?.onDropURLs?(urls)
        }
        view = dropView
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        addChild(splitViewController)

        let splitView = splitViewController.view
        toolRail.translatesAutoresizingMaskIntoConstraints = false
        splitView.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(toolRail)
        view.addSubview(splitView)

        NSLayoutConstraint.activate([
            toolRail.topAnchor.constraint(equalTo: view.topAnchor),
            toolRail.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            toolRail.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            splitView.topAnchor.constraint(equalTo: view.topAnchor),
            splitView.leadingAnchor.constraint(equalTo: toolRail.trailingAnchor),
            splitView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            splitView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        guard !hasAppeared else { return }
        hasAppeared = true
        DispatchQueue.main.async { [weak self] in
            self?.onFirstAppear?()
        }
    }
}

@MainActor
private final class DropTargetView: NSView {
    var onDropURLs: (([URL]) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        extractFileURLs(from: sender).isEmpty ? [] : .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = extractFileURLs(from: sender)
        guard !urls.isEmpty else { return false }
        onDropURLs?(urls)
        return true
    }

    private func extractFileURLs(from info: NSDraggingInfo) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        return (info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL]) ?? []
    }
}
