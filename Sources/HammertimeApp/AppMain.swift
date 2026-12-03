import AppKit
import HammertimeCore

@main
@MainActor
final class HammertimeAppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation, NSMenuDelegate {
    static let isDevMode: Bool = {
        if CommandLine.arguments.contains("--dev") {
            return true
        }
        if let env = ProcessInfo.processInfo.environment["HAMMERTIME_DEV"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased(),
           env == "1" || env == "true" {
            return true
        }
        return Bundle.main.bundleIdentifier?.hasSuffix(".dev") == true
    }()

    static let isIsolatedDevStorage: Bool = {
        guard isDevMode else { return false }
        if CommandLine.arguments.contains("--isolated-dev") || CommandLine.arguments.contains("--update-store") {
            return true
        }
        if let env = ProcessInfo.processInfo.environment["HAMMERTIME_DEV_ISOLATED"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased(),
           env == "1" || env == "true" {
            return true
        }
        return false
    }()

    static let storageBaseDirectory: URL = {
        if let index = CommandLine.arguments.firstIndex(of: "--update-store"),
           CommandLine.arguments.indices.contains(index + 1), CommandLine.arguments[index + 1].hasPrefix("/") {
            return URL(fileURLWithPath: CommandLine.arguments[index + 1], isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
        }
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        let folder = isIsolatedDevStorage ? "Hammertime-Dev" : "Hammertime"
        return appSupport.appendingPathComponent(folder, isDirectory: true)
    }()

    static let legacyDevBaseDirectory: URL = {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport.appendingPathComponent("Hammertime-Dev", isDirectory: true)
    }()

    static let sharedUIStateStore = SharedUIStateStore(baseDirectory: storageBaseDirectory)

    private let projectStore = HammertimeProjectStore(baseDirectory: HammertimeAppDelegate.storageBaseDirectory)
    private let liveInstanceRegistry = LiveInstanceSessionRegistry(baseDirectory: HammertimeAppDelegate.storageBaseDirectory)
    private var lastPublishedTerminals: [LivePublishedTerminal]?
    private var pendingManifestWorkItem: DispatchWorkItem?
    private var appDidBecomeActiveObserver: NSObjectProtocol?
    private var windowControllers: [MainWindowController] = []
    private weak var lastActiveWindowController: MainWindowController?
    private var pendingOpenURLs: [URL] = []
    private var hasFinishedLaunching = false
    private var isTerminating = false
    private var terminationTask: Task<Void, Never>?
    private var hasSavedSessionForTermination = false
    private var pendingSessionSaveWorkItem: DispatchWorkItem?
    private var themeMenu: NSMenu?
    private var newWindowMenu: NSMenu?
    private var actionMenuItems: [KeybindingAction: NSMenuItem] = [:]

    private var globalConfig: HammertimeConfig = HammertimeConfigLoader.load()
    private var controlServer: ControlSocketServer?
    private var updateServer: ControlSocketServer?
    private lazy var updateCoordinator = AppUpdateCoordinator(baseDirectory: Self.storageBaseDirectory)
    private var routeDeliveries: [UUID: Task<ControlResponse, Never>] = [:]
    private let notificationManager = AgentNotificationManager()
    private var onboardingController: OnboardingSheetController?
    private var keymapsController: KeymapsWindowController?
    private var settingsController: SettingsWindowController?
    private var gitConsoleEntries: [GitCommandLogEntry] = []
    private var gitConsoleController: GitConsoleWindowController?
    private var systemAppearanceObservation: NSKeyValueObservation?
    private var lastAppliedTheme: HammertimeTheme?
    private var lastAppliedPalette: HammertimeColorPalette?

    private var activeWindowController: MainWindowController? {
        if let key = NSApp.keyWindow?.windowController as? MainWindowController,
           windowControllers.contains(where: { $0 === key }) {
            return key
        }
        if let main = NSApp.mainWindow?.windowController as? MainWindowController,
           windowControllers.contains(where: { $0 === main }) {
            return main
        }
        if let last = lastActiveWindowController,
           windowControllers.contains(where: { $0 === last }) {
            return last
        }
        return windowControllers.first
    }

    static func main() {
        let app = NSApplication.shared
        let delegate = HammertimeAppDelegate()
        app.setActivationPolicy(.regular)
        app.delegate = delegate
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if !Self.isIsolatedDevStorage && !CommandLine.arguments.contains("--update-store") {
            _ = try? DevReleaseStoreMigrator.migrateIfNeeded(
                sharedBaseDirectory: Self.storageBaseDirectory,
                legacyDevBaseDirectory: Self.legacyDevBaseDirectory
            )
        }
        seedSharedUIStateFromLegacyDefaultsIfNeeded()

        globalConfig = HammertimeConfigLoader.load()
        NSApp.mainMenu = makeMainMenu()
        applyKeybindingsToApp()
        syncAgentControlServer()
        startUpdateServer()
        refreshInstalledHooksIfNeeded()

        appDidBecomeActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleApplicationDidBecomeActive()
            }
        }

        Task { await finishLaunchingAfterUpdateCheck() }
    }

    private func finishLaunchingAfterUpdateCheck() async {
        if let transactionID = restorationTransactionID {
            await restoreUpdate(transactionID)
            return
        }
        do {
            let store = updateCoordinator.store
            let path = Bundle.main.bundleURL.resolvingSymlinksInPath().path
            let pending = try await Task.detached { try store.unfinishedTransactions().filter { $0.targetPath == path } }.value
            if let value = pending.first {
                updateCoordinator.preserveInterruptedWork()
                let alert = NSAlert()
                alert.messageText = "Обновление не завершено"
                alert.informativeText = "Снимок документов и терминалы сохранены. Завершите это окно и запустите восстановление:\n"
                    + "hammer recover-update --transaction \(value.id.uuidString) --store "
                    + PluginActionService.shellQuote(Self.storageBaseDirectory.path)
                alert.addButton(withTitle: "Выйти")
                alert.runModal()
                NSApp.terminate(nil)
                return
            }
            let bundleID = try PersistentTerminalController.shared.owner.bundleID
            if let checkpoint = try await Task.detached(operation: { try store.loadForReopen(bundleID: bundleID) }).value {
                do {
                    try updateCoordinator.beginRestoration()
                    try await restoreWork(checkpoint, afterQuit: true)
                } catch { await showRestorationError(error, transactionID: nil) }
                return
            }
        } catch {
            updateCoordinator.preserveInterruptedWork()
            let alert = NSAlert()
            alert.messageText = "Не удалось открыть сохранённую работу"
            alert.informativeText = error.localizedDescription
            alert.addButton(withTitle: "Выйти")
            alert.runModal()
            NSApp.terminate(nil)
            return
        }

        if let saved = projectStore.loadMultiWindow(), !saved.windows.isEmpty {
            for snapshot in saved.windows {
                let project = projectStore.loadProject(id: snapshot.projectID)
                    ?? makeFreshProject(id: snapshot.projectID, initialDirectory: nil)
                let controller = makeWindowController(
                    windowID: snapshot.id,
                    project: project,
                    initialFrame: snapshot.frame,
                    cascadeFrom: nil
                )
                controller.showWindow(nil)
            }
            let targetActive = windowControllers.first { $0.windowID == saved.activeWindowID }
                ?? windowControllers.last
            lastActiveWindowController = targetActive
            targetActive?.window?.makeKeyAndOrderFront(nil)
        } else {
            let initialProject = defaultProjectForNewWindow()
            let controller = makeWindowController(
                windowID: UUID(),
                project: initialProject,
                initialFrame: nil,
                cascadeFrom: nil
            )
            controller.showWindow(nil)
            lastActiveWindowController = controller
            controller.window?.makeKeyAndOrderFront(nil)
        }

        hasFinishedLaunching = true
        syncAgentControlServer()
        applyAppTheme(currentTheme, force: true)
        observeSystemAppearanceChanges()

        let launchURLs = pendingOpenURLs + parseCLIURLs()
        pendingOpenURLs.removeAll()
        if !launchURLs.isEmpty {
            ensureActiveWindowController().openDroppedURLs(launchURLs)
        }

        saveMultiWindowSession()
        scheduleLiveManifestPublish(immediate: true)
        NSApp.activate(ignoringOtherApps: true)

        if !OnboardingSheetController.hasCompletedOnboarding {
            DispatchQueue.main.async { [weak self] in
                self?.showOnboarding(nil)
            }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard !urls.isEmpty, !updateCoordinator.isSwitching else { return }
        if hasFinishedLaunching {
            let controller = ensureActiveWindowController()
            controller.openDroppedURLs(urls)
            NSApp.activate(ignoringOtherApps: true)
            controller.window?.makeKeyAndOrderFront(nil)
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
        if restorationTransactionID != nil { return [] }
        let fileManager = FileManager.default
        let currentDirectoryURL = URL(fileURLWithPath: fileManager.currentDirectoryPath, isDirectory: true)
        var arguments = CommandLine.arguments.dropFirst()
        if let index = arguments.firstIndex(of: "--update-store"), arguments.indices.contains(index + 1) {
            arguments.removeSubrange(index...(index + 1))
        }
        return arguments.compactMap { argument in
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
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag || windowControllers.isEmpty {
            if let existing = activeWindowController {
                existing.showWindow(nil)
                existing.window?.makeKeyAndOrderFront(nil)
            } else {
                _ = openWindow(for: defaultProjectForNewWindow())
            }
        } else {
            activeWindowController?.window?.makeKeyAndOrderFront(nil)
        }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if updateCoordinator.waitingForTermination || updateCoordinator.preservesSessionsOnQuit {
            isTerminating = true
            hasSavedSessionForTermination = true
            return .terminateNow
        }
        if terminationTask != nil { return .terminateLater }
        if updateCoordinator.isSwitching { return .terminateCancel }
        if isTerminating { return .terminateNow }
        guard !windowControllers.isEmpty else { return .terminateNow }
        terminationTask = Task { [weak self] in
            guard let self else { sender.reply(toApplicationShouldTerminate: false); return }
            do {
                try await self.updateCoordinator.prepareForQuit(windows: self.windowControllers,
                    activeWindowID: self.activeWindowController?.windowID)
                self.isTerminating = true
                self.hasSavedSessionForTermination = true
                self.terminationTask = nil
                sender.reply(toApplicationShouldTerminate: true)
            } catch {
                self.terminationTask = nil
                sender.reply(toApplicationShouldTerminate: false)
                NSLog("Hammertime Quit checkpoint: %@", error.localizedDescription)
                let alert = NSAlert()
                alert.messageText = "Не удалось сохранить работу перед выходом"
                alert.informativeText = error.localizedDescription
                alert.addButton(withTitle: "OK")
                alert.runModal()
            }
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        updateServer?.stop()
        pendingSessionSaveWorkItem?.cancel()
        pendingSessionSaveWorkItem = nil
        pendingManifestWorkItem?.cancel()
        pendingManifestWorkItem = nil
        if let observer = appDidBecomeActiveObserver {
            NotificationCenter.default.removeObserver(observer)
            appDidBecomeActiveObserver = nil
        }

        if !hasSavedSessionForTermination && !windowControllers.isEmpty {
            for controller in windowControllers {
                controller.saveStateImmediately()
            }
            saveMultiWindowSession()
        }
        for controller in windowControllers {
            controller.shutdownServices()
        }
        liveInstanceRegistry.remove(pid: getpid())
        controlServer?.stop()
        controlServer = nil
    }

    private func seedSharedUIStateFromLegacyDefaultsIfNeeded() {
        let defaults = UserDefaults.standard
        _ = try? Self.sharedUIStateStore.seedIfNeeded {
            SharedUIState(
                collapsedGitSections: defaults.stringArray(forKey: "hammertime.sidebar.collapsedGitSections") ?? [],
                collapsedSidebarSections: defaults.stringArray(forKey: "hammertime.sidebar.collapsedSidebarSections") ?? [],
                collapsedRadarWorkspaceIDs: defaults.stringArray(forKey: "Hammertime.collapsedRadarWorkspacePaths") ?? [],
                favoriteGitBranches: (defaults.array(forKey: "Hammertime.GitLog.FavoriteBranches") as? [String]) ?? [],
                hasCompletedOnboarding: defaults.bool(forKey: "hammertime.hasCompletedOnboarding"),
                isOtherSessionsRadarCollapsed: false
            )
        }
    }

    private func handleApplicationDidBecomeActive() {
        guard hasFinishedLaunching, !isTerminating else { return }
        Self.sharedUIStateStore.reloadFromDisk()
        for controller in windowControllers {
            controller.invalidateProjectsCache()
            controller.reloadSharedUIPreferences()
            controller.syncProjectFromDiskIfNewer()
        }
        scheduleLiveManifestPublish(immediate: true)
    }

    private func scheduleLiveManifestPublish(immediate: Bool = false) {
        guard hasFinishedLaunching, !isTerminating else { return }
        pendingManifestWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.publishLiveInstanceManifestNow()
        }
        pendingManifestWorkItem = work
        if immediate {
            DispatchQueue.main.async(execute: work)
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: work)
        }
    }

    private func publishLiveInstanceManifestNow() {
        guard !isTerminating else { return }
        let terminals = windowControllers.flatMap { $0.buildPublishedLiveTerminals() }
        if lastPublishedTerminals == terminals { return }
        lastPublishedTerminals = terminals

        let manifest = makeLiveInstanceManifest()
        let registry = liveInstanceRegistry
        Task.detached(priority: .utility) { try? registry.publish(manifest) }
    }

    private func makeLiveInstanceManifest() -> LiveInstanceManifest {
        LiveInstanceManifest(
            pid: getpid(),
            uid: UInt32(geteuid()),
            appDisplayName: Self.isDevMode ? "Hammertime Dev" : "Hammertime",
            bundleIdentifier: Bundle.main.bundleIdentifier,
            isDevMode: Self.isDevMode,
            updatedAt: Date(),
            terminals: windowControllers.flatMap { $0.buildPublishedLiveTerminals() },
            instanceID: PersistentTerminalController.shared.instanceID,
            processIdentity: PersistentTerminalController.shared.processIdentity,
            persistentTerminalProtocol: 1,
            bundlePath: Bundle.main.bundleURL.resolvingSymlinksInPath().path,
            updateSocketPath: updateServer?.socketURL.path,
            updateProtocol: updateServer == nil ? nil : 1
        )
    }

    private func publishUpdateCapabilities() async throws {
        let manifest = makeLiveInstanceManifest(), registry = liveInstanceRegistry
        try await Task.detached {
            try registry.publish(manifest)
            guard registry.readPeerManifests(excludingPID: 0, pruneStale: false).contains(where: {
                $0.processIdentity == manifest.processIdentity && $0.bundlePath == manifest.bundlePath
                    && $0.updateProtocol == 1 && $0.updateSocketPath == manifest.updateSocketPath
            }) else { throw PersistentTerminalError.io("Не удалось подтвердить адрес обновления нового GUI.") }
        }.value
        lastPublishedTerminals = manifest.terminals
    }

    // MARK: - Window Management

    @discardableResult
    private func openWindow(for project: HammertimeProject) -> MainWindowController {
        let anchorWindow = activeWindowController?.window
        let controller = makeWindowController(
            windowID: UUID(),
            project: project,
            initialFrame: nil,
            cascadeFrom: anchorWindow
        )
        controller.showWindow(nil)
        let theme = controller.currentTheme
        let palette = controller.resolvePalette(for: theme)
        controller.refreshWindowTheme(theme: theme, palette: palette)
        controller.window?.makeKeyAndOrderFront(nil)
        lastActiveWindowController = controller

        syncAgentControlServer()
        saveMultiWindowSession()
        scheduleLiveManifestPublish(immediate: true)
        return controller
    }

    private func ensureActiveWindowController() -> MainWindowController {
        if let existing = activeWindowController {
            return existing
        }
        return openWindow(for: defaultProjectForNewWindow())
    }

    private func defaultProjectForNewWindow() -> HammertimeProject {
        projectStore.listProjects().first
            ?? makeFreshProject(initialDirectory: FileManager.default.homeDirectoryForCurrentUser)
    }

    private func makeFreshProject(
        id: UUID = UUID(),
        initialDirectory: URL?
    ) -> HammertimeProject {
        let defaultRatios: [SidebarSection: Double] = [
            .workspaces: 0.27,
            .terminals: 0.27,
            .git: 0.46,
        ]
        let initialState: AppWorkspaceState
        let projectName: String
        if let directory = initialDirectory?.standardizedFileURL {
            let folderName = directory.lastPathComponent
            projectName = folderName.isEmpty ? "Hammertime" : folderName
            let initialWorkspace = WorkspaceContext(rootURL: directory)
            initialState = AppWorkspaceState(
                workspaces: [initialWorkspace],
                activeWorkspaceID: initialWorkspace.id,
                isSidebarVisible: true,
                focusedSection: .workspaces,
                sidebarWidth: globalConfig.leftSidebarWidth
            )
        } else {
            let existingCount = projectStore.listProjects().count
            projectName = "Project \(existingCount + 1)"
            initialState = AppWorkspaceState(
                workspaces: [],
                activeWorkspaceID: nil,
                isSidebarVisible: true,
                focusedSection: .workspaces,
                sidebarWidth: globalConfig.leftSidebarWidth
            )
        }
        let created = HammertimeProject.snapshot(
            id: id,
            name: projectName,
            appState: initialState,
            sectionHeightRatios: defaultRatios
        )
        try? projectStore.saveProject(created)
        for controller in windowControllers {
            controller.invalidateProjectsCache()
        }
        return created
    }

    private func makeWindowController(
        windowID: UUID,
        project: HammertimeProject,
        initialFrame: WindowFrame?,
        cascadeFrom: NSWindow?,
        updateCheckpoint: UpdateWindowCheckpoint? = nil
    ) -> MainWindowController {
        let controller = MainWindowController(
            windowID: windowID,
            projectStore: projectStore,
            liveInstanceRegistry: liveInstanceRegistry,
            initialProject: project,
            initialFrame: initialFrame,
            cascadeFrom: cascadeFrom,
            globalConfig: globalConfig,
            controlSocketPathProvider: { [weak self] in
                self?.startAgentControlServerIfNeeded()
                return self?.controlServer?.socketURL.path
            },
            onGitCommandExecuted: { [weak self] entry in
                Task { @MainActor [weak self] in
                    self?.recordGitCommandLog(entry)
                }
            },
            updateCheckpoint: updateCheckpoint
        )
        controller.onLiveTerminalsChanged = { [weak self] in
            self?.scheduleLiveManifestPublish(immediate: false)
        }
        controller.onDidBecomeKey = { [weak self] win in
            self?.lastActiveWindowController = win
            self?.refreshSettingsWindow()
        }
        controller.onWillClose = { [weak self] win in
            self?.handleWindowWillClose(win)
        }
        controller.onDidChangeFrame = { [weak self] in
            self?.scheduleMultiWindowSessionSave()
        }
        controller.onProjectIdentityChanged = { [weak self] in
            self?.saveMultiWindowSession()
        }
        controller.onProjectsListChanged = { [weak self] in
            self?.windowControllers.forEach { $0.invalidateProjectsCache() }
        }
        controller.onAgentControlConfigChanged = { [weak self] in
            self?.syncAgentControlServer()
            self?.refreshSettingsWindow()
        }
        controller.onRequestNewWindow = { [weak self] in
            self?.newWindow(nil)
        }
        controller.onRequestShowSettings = { [weak self] in
            self?.showSettings(nil)
        }
        controller.onOpenGitConsole = { [weak self] in
            self?.showGitConsole(nil)
        }
        controller.onRequestSelectTheme = { [weak self] theme in
            self?.selectTheme(theme)
        }
        controller.onRequestApplyTheme = { [weak self] theme in
            self?.applyAppTheme(theme)
        }
        controller.onPostNotification = { [weak self] title, body, workspaceID, tabID in
            self?.notificationManager.post(
                title: title,
                body: body,
                workspaceID: workspaceID,
                tabID: tabID
            )
        }
        windowControllers.append(controller)
        return controller
    }

    private func handleWindowWillClose(_ controller: MainWindowController) {
        if !isTerminating && windowControllers.count == 1 {
            // Preserve the last manually closed window so relaunch restores it.
            saveMultiWindowSession()
        scheduleLiveManifestPublish(immediate: true)
        }

        windowControllers.removeAll { $0 === controller }
        if lastActiveWindowController === controller {
            lastActiveWindowController = windowControllers.first
        }

        if !isTerminating {
            if !windowControllers.isEmpty {
                saveMultiWindowSession()
        scheduleLiveManifestPublish(immediate: true)
            }
            syncAgentControlServer()
            refreshSettingsWindow()
        }
    }

    private func scheduleMultiWindowSessionSave() {
        guard hasFinishedLaunching, !isTerminating else { return }
        pendingSessionSaveWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.saveMultiWindowSession()
        }
        pendingSessionSaveWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: item)
    }

    private func saveMultiWindowSession() {
        pendingSessionSaveWorkItem?.cancel()
        pendingSessionSaveWorkItem = nil

        let snapshots = windowControllers.map { controller in
            WindowSnapshot(
                id: controller.windowID,
                projectID: controller.projectID,
                frame: controller.currentWindowFrame
            )
        }
        let state = MultiWindowState(
            windows: snapshots,
            activeWindowID: activeWindowController?.windowID
        )
        try? projectStore.saveMultiWindow(state)
    }

    // MARK: - App-level Agent Control & Notifications

    private var restorationTransactionID: UUID? {
        if let index = CommandLine.arguments.firstIndex(of: "--restore-update"),
           CommandLine.arguments.indices.contains(index + 1) {
            return UUID(uuidString: CommandLine.arguments[index + 1])
        }
        return nil
    }

    private func startUpdateServer() {
        guard updateServer == nil, let identity = PersistentTerminalController.shared.processIdentity else { return }
        let parent = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("ht-update-\(geteuid())")
        let url = parent.appendingPathComponent("\(identity.pid)-\(identity.startSeconds).sock")
        let server = ControlSocketServer(socketURL: url, symlinkURL: nil) { [weak self] request in
            guard case .prepareUpdate(let id) = request, let self else { return .failure("Unsupported update request") }
            return await self.prepareUpdate(id)
        }
        do { try server.start(); updateServer = server }
        catch { NSLog("Hammertime update socket: %@", error.localizedDescription) }
    }

    private func prepareUpdate(_ id: UUID) async -> ControlResponse {
        do {
            try await updateCoordinator.prepare(transactionID: id, windows: windowControllers,
                activeWindowID: activeWindowController?.windowID, drainEvents: { [weak self] in
                    for task in self?.routeDeliveries.values.map({ $0 }) ?? [] { _ = await task.value }
                })
            // Return the CLI response before the GUI closes its sockets.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { NSApp.terminate(nil) }
            return .success
        } catch { return .failure(error.localizedDescription) }
    }

    func focusPersistentTerminal(_ reference: PersistentTerminalReference, openInSplit: Bool) -> Bool {
        for controller in windowControllers {
            if controller.focusPersistentTerminal(reference, openInSplit: openInSplit) { return true }
        }
        return false
    }

    private func restoreUpdate(_ id: UUID) async {
        do {
            if let index = CommandLine.arguments.firstIndex(of: "--update-store"),
               CommandLine.arguments.indices.contains(index + 1) {
                let expected = URL(fileURLWithPath: CommandLine.arguments[index + 1]).resolvingSymlinksInPath()
                guard expected == Self.storageBaseDirectory.resolvingSymlinksInPath() else { throw PersistentTerminalError.unsafePath(expected.path) }
            }
            let checkpoint = try await updateCoordinator.loadRestoration(transactionID: id)
            try await restoreWork(checkpoint, afterQuit: false)
        } catch { await showRestorationError(error, transactionID: id) }
    }

    private func restoreWork(_ checkpoint: UpdateCheckpoint, afterQuit: Bool) async throws {
        let handled = try await PersistentTerminalController.shared.restoreCheckpoint(checkpoint, socketPath: controlServer?.socketURL.path)
        for snapshot in checkpoint.windows {
            let store = projectStore
            let project = try await Task.detached {
                HammertimeProject.restoringCheckpoint(snapshot.project, over: try store.loadProjectForUpdate(id: snapshot.project.id))
            }.value
            let controller = makeWindowController(windowID: snapshot.window.id, project: project,
                initialFrame: snapshot.window.frame, cascadeFrom: nil, updateCheckpoint: snapshot)
            controller.showWindow(nil)
        }
        syncAgentControlServer()
        let routeStore = PersistentTerminalController.shared.store
        let routeOwner = try PersistentTerminalController.shared.owner
        let restoredSocket = controlServer?.socketURL.path
        try await Task.detached {
            for terminal in checkpoint.terminals {
                let ref = terminal.reference
                if try routeStore.record(for: ref)?.owner == routeOwner, try routeStore.hasControlRoute(for: ref) {
                    try routeStore.publishRoute(for: ref, owner: routeOwner, socketPath: restoredSocket)
                }
            }
        }.value
        hasFinishedLaunching = true
        lastActiveWindowController = windowControllers.first { $0.windowID == checkpoint.activeWindowID } ?? windowControllers.first
        lastActiveWindowController?.window?.makeKeyAndOrderFront(nil)
        applyAppTheme(currentTheme, force: true)
        observeSystemAppearanceChanges()
        scheduleLiveManifestPublish(immediate: true)
        for terminal in checkpoint.terminals {
            _ = await deliverControlRoute(routeID: terminal.reference.generationID, namespaceID: terminal.reference.namespaceID)
        }
        try await publishUpdateCapabilities()
        try await updateCoordinator.confirmReady(checkpoint, handled: handled, windows: windowControllers, afterQuit: afterQuit)
        saveMultiWindowSession()
        if afterQuit {
            let launchURLs = pendingOpenURLs + parseCLIURLs()
            pendingOpenURLs.removeAll()
            if !launchURLs.isEmpty { ensureActiveWindowController().openDroppedURLs(launchURLs) }
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    private func showRestorationError(_ error: any Error, transactionID: UUID?) async {
        await updateCoordinator.recordRestorationFailure(transactionID, error: error)
        let alert = NSAlert()
        alert.messageText = "Не удалось восстановить работу"
        alert.informativeText = error.localizedDescription + "\nСнимок несохранённых документов и живые терминалы сохранены."
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    private var isAgentControlEnabled: Bool {
        globalConfig.enableAgentControl || windowControllers.contains(where: \.isAgentControlEnabled)
    }

    private func startAgentControlServerIfNeeded() {
        notificationManager.onSelectTerminal = { [weak self] workspaceID, tabID in
            self?.focusTerminalFromNotification(workspaceID: workspaceID, tabID: tabID)
        }
        notificationManager.activateIfSupported()

        guard controlServer == nil else { return }
        let socketURL: URL
        let symlinkURL: URL?
        if Self.isDevMode {
            let devCacheDir = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Caches/Hammertime-Dev", isDirectory: true)
            socketURL = ControlSocketPath.socketURL(directory: devCacheDir)
            symlinkURL = nil
        } else {
            socketURL = ControlSocketPath.socketURL()
            symlinkURL = ControlSocketPath.symlinkURL()
        }
        let server = ControlSocketServer(socketURL: socketURL, symlinkURL: symlinkURL) { [weak self] request in
            if case .routeEvents(let routeID, let namespaceID) = request {
                guard let self else { return ControlResponse.failure("app shutting down") }
                return await self.deliverControlRoute(routeID: routeID, namespaceID: namespaceID)
            }
            return await MainActor.run {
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

    private func syncAgentControlServer() {
        guard isAgentControlEnabled else {
            controlServer?.stop()
            controlServer = nil
            return
        }
        startAgentControlServerIfNeeded()
    }

    private func focusTerminalFromNotification(workspaceID: UUID, tabID: UUID) {
        if let owner = windowControllers.first(where: { $0.containsWorkspace(id: workspaceID) }) {
            owner.focusTerminalWork(workspaceID: workspaceID, tabID: tabID)
            owner.window?.makeKeyAndOrderFront(nil)
            return
        }
        activeWindowController?.focusTerminalWork(workspaceID: workspaceID, tabID: tabID)
        activeWindowController?.window?.makeKeyAndOrderFront(nil)
    }

    private func deliverControlRoute(routeID: UUID, namespaceID: UUID) async -> ControlResponse {
        while let current = routeDeliveries[routeID] { _ = await current.value }
        let task = Task { [weak self] () -> ControlResponse in
            guard let self else { return .failure("app shutting down") }
            defer { self.routeDeliveries.removeValue(forKey: routeID) }
            let store = PersistentTerminalController.shared.store
            do {
                let owner = try PersistentTerminalController.shared.owner
                for _ in 0..<8 {
                    let route = try await Task.detached { try store.controlRoute(id: routeID, namespaceID: namespaceID) }.value
                    guard route.owner == owner, route.phase == .active,
                          let window = self.windowControllers.first(where: { $0.containsTerminalSession(id: route.reference.leafID) }) else {
                        return .failure("terminal is not ready")
                    }
                    if route.incomplete { window.noteIncompleteControlEvents(sessionID: route.reference.leafID) }
                    if route.pending.isEmpty && !route.deliveryInProgress { return .success }
                    let delivery = try await Task.detached {
                        try store.beginControlDelivery(routeID: routeID, namespaceID: namespaceID, owner: owner)
                    }.value
                    var complete = true
                    for entry in delivery.pending {
                        if !window.handleControlEvent(entry.event) { complete = false }
                    }
                    if delivery.incomplete || delivery.deliveryInProgress || !complete {
                        window.noteIncompleteControlEvents(sessionID: route.reference.leafID)
                    }
                    let delivered = complete
                    try await Task.detached {
                        try store.finishControlDelivery(routeID: routeID, namespaceID: namespaceID, owner: owner, complete: delivered)
                    }.value
                }
                return .failure("more events pending")
            } catch { return .failure(error.localizedDescription) }
        }
        routeDeliveries[routeID] = task
        return await task.value
    }

    private func handleControlRequest(_ request: ControlRequest) -> ControlResponse {
        guard !updateCoordinator.isSwitching else { return .failure("Интерфейс переключается на новую сборку. Повторите команду после подключения.") }
        switch request {
        case .routeEvents, .prepareUpdate:
            return .failure("route delivery requires asynchronous handler")
        case .event(let event):
            if let sessionID = event.sessionID {
                if let owner = windowControllers.first(where: { $0.containsTerminalSession(id: sessionID) }),
                   owner.handleControlEvent(event) {
                    return .success
                }
                return .failure("unknown session_id")
            }
            if event.cwd != nil {
                var ordered: [MainWindowController] = []
                if let active = activeWindowController {
                    ordered.append(active)
                }
                for controller in windowControllers where !ordered.contains(where: { $0 === controller }) {
                    ordered.append(controller)
                }
                for controller in ordered {
                    if controller.handleControlEvent(event) {
                        return .success
                    }
                }
            }
            return .failure("unknown session_id")

        case .open(let path, let line, let column, let sessionID):
            let fileURL = URL(fileURLWithPath: path).standardizedFileURL
            let target = resolveControlTargetWindow(sessionID: sessionID, fileURL: fileURL)
                ?? ensureActiveWindowController()
            return target.handleControlOpen(path: path, line: line, column: column, sessionID: sessionID)

        case .openStage(let targetString, let tab, let sessionID):
            let validated: StageTarget
            do {
                validated = try StageTargetValidator.validate(targetString)
            } catch {
                return .failure(error.localizedDescription)
            }
            let targetWindow: MainWindowController
            if case .localFile(let fileURL) = validated {
                targetWindow = resolveControlTargetWindow(sessionID: sessionID, fileURL: fileURL)
                    ?? ensureActiveWindowController()
            } else if let sessionID,
                      let matched = windowControllers.first(where: { $0.terminalLocation(forSessionID: sessionID) != nil }) {
                targetWindow = matched
            } else {
                targetWindow = ensureActiveWindowController()
            }
            return targetWindow.handleControlOpenStage(target: validated, tab: tab, sessionID: sessionID)

        case .diff(let path, let sessionID):
            let fileURL = URL(fileURLWithPath: path).standardizedFileURL
            let target = resolveControlTargetWindow(sessionID: sessionID, fileURL: fileURL)
                ?? ensureActiveWindowController()
            return target.handleControlDiff(path: path, sessionID: sessionID)

        case .notify(let sessionID, let title, let body):
            var workspaceID: UUID?
            var tabID: UUID?
            if let sessionID {
                for controller in windowControllers {
                    if let match = controller.terminalLocation(forSessionID: sessionID) {
                        workspaceID = match.workspaceID
                        tabID = match.tabID
                        break
                    }
                }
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

    private func resolveControlTargetWindow(sessionID: UUID?, fileURL: URL) -> MainWindowController? {
        if let sessionID,
           let owner = windowControllers.first(where: { $0.containsTerminalSession(id: sessionID) }) {
            return owner
        }
        if let active = activeWindowController, active.containsWorkspace(containingFileURL: fileURL) {
            return active
        }
        if let owner = windowControllers.first(where: { $0.containsWorkspace(containingFileURL: fileURL) }) {
            return owner
        }
        return activeWindowController
    }

    // MARK: - App-level Settings, Keymaps, Onboarding, Themes & Hooks

    private var currentTheme: HammertimeTheme {
        activeWindowController?.currentTheme ?? globalConfig.theme
    }

    private var availableThemePalettes: [HammertimeColorPalette] {
        activeWindowController?.availableThemePalettes ?? globalConfig.availableThemes()
    }

    private func makeSettingsState() -> SettingsWindowController.State {
        SettingsWindowController.State(
            editableSettings: HammertimeConfigWriter.EditableSettings(config: globalConfig),
            keybindings: globalConfig.keybindings,
            allowCtrlShortcutsInTerminal: globalConfig.allowCtrlShortcutsInTerminal,
            availablePalettes: availableThemePalettes,
            agents: globalConfig.agents,
            pluginHookAgents: activeWindowController?.pluginAgentsWithHooks()
                ?? globalConfig.agents.filter { $0.installHooksCommand != nil || $0.uninstallHooksCommand != nil },
            isAgentControlEffective: isAgentControlEnabled,
            activeProjectConfigURL: activeWindowController?.activeProjectConfigURL
        )
    }

    private func applyGlobalKeybindingsUpdate(
        _ keybindings: [KeybindingAction: KeybindingShortcut],
        allowCtrlShortcutsInTerminal: Bool
    ) {
        do {
            try HammertimeConfigWriter.updateGlobalKeybindings(
                keybindings,
                allowCtrlShortcutsInTerminal: allowCtrlShortcutsInTerminal
            )
        } catch {
            showAppErrorAlert(error)
            return
        }

        globalConfig.keybindings = keybindings
        globalConfig.allowCtrlShortcutsInTerminal = allowCtrlShortcutsInTerminal
        for controller in windowControllers {
            controller.applyBroadcastKeybindingsUpdate(
                keybindings,
                allowCtrlShortcutsInTerminal: allowCtrlShortcutsInTerminal
            )
        }
        applyKeybindingsToApp()
        refreshSettingsWindow()
    }

    private func applyKeybindingsToApp() {
        for action in KeybindingAction.allCases {
            if let item = actionMenuItems[action] {
                globalConfig.shortcut(for: action).apply(to: item)
            }
        }
        TerminalShortcutYieldRegistry.shared.update(from: globalConfig)
        keymapsController?.updateKeybindings(globalConfig.keybindings)
    }

    private func refreshSettingsWindow() {
        settingsController?.update(state: makeSettingsState())
    }

    private func applyGlobalSettingsUpdate(_ editable: HammertimeConfigWriter.EditableSettings) {
        do {
            try HammertimeConfigWriter.updateGlobalSettings(editable)
        } catch {
            showAppErrorAlert(error)
            return
        }

        let clampedTabLimit = max(0, editable.tabLimit)
        globalConfig.theme = editable.theme
        globalConfig.editorFontName = editable.editorFontName
        globalConfig.editorFontSize = editable.editorFontSize
        globalConfig.tabWidth = editable.tabWidth
        globalConfig.tabLimit = clampedTabLimit
        globalConfig.formatOnSave = editable.formatOnSave
        globalConfig.enableAgentControl = editable.enableAgentControl
        globalConfig.sessionRestoreMode = editable.sessionRestoreMode

        for controller in windowControllers {
            controller.applyBroadcastSettingsUpdate(editable)
        }

        syncAgentControlServer()
        applyAppTheme(editable.theme, force: true)
        refreshSettingsWindow()
    }

    private func applyGlobalAgentsUpdate(_ agents: [AgentPreset]) {
        do {
            try HammertimeConfigWriter.updateGlobalAgents(agents)
        } catch {
            showAppErrorAlert(error)
            return
        }

        globalConfig.agents = agents
        for controller in windowControllers {
            controller.applyBroadcastAgentsUpdate(agents)
        }
        refreshSettingsWindow()
    }

    private func selectTheme(_ theme: HammertimeTheme) {
        var editable = HammertimeConfigWriter.EditableSettings(config: globalConfig)
        editable.theme = theme
        do {
            try HammertimeConfigWriter.updateGlobalSettings(editable)
        } catch {
            showAppErrorAlert(error)
            return
        }

        globalConfig.theme = theme
        for controller in windowControllers {
            controller.applyBroadcastTheme(theme)
        }
        applyAppTheme(theme, force: true)
        refreshSettingsWindow()
    }

    static func applyGlobalAppearance(theme: HammertimeTheme, palette: HammertimeColorPalette?, force: Bool = false) {
        HTColors.activePalette = palette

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

        TerminalControllerPool.shared.applyTheme(theme, palette: palette, force: force)
    }

    private func observeSystemAppearanceChanges() {
        systemAppearanceObservation?.invalidate()
        systemAppearanceObservation = NSApp.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self, self.currentTheme == .system else { return }
                self.lastAppliedTheme = nil
                self.lastAppliedPalette = nil
                TerminalControllerPool.shared.applyTheme(.system, palette: nil, force: true)
                for controller in self.windowControllers {
                    controller.refreshWindowTheme(theme: .system, palette: nil)
                }
            }
        }
    }

    private func applyAppTheme(_ theme: HammertimeTheme, force: Bool = false) {
        let palette = (activeWindowController?.resolvePalette(for: theme)) ?? globalConfig.resolvePalette(for: theme)
        if !force, lastAppliedTheme == theme, lastAppliedPalette == palette {
            return
        }
        lastAppliedTheme = theme
        lastAppliedPalette = palette
        Self.applyGlobalAppearance(theme: theme, palette: palette, force: force)
        for controller in windowControllers {
            controller.refreshWindowTheme(theme: theme, palette: palette)
        }
        onboardingController?.updateSelectedTheme(theme)
        keymapsController?.refreshTheme()
        settingsController?.refreshTheme()
        gitConsoleController?.refreshTheme()
    }

    private func openGlobalConfigFile() {
        do {
            let url = try HammertimeConfigWriter.ensureGlobalConfigFile(defaults: globalConfig)
            ensureActiveWindowController().openFileInMainWindow(url)
        } catch {
            showAppErrorAlert(error)
        }
    }

    private func openProjectConfigFile() {
        activeWindowController?.openProjectConfigFile()
    }

    private func toggleClaudeCodeHooks() {
        guard isAgentControlEnabled else { return }
        do {
            if Self.areClaudeHooksInstalled() {
                try ClaudeHooksInstaller.uninstall()
                showAppAlert(
                    title: "Claude Code Hooks Uninstalled",
                    message: "Removed Hammertime hooks from \(ClaudeHooksInstaller.defaultSettingsURL.path)."
                )
            } else {
                guard let hammerPath = Self.resolveHammerCLIPath() else {
                    showAppAlert(
                        title: "Cannot Install Claude Code Hooks",
                        message: "Could not locate the hammer CLI binary next to the app executable.",
                        style: .warning
                    )
                    return
                }
                try ClaudeHooksInstaller.install(hammerExecutablePath: hammerPath)
                showAppAlert(
                    title: "Claude Code Hooks Installed",
                    message: "Added Hammertime hooks to \(ClaudeHooksInstaller.defaultSettingsURL.path)."
                )
            }
        } catch {
            showAppErrorAlert(error)
        }
    }

    private func toggleAntigravityHooks() {
        guard isAgentControlEnabled else { return }
        do {
            if Self.areAntigravityHooksInstalled() {
                try AgyHooksInstaller.uninstall()
                showAppAlert(
                    title: "Antigravity Hooks Uninstalled",
                    message: "Removed Hammertime hooks from \(AgyHooksInstaller.defaultHooksURL.path)."
                )
            } else {
                guard let hammerPath = Self.resolveHammerCLIPath() else {
                    showAppAlert(
                        title: "Cannot Install Antigravity Hooks",
                        message: "Could not locate the hammer CLI binary next to the app executable.",
                        style: .warning
                    )
                    return
                }
                try AgyHooksInstaller.install(hammerExecutablePath: hammerPath)
                showAppAlert(
                    title: "Antigravity Hooks Installed",
                    message: "Added Hammertime hooks to \(AgyHooksInstaller.defaultHooksURL.path)."
                )
            }
        } catch {
            showAppErrorAlert(error)
        }
    }

    private func toggleCodexHooks() {
        guard isAgentControlEnabled else { return }
        do {
            let hooksURL = CodexHooksInstaller.defaultHooksURL
            if Self.areCodexHooksInstalled(hooksURL: hooksURL) {
                try CodexHooksInstaller.uninstall(hooksURL: hooksURL)
                showAppAlert(
                    title: "Codex Hooks Uninstalled",
                    message: "Removed Hammertime hooks from \(hooksURL.path)."
                )
            } else {
                guard let hammerPath = Self.resolveHammerCLIPath() else {
                    showAppAlert(
                        title: "Cannot Install Codex Hooks",
                        message: "Could not locate the hammer CLI binary next to the app executable.",
                        style: .warning
                    )
                    return
                }
                try CodexHooksInstaller.install(hooksURL: hooksURL, hammerExecutablePath: hammerPath)
                showAppAlert(
                    title: "Codex Hooks Installed",
                    message: "Added Hammertime hooks to \(hooksURL.path)."
                )
            }
        } catch {
            showAppErrorAlert(error)
        }
    }

    private func toggleAgentHookFromOnboarding(_ provider: OnboardingAgentHookProvider) -> Result<Bool, Error> {
        if !isAgentControlEnabled {
            var editable = HammertimeConfigWriter.EditableSettings(config: globalConfig)
            editable.enableAgentControl = true
            applyGlobalSettingsUpdate(editable)
        }

        do {
            switch provider {
            case .claudeCode:
                if Self.areClaudeHooksInstalled() {
                    try ClaudeHooksInstaller.uninstall()
                    return .success(false)
                }
                guard let hammerPath = Self.resolveHammerCLIPath() else {
                    return .failure(NSError(
                        domain: "HammertimeOnboardingHooks",
                        code: 1,
                        userInfo: [NSLocalizedDescriptionKey: "Could not locate the hammer CLI binary next to the app executable."]
                    ))
                }
                try ClaudeHooksInstaller.install(hammerExecutablePath: hammerPath)
                return .success(true)

            case .codex:
                let hooksURL = CodexHooksInstaller.defaultHooksURL
                if Self.areCodexHooksInstalled(hooksURL: hooksURL) {
                    try CodexHooksInstaller.uninstall(hooksURL: hooksURL)
                    return .success(false)
                }
                guard let hammerPath = Self.resolveHammerCLIPath() else {
                    return .failure(NSError(
                        domain: "HammertimeOnboardingHooks",
                        code: 1,
                        userInfo: [NSLocalizedDescriptionKey: "Could not locate the hammer CLI binary next to the app executable."]
                    ))
                }
                try CodexHooksInstaller.install(hooksURL: hooksURL, hammerExecutablePath: hammerPath)
                return .success(true)

            case .antigravity:
                if Self.areAntigravityHooksInstalled() {
                    try AgyHooksInstaller.uninstall()
                    return .success(false)
                }
                guard let hammerPath = Self.resolveHammerCLIPath() else {
                    return .failure(NSError(
                        domain: "HammertimeOnboardingHooks",
                        code: 1,
                        userInfo: [NSLocalizedDescriptionKey: "Could not locate the hammer CLI binary next to the app executable."]
                    ))
                }
                try AgyHooksInstaller.install(hammerExecutablePath: hammerPath)
                return .success(true)
            }
        } catch {
            return .failure(error)
        }
    }

    private func runPluginAgentHooks(agent: AgentPreset, install: Bool) {
        guard isAgentControlEnabled else { return }
        guard let command = install ? agent.installHooksCommand : agent.uninstallHooksCommand else { return }
        let workspaceRoot = activeWindowController?.activeWorkspaceRootURL
        let socketPath = controlServer?.socketURL.path
        let cliPath = Self.resolveHammerCLIPath()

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
                    self.showAppAlert(title: "\(agent.name) Hooks \(actionWord)", message: message)
                }
            } catch {
                await MainActor.run {
                    let actionWord = install ? "Install" : "Uninstall"
                    self.showAppAlert(
                        title: "Failed to \(actionWord) \(agent.name) Hooks",
                        message: error.localizedDescription,
                        style: .warning
                    )
                }
            }
        }
    }

    static func resolveHammerCLIPath() -> String? {
        if let execURL = Bundle.main.executableURL {
            let candidate = execURL.deletingLastPathComponent().appendingPathComponent("hammer")
            if FileManager.default.isExecutableFile(atPath: candidate.path) {
                return candidate.path
            }
        }
        if let firstArg = CommandLine.arguments.first {
            let execURL = URL(fileURLWithPath: firstArg).standardizedFileURL
            let candidate = execURL.deletingLastPathComponent().appendingPathComponent("hammer")
            if FileManager.default.isExecutableFile(atPath: candidate.path) {
                return candidate.path
            }
        }
        return nil
    }

    static func areClaudeHooksInstalled() -> Bool {
        guard let hammerPath = resolveHammerCLIPath() else { return false }
        return ClaudeHooksInstaller.isInstalled(expectedExecutablePath: hammerPath)
    }

    static func areAntigravityHooksInstalled() -> Bool {
        guard let hammerPath = resolveHammerCLIPath() else { return false }
        return AgyHooksInstaller.isInstalled(expectedExecutablePath: hammerPath)
    }

    static func areCodexHooksInstalled(hooksURL: URL = CodexHooksInstaller.defaultHooksURL) -> Bool {
        guard let hammerPath = resolveHammerCLIPath() else { return false }
        return CodexHooksInstaller.isInstalled(hooksURL: hooksURL, expectedExecutablePath: hammerPath)
    }

    private func refreshInstalledHooksIfNeeded() {
        guard !Self.isDevMode else { return }
        guard let hammerPath = Self.resolveHammerCLIPath() else { return }
        _ = try? ClaudeHooksInstaller.refreshIfInstalled(hammerExecutablePath: hammerPath)
        _ = try? AgyHooksInstaller.refreshIfInstalled(hammerExecutablePath: hammerPath)
        _ = try? CodexHooksInstaller.refreshIfInstalled(
            hooksURL: CodexHooksInstaller.defaultHooksURL,
            hammerExecutablePath: hammerPath
        )
    }

    private func showAppAlert(
        title: String,
        message: String,
        style: NSAlert.Style = .informational
    ) {
        let alert = NSAlert()
        alert.alertStyle = style
        alert.messageText = title
        alert.informativeText = message
        alert.hideAppIcon()
        if let window = settingsController?.window ?? activeWindowController?.window {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    private func showAppErrorAlert(_ error: Error) {
        let alert = NSAlert(error: error)
        alert.hideAppIcon()
        if let window = settingsController?.window ?? activeWindowController?.window {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    // MARK: - Menu Actions

    @objc private func newWindow(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.canCreateDirectories = true
        panel.prompt = "Open"

        guard panel.runModal() == .OK, let url = panel.url else { return }
        let project = makeFreshProject(initialDirectory: url)
        _ = openWindow(for: project)
    }

    @objc private func openProjectInNewWindowMenuItem(_ sender: NSMenuItem) {
        guard let projectID = sender.representedObject as? UUID else { return }
        if let existing = windowControllers.first(where: { $0.projectID == projectID }) {
            existing.showWindow(nil)
            existing.window?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        guard let project = projectStore.loadProject(id: projectID) else { return }
        _ = openWindow(for: project)
    }

    @objc private func newFile(_ sender: Any?) {
        ensureActiveWindowController().promptNewFile()
    }

    @objc private func openProject(_ sender: Any?) {
        ensureActiveWindowController().promptOpenProject()
    }

    @objc private func quickOpen(_ sender: Any?) {
        activeWindowController?.showQuickOpen()
    }

    @objc private func showRecentAndAgentFiles(_ sender: Any?) {
        activeWindowController?.showRecentAndAgentFiles()
    }

    @objc private func findInFiles(_ sender: Any?) {
        activeWindowController?.showFindInFiles()
    }

    @objc private func sendSelectionToAgent(_ sender: Any?) {
        activeWindowController?.sendSelectionToAgent()
    }

    @objc private func formatDocument(_ sender: Any?) {
        activeWindowController?.formatActiveDocument()
    }

    @objc private func toggleLineComment(_ sender: Any?) {
        activeWindowController?.toggleLineCommentInActiveEditor()
    }

    @objc private func moveLinesUp(_ sender: Any?) {
        activeWindowController?.moveLinesInActiveEditor(.up)
    }

    @objc private func moveLinesDown(_ sender: Any?) {
        activeWindowController?.moveLinesInActiveEditor(.down)
    }

    @objc private func saveActiveFile(_ sender: Any?) {
        activeWindowController?.saveActiveFile()
    }

    @objc private func closeActiveTab(_ sender: Any?) {
        activeWindowController?.closeActiveTab()
    }

    @objc private func commitChanges(_ sender: Any?) {
        activeWindowController?.commitFromShortcut()
    }

    @objc private func gitAmendLastCommit(_ sender: Any?) {
        activeWindowController?.focusCommitInput(amend: true)
    }

    @objc private func gitFetch(_ sender: Any?) {
        activeWindowController?.gitFetch()
    }

    @objc private func gitPull(_ sender: Any?) {
        activeWindowController?.gitPull()
    }

    @objc private func gitPush(_ sender: Any?) {
        activeWindowController?.gitPush()
    }

    @objc private func gitForcePush(_ sender: Any?) {
        activeWindowController?.gitForcePush()
    }

    @objc private func gitStageAll(_ sender: Any?) {
        activeWindowController?.gitStageAll()
    }

    @objc private func gitUnstageAll(_ sender: Any?) {
        activeWindowController?.gitUnstageAll()
    }

    @objc private func gitStashChanges(_ sender: Any?) {
        activeWindowController?.promptStashChanges()
    }

    @objc private func gitPopLatestStash(_ sender: Any?) {
        activeWindowController?.gitPopStash(reference: nil)
    }

    @objc private func gitNewBranch(_ sender: Any?) {
        activeWindowController?.promptNewBranch()
    }

    @objc private func nextDiffChange(_ sender: Any?) {
        activeWindowController?.nextDiffChange()
    }

    @objc private func previousDiffChange(_ sender: Any?) {
        activeWindowController?.previousDiffChange()
    }

    @objc private func newTerminalTab(_ sender: Any?) {
        activeWindowController?.newTerminalTabFromShortcut()
    }

    @objc private func splitTerminalVertically(_ sender: Any?) {
        activeWindowController?.splitTerminalFromShortcut(axis: .vertical)
    }

    @objc private func splitTerminalHorizontally(_ sender: Any?) {
        activeWindowController?.splitTerminalFromShortcut(axis: .horizontal)
    }

    @objc private func jumpToNextAttentionTerminal(_ sender: Any?) {
        activeWindowController?.jumpToNextAttentionTerminal()
    }

    @objc private func openSessionRadar(_ sender: Any?) {
        activeWindowController?.showSessionRadar()
    }

    @objc private func showSettings(_ sender: Any?) {
        presentSettings(initialTab: nil)
    }

    private func presentSettings(initialTab: SettingsWindowController.Tab?) {
        if let existing = settingsController {
            existing.update(state: makeSettingsState())
            if let initialTab {
                existing.selectTab(initialTab)
            }
            existing.present(relativeTo: activeWindowController?.window)
            return
        }

        let controller = SettingsWindowController(state: makeSettingsState())
        controller.onUpdateSettings = { [weak self] editable in
            self?.applyGlobalSettingsUpdate(editable)
        }
        controller.onUpdateKeybindings = { [weak self] keybindings, allowCtrl in
            self?.applyGlobalKeybindingsUpdate(keybindings, allowCtrlShortcutsInTerminal: allowCtrl)
        }
        controller.onUpdateAgents = { [weak self] agents in
            self?.applyGlobalAgentsUpdate(agents)
        }
        controller.onToggleClaudeHooks = { [weak self] in
            self?.toggleClaudeCodeHooks()
        }
        controller.onToggleAntigravityHooks = { [weak self] in
            self?.toggleAntigravityHooks()
        }
        controller.onToggleCodexHooks = { [weak self] in
            self?.toggleCodexHooks()
        }
        controller.onRunPluginAgentHooks = { [weak self] agent, install in
            self?.runPluginAgentHooks(agent: agent, install: install)
        }
        controller.onOpenGlobalConfig = { [weak self] in
            self?.openGlobalConfigFile()
        }
        controller.onOpenProjectConfig = { [weak self] in
            self?.openProjectConfigFile()
        }
        controller.onDismiss = { [weak self] in
            self?.settingsController = nil
        }
        settingsController = controller
        if let initialTab {
            controller.selectTab(initialTab)
        }
        controller.present(relativeTo: activeWindowController?.window)
    }

    @objc private func showCommandPalette(_ sender: Any?) {
        activeWindowController?.showCommandPalette()
    }

    @objc private func showOnboarding(_ sender: Any?) {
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
                    domain: "HammertimeOnboardingHooks",
                    code: 2,
                    userInfo: [NSLocalizedDescriptionKey: "Application delegate is no longer available."]
                ))
            }
            return self.toggleAgentHookFromOnboarding(provider)
        }
        controller.onOpenFolder = { [weak self] in
            self?.ensureActiveWindowController().promptOpenProject()
        }
        controller.onDismiss = { [weak self] in
            self?.onboardingController = nil
        }
        onboardingController = controller
        controller.present(relativeTo: activeWindowController?.window)
    }

    @objc private func showKeymaps(_ sender: Any?) {
        guard keymapsController == nil else {
            keymapsController?.updateKeybindings(globalConfig.keybindings)
            keymapsController?.window?.makeKeyAndOrderFront(nil)
            return
        }
        let controller = KeymapsWindowController()
        controller.updateKeybindings(globalConfig.keybindings)
        controller.onCustomizeShortcuts = { [weak self] in
            self?.presentSettings(initialTab: .shortcuts)
        }
        controller.onDismiss = { [weak self] in
            self?.keymapsController = nil
        }
        keymapsController = controller
        controller.present(relativeTo: activeWindowController?.window)
    }

    @objc private func showGitConsole(_ sender: Any?) {
        if let existing = gitConsoleController {
            existing.update(entries: gitConsoleEntries)
            existing.present(relativeTo: activeWindowController?.window)
            return
        }
        let controller = GitConsoleWindowController(entries: gitConsoleEntries)
        controller.onClear = { [weak self] in
            self?.clearGitCommandLog()
        }
        controller.onDismiss = { [weak self] in
            self?.gitConsoleController = nil
        }
        gitConsoleController = controller
        controller.present(relativeTo: activeWindowController?.window)
    }

    private func recordGitCommandLog(_ entry: GitCommandLogEntry) {
        gitConsoleEntries.append(entry)
        if gitConsoleEntries.count > 200 {
            gitConsoleEntries.removeFirst(gitConsoleEntries.count - 200)
        }
        gitConsoleController?.update(entries: gitConsoleEntries)
    }

    private func clearGitCommandLog() {
        gitConsoleEntries.removeAll()
        gitConsoleController?.update(entries: gitConsoleEntries)
    }

    @objc private func showAbout(_ sender: Any?) {
        let info = Bundle.main.infoDictionary
        let appName = (info?["CFBundleDisplayName"] as? String)
            ?? (Self.isDevMode ? "Hammertime Dev" : "Hammertime")
        let shortVersion = (info?["CFBundleShortVersionString"] as? String)
            .flatMap { $0.isEmpty ? nil : $0 } ?? "Dev"
        let buildVersion = (info?["CFBundleVersion"] as? String)
            .flatMap { $0.isEmpty ? nil : $0 } ?? ""
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: appName,
            .applicationVersion: shortVersion,
            .version: buildVersion,
        ])
    }

    @objc private func selectThemeMenuItem(_ sender: NSMenuItem) {
        guard let rawTheme = sender.representedObject as? String,
              let theme = HammertimeTheme(rawValue: rawTheme) else { return }
        selectTheme(theme)
    }

    @objc private func openProjectTree(_ sender: Any?) {
        activeWindowController?.openProjectTreeInActiveWorkspace()
    }

    @objc private func toggleTerminalsSidebar(_ sender: Any?) {
        activeWindowController?.toggleSidebar(section: .workspaces)
    }

    @objc private func toggleGitSidebar(_ sender: Any?) {
        activeWindowController?.toggleSidebar(section: .git)
    }

    @objc private func toggleGitLogDock(_ sender: Any?) {
        activeWindowController?.toggleGitLogDock()
    }

    @objc private func toggleRightStagePanel(_ sender: Any?) {
        activeWindowController?.toggleRightStagePanel()
    }

    @objc private func openActiveInRightStage(_ sender: Any?) {
        activeWindowController?.openActiveInRightStage()
    }

    @objc private func openActiveOrFirstDiff(_ sender: Any?) {
        activeWindowController?.openActiveOrFirstDiff()
    }

    @objc private func splitMainPaneRight(_ sender: Any?) {
        activeWindowController?.splitActiveMainGroup(axis: .vertical)
    }

    @objc private func splitMainPaneDown(_ sender: Any?) {
        activeWindowController?.splitActiveMainGroup(axis: .horizontal)
    }

    private func makeMainMenu() -> NSMenu {
        actionMenuItems.removeAll()
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About Hammertime", action: #selector(showAbout(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Settings…", action: #selector(showSettings(_:)), keyEquivalent: ",")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Hammertime", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let fileMenuItem = NSMenuItem()
        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(withTitle: "New File...", action: #selector(newFile(_:)), keyEquivalent: "n")
        let newWindowItem = NSMenuItem(title: "New Window", action: nil, keyEquivalent: "")
        let newWindowMenu = NSMenu(title: "New Window")
        newWindowMenu.delegate = self
        self.newWindowMenu = newWindowMenu
        populateNewWindowMenu(newWindowMenu)
        newWindowItem.submenu = newWindowMenu
        fileMenu.addItem(newWindowItem)
        fileMenu.addItem(withTitle: "Open...", action: #selector(openProject(_:)), keyEquivalent: "o")
        let quickOpenItem = fileMenu.addItem(withTitle: "Quick Open...", action: #selector(quickOpen(_:)), keyEquivalent: "o")
        quickOpenItem.keyEquivalentModifierMask = [.command, .shift]
        actionMenuItems[.quickOpen] = quickOpenItem
        let recentFilesItem = fileMenu.addItem(withTitle: "Recent & Agent Files...", action: #selector(showRecentAndAgentFiles(_:)), keyEquivalent: "e")
        recentFilesItem.keyEquivalentModifierMask = [.command, .shift]
        actionMenuItems[.recentFiles] = recentFilesItem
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
        actionMenuItems[.findInFiles] = findInFilesItem
        editMenu.addItem(.separator())
        let sendSelectionItem = editMenu.addItem(
            withTitle: "Send Selection to Agent",
            action: #selector(sendSelectionToAgent(_:)),
            keyEquivalent: "l"
        )
        sendSelectionItem.keyEquivalentModifierMask = [.command, .shift]
        actionMenuItems[.sendSelectionToAgent] = sendSelectionItem
        let formatDocumentItem = editMenu.addItem(
            withTitle: "Format Document",
            action: #selector(formatDocument(_:)),
            keyEquivalent: "f"
        )
        formatDocumentItem.keyEquivalentModifierMask = [.option, .shift]
        actionMenuItems[.formatDocument] = formatDocumentItem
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
        actionMenuItems[.commandPalette] = commandPaletteItem
        let themeMenuItem = NSMenuItem(title: "Theme", action: nil, keyEquivalent: "")
        let themeMenu = NSMenu(title: "Theme")
        themeMenu.delegate = self
        self.themeMenu = themeMenu
        themeMenuItem.submenu = themeMenu
        viewMenu.addItem(themeMenuItem)
        viewMenu.addItem(.separator())
        let projectFilesItem = viewMenu.addItem(withTitle: "Project Files", action: #selector(openProjectTree(_:)), keyEquivalent: "1")
        actionMenuItems[.toggleProjectTree] = projectFilesItem
        let workspacesItem = viewMenu.addItem(withTitle: "Workspaces & Terminals", action: #selector(toggleTerminalsSidebar(_:)), keyEquivalent: "2")
        actionMenuItems[.toggleWorkspaces] = workspacesItem
        let gitSidebarItem = viewMenu.addItem(withTitle: "Git", action: #selector(toggleGitSidebar(_:)), keyEquivalent: "9")
        actionMenuItems[.toggleGitSidebar] = gitSidebarItem
        let gitLogViewItem = viewMenu.addItem(withTitle: "Git Log", action: #selector(toggleGitLogDock(_:)), keyEquivalent: "9")
        gitLogViewItem.keyEquivalentModifierMask = [.command, .shift]
        actionMenuItems[.toggleGitLog] = gitLogViewItem
        let stageViewItem = viewMenu.addItem(withTitle: "Stage Panel", action: #selector(toggleRightStagePanel(_:)), keyEquivalent: "e")
        stageViewItem.keyEquivalentModifierMask = [.command]
        actionMenuItems[.toggleStagePanel] = stageViewItem
        let openInStageItem = viewMenu.addItem(withTitle: "Open File / Diff in Stage", action: #selector(openActiveInRightStage(_:)), keyEquivalent: "e")
        openInStageItem.keyEquivalentModifierMask = [.command, .option]
        actionMenuItems[.openInStage] = openInStageItem
        viewMenu.addItem(.separator())
        let splitRightItem = viewMenu.addItem(withTitle: "Split Pane Right", action: #selector(splitMainPaneRight(_:)), keyEquivalent: "\\")
        actionMenuItems[.splitPaneRight] = splitRightItem
        let splitDownItem = viewMenu.addItem(withTitle: "Split Pane Down", action: #selector(splitMainPaneDown(_:)), keyEquivalent: "\\")
        splitDownItem.keyEquivalentModifierMask = [.command, .shift]
        actionMenuItems[.splitPaneDown] = splitDownItem
        viewMenuItem.submenu = viewMenu
        mainMenu.addItem(viewMenuItem)

        let gitMenuItem = NSMenuItem()
        let gitMenu = NSMenu(title: "Git")
        let openDiffMenuItem = gitMenu.addItem(withTitle: "Open / Toggle Diff", action: #selector(openActiveOrFirstDiff(_:)), keyEquivalent: "d")
        openDiffMenuItem.keyEquivalentModifierMask = [.control]
        actionMenuItems[.openDiff] = openDiffMenuItem
        let commitMenuItem = gitMenu.addItem(withTitle: "Commit", action: #selector(commitChanges(_:)), keyEquivalent: "k")
        actionMenuItems[.commitChanges] = commitMenuItem
        gitMenu.addItem(withTitle: "Amend Last Commit", action: #selector(gitAmendLastCommit(_:)), keyEquivalent: "")
        gitMenu.addItem(.separator())
        gitMenu.addItem(withTitle: "Fetch", action: #selector(gitFetch(_:)), keyEquivalent: "")
        gitMenu.addItem(withTitle: "Pull", action: #selector(gitPull(_:)), keyEquivalent: "")
        gitMenu.addItem(withTitle: "Push", action: #selector(gitPush(_:)), keyEquivalent: "")
        gitMenu.addItem(withTitle: "Force Push...", action: #selector(gitForcePush(_:)), keyEquivalent: "")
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
        gitMenu.addItem(.separator())
        gitMenu.addItem(withTitle: "Git Log…", action: #selector(toggleGitLogDock(_:)), keyEquivalent: "")
        gitMenu.addItem(withTitle: "Git Console...", action: #selector(showGitConsole(_:)), keyEquivalent: "")
        gitMenuItem.submenu = gitMenu
        mainMenu.addItem(gitMenuItem)

        let terminalMenuItem = NSMenuItem()
        let terminalMenu = NSMenu(title: "Terminal")
        let newTermItem = terminalMenu.addItem(withTitle: "New Terminal Tab", action: #selector(newTerminalTab(_:)), keyEquivalent: "t")
        actionMenuItems[.newTerminal] = newTermItem
        let splitVertTermItem = terminalMenu.addItem(withTitle: "Split Vertically", action: #selector(splitTerminalVertically(_:)), keyEquivalent: "d")
        actionMenuItems[.splitTerminalVertically] = splitVertTermItem
        let splitHorizItem = terminalMenu.addItem(
            withTitle: "Split Horizontally",
            action: #selector(splitTerminalHorizontally(_:)),
            keyEquivalent: "d"
        )
        splitHorizItem.keyEquivalentModifierMask = [.command, .shift]
        actionMenuItems[.splitTerminalHorizontally] = splitHorizItem
        terminalMenu.addItem(.separator())
        let nextAttnItem = terminalMenu.addItem(
            withTitle: "Next Attention Terminal",
            action: #selector(jumpToNextAttentionTerminal(_:)),
            keyEquivalent: "j"
        )
        actionMenuItems[.nextAttentionTerminal] = nextAttnItem
        let sessionRadarItem = terminalMenu.addItem(
            withTitle: "Live CLI Session Radar…",
            action: #selector(openSessionRadar(_:)),
            keyEquivalent: "a"
        )
        sessionRadarItem.keyEquivalentModifierMask = [.command, .shift]
        actionMenuItems[.openSessionRadar] = sessionRadarItem
        terminalMenuItem.submenu = terminalMenu
        mainMenu.addItem(terminalMenuItem)

        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenu.addItem(.separator())
        windowMenu.addItem(withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)
        NSApp.windowsMenu = windowMenu

        let helpMenuItem = NSMenuItem()
        let helpMenu = NSMenu(title: "Help")
        helpMenu.addItem(withTitle: "Welcome Guide", action: #selector(showOnboarding(_:)), keyEquivalent: "")
        helpMenu.addItem(withTitle: "Keyboard Shortcuts", action: #selector(showKeymaps(_:)), keyEquivalent: "")
        helpMenu.addItem(.separator())
        helpMenu.addItem(withTitle: "About Hammertime", action: #selector(showAbout(_:)), keyEquivalent: "")
        helpMenuItem.submenu = helpMenu
        mainMenu.addItem(helpMenuItem)
        NSApp.helpMenu = helpMenu

        return mainMenu
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if updateCoordinator.isSwitching { return false }
        if menuItem.action == #selector(sendSelectionToAgent(_:)) {
            return activeWindowController?.canSendSelectionToAgent ?? false
        }
        if menuItem.action == #selector(formatDocument(_:)) {
            return activeWindowController?.canFormatActiveDocument ?? false
        }
        if menuItem.action == #selector(toggleLineComment(_:))
            || menuItem.action == #selector(moveLinesUp(_:))
            || menuItem.action == #selector(moveLinesDown(_:)) {
            return activeWindowController?.canEditActiveDocument ?? false
        }
        if menuItem.action == #selector(nextDiffChange(_:))
            || menuItem.action == #selector(previousDiffChange(_:)) {
            return activeWindowController?.canNavigateDiffChanges ?? false
        }
        if menuItem.action == #selector(gitFetch(_:))
            || menuItem.action == #selector(gitPull(_:))
            || menuItem.action == #selector(gitPush(_:))
            || menuItem.action == #selector(gitForcePush(_:)) {
            return activeWindowController?.canRunGitRemoteOperation ?? false
        }
        if menuItem.action == #selector(gitStageAll(_:)) {
            return activeWindowController?.canStageAllGitChanges ?? false
        }
        if menuItem.action == #selector(gitUnstageAll(_:)) {
            return activeWindowController?.canUnstageAllGitChanges ?? false
        }
        if menuItem.action == #selector(gitStashChanges(_:)) {
            return activeWindowController?.canStashGitChanges ?? false
        }
        if menuItem.action == #selector(gitPopLatestStash(_:)) {
            return activeWindowController?.canPopGitStash ?? false
        }
        if menuItem.action == #selector(gitNewBranch(_:))
            || menuItem.action == #selector(gitAmendLastCommit(_:)) {
            return activeWindowController?.hasActiveGitRepository ?? false
        }
        return true
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === themeMenu {
            populateThemeMenu(menu)
        } else if menu === newWindowMenu {
            populateNewWindowMenu(menu)
        }
    }

    private func populateNewWindowMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        let projects = projectStore.listProjects().prefix(10)
        let openProjectIDs = Set(windowControllers.map(\.projectID))

        for project in projects {
            let item = NSMenuItem(
                title: project.name,
                action: #selector(openProjectInNewWindowMenuItem(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = project.id
            item.state = openProjectIDs.contains(project.id) ? .on : .off
            menu.addItem(item)
        }

        if !projects.isEmpty {
            menu.addItem(.separator())
        }

        let openFolderItem = NSMenuItem(
            title: "Open Folder...",
            action: #selector(newWindow(_:)),
            keyEquivalent: "n"
        )
        openFolderItem.keyEquivalentModifierMask = [.command, .shift]
        openFolderItem.target = self
        menu.addItem(openFolderItem)
    }

    private func populateThemeMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        let current = currentTheme

        let modes: [(title: String, theme: HammertimeTheme)] = [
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
            item.state = (current == mode.theme) ? .on : .off
            menu.addItem(item)
        }

        let palettes = availableThemePalettes
            .filter { $0.id.caseInsensitiveCompare("ghostty") != .orderedSame }
        guard !palettes.isEmpty else { return }

        menu.addItem(.separator())
        for palette in palettes {
            let theme = HammertimeTheme.preset(palette.id)
            let item = NSMenuItem(
                title: palette.name,
                action: #selector(selectThemeMenuItem(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = theme.rawValue
            item.state = (current == theme) ? .on : .off
            menu.addItem(item)
        }
    }
}

@MainActor
final class MainWindowController: NSWindowController, NSWindowDelegate {
    let windowID: UUID
    var isTerminating = false
    private var windowClosePending = false
    private var closingTerminalTabs: Set<UUID> = []

    var onDidBecomeKey: ((MainWindowController) -> Void)?
    var onWillClose: ((MainWindowController) -> Void)?
    var onDidChangeFrame: (() -> Void)?
    var onProjectIdentityChanged: (() -> Void)?
    var onProjectsListChanged: (() -> Void)?
    var onAgentControlConfigChanged: (() -> Void)?
    var onRequestNewWindow: (() -> Void)?
    var onRequestShowSettings: (() -> Void)?
    var onOpenGitConsole: (() -> Void)?
    var onRequestSelectTheme: ((HammertimeTheme) -> Void)?
    var onRequestApplyTheme: ((HammertimeTheme) -> Void)?
    var onPostNotification: ((String, String?, UUID?, UUID?) -> Void)?
    var onLiveTerminalsChanged: (() -> Void)?

    private let projectStore: HammertimeProjectStore
    private let liveInstanceRegistry: LiveInstanceSessionRegistry
    private let controlSocketPathProvider: (() -> String?)?
    private var currentProject: HammertimeProject
    private var lastSyncedProjectRevision: Int
    private var hasLocalUnsavedProjectChanges = false
    private var appState: AppWorkspaceState
    private var sectionHeightRatios: [SidebarSection: Double]
    private var globalConfig: HammertimeConfig
    private let gitService: GitService
    private var pendingSaveWorkItem: DispatchWorkItem?
    private var pendingCoalescedSyncWorkItem: DispatchWorkItem?
    private var projectSaveGeneration: UInt64 = 0
    private static let projectSaveQueue = DispatchQueue(label: "dev.hammertime.project-save", qos: .utility)
    private var lastAppliedFallbackTheme: HammertimeTheme?
    private var lastAppliedFallbackPalette: HammertimeColorPalette?
    private struct WorktreeOverlayKey: Equatable {
        let activeRootPath: String
        let gitHead: String?
        let worktreeSignature: [String]
    }
    private var lastWorktreeOverlayKey: WorktreeOverlayKey?
    private var cachedProjects: [HammertimeProject]?
    private var quickOpenIndexTask: Task<Void, Never>?
    private var hasFinishedInit = false

    private var fileWatchers: [UUID: FileWatcher] = [:]
    private var gitStatuses: [UUID: GitRepositoryStatus] = [:]
    private var gitBranches: [UUID: [String]] = [:]
    private var gitStashes: [UUID: [GitStashEntry]] = [:]
    private var busyGitRemoteWorkspaces: Set<UUID> = []
    private var gitRefreshGenerations: [UUID: UInt64] = [:]
    private var diffLoadGenerations: [UUID: UInt64] = [:]
    private var stageDiffLoadGeneration: UInt64 = 0
    private var gitGutterGenerations: [UUID: UInt64] = [:]
    private var configs: [UUID: HammertimeConfig] = [:]
    private var diffCache: [UUID: (diff: GitFileDiff?, isUntracked: Bool)] = [:]
    private var formattingTabIDs: Set<UUID> = []
    private var pendingSaveTabIDs: Set<UUID> = []
    private var backgroundPluginCount = 0
    private var gitMutationCount = 0
    private var updatePrepared = false

    private var rootController: RootContainerViewController?
    private let shellToolbar = MainShellToolbarView()
    private let toolRail = ToolRailView()
    private let splitViewController = HammertimeSplitViewController()
    private let leftController = LeftSidebarViewController()
    private let mainAreaController = MainAreaViewController()
    private lazy var stageDeckController = TerminalStageDeckViewController(mainAreaController: mainAreaController)
    private lazy var gitLogController = GitLogDockViewController(gitService: gitService)
    private let rightStageController = RightStagePanelViewController()
    private lazy var worktreeService = GitWorktreeService(gitService: gitService)
    private var sidebarIsolationFilter: SidebarIsolationFilter = .all
    private let sidebarIsolationFilterPill = HTSegmentedPillView(
        items: SidebarIsolationFilter.allCases.map { .init(id: $0.rawValue, title: $0.displayName) },
        selectedID: SidebarIsolationFilter.all.rawValue
    )
    private var worktreeOverlayTask: Task<Void, Never>?
    private lazy var mainHostController = MainWorkspaceHostViewController(
        primaryController: stageDeckController,
        gitLogController: gitLogController
    )
    private let quickOpenController = QuickOpenPanelController()
    private let findInFilesController = FindInFilesPanelController()
    private let commandPaletteController = CommandPalettePanelController()
    private let sessionRadarHUDController = SessionRadarHUDController()
    private var radarSnapshot = SessionRadarSnapshot()
    private var radarTimer: Timer?
    private var radarScanTask: Task<Void, Never>?
    private var radarScanGeneration: UInt64 = 0
    private var inFlightRadarGeneration: UInt64?

    private lazy var leftItem: NSSplitViewItem = {
        let item = NSSplitViewItem(viewController: leftController)
        item.canCollapse = true
        item.minimumThickness = 220
        item.maximumThickness = 540
        item.holdingPriority = NSLayoutConstraint.Priority(260)
        return item
    }()

    private lazy var mainItem: NSSplitViewItem = {
        let item = NSSplitViewItem(viewController: mainHostController)
        item.canCollapse = false
        item.minimumThickness = 280
        item.holdingPriority = NSLayoutConstraint.Priority(240)
        return item
    }()

    var projectID: UUID {
        currentProject.id
    }

    var currentWindowFrame: WindowFrame? {
        guard let frame = window?.frame else { return nil }
        return WindowFrame(
            x: Double(frame.origin.x),
            y: Double(frame.origin.y),
            width: Double(frame.size.width),
            height: Double(frame.size.height)
        )
    }

    var activeWorkspaceRootURL: URL? {
        appState.activeWorkspace?.rootURL
    }

    init(
        windowID: UUID = UUID(),
        projectStore: HammertimeProjectStore = HammertimeProjectStore(),
        liveInstanceRegistry: LiveInstanceSessionRegistry = LiveInstanceSessionRegistry(),
        initialProject: HammertimeProject,
        initialFrame: WindowFrame? = nil,
        cascadeFrom: NSWindow? = nil,
        globalConfig: HammertimeConfig = HammertimeConfigLoader.load(),
        controlSocketPathProvider: (() -> String?)? = nil,
        onGitCommandExecuted: (@Sendable (GitCommandLogEntry) -> Void)? = nil,
        updateCheckpoint: UpdateWindowCheckpoint? = nil
    ) {
        self.windowID = windowID
        self.projectStore = projectStore
        self.liveInstanceRegistry = liveInstanceRegistry
        self.globalConfig = globalConfig
        self.controlSocketPathProvider = controlSocketPathProvider
        self.gitService = GitService(onCommandExecuted: onGitCommandExecuted)

        let restored = initialProject.restoreAppState()
        self.currentProject = initialProject
        self.lastSyncedProjectRevision = initialProject.storeRevision
        self.appState = restored.appState
        self.sectionHeightRatios = restored.sectionHeightRatios

        for index in self.appState.workspaces.indices {
            let workspace = self.appState.workspaces[index]
            let wsConfig = HammertimeConfigLoader.load(projectRoot: workspace.rootURL)
            self.configs[workspace.id] = wsConfig
            self.appState.workspaces[index].tabLimit = wsConfig.tabLimit
        }

        let defaultSize = NSSize(width: 1360, height: 840)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: defaultSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Hammertime"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.backgroundColor = HTColors.mainBackground

        super.init(window: window)
        window.delegate = self

        if let checkpoint = updateCheckpoint {
            let placeholders = Set(appState.allTerminalWorks().flatMap { $0.session.splitRoot.leafSessionIDs })
            mainAreaController.prepareRestoredEditors(checkpoint.editors, placeholderLeafIDs: placeholders)
            for buffer in checkpoint.editors where buffer.dirtyText != nil {
                for index in appState.workspaces.indices {
                    _ = appState.workspaces[index].mainPaneRoot.updateTab(id: buffer.tabID) { $0.isDirty = true }
                }
            }
            mainAreaController.onRestoredEditorConflict = { [weak self] tabID, conflict in
                guard let self else { return }
                for index in self.appState.workspaces.indices {
                    _ = self.appState.workspaces[index].mainPaneRoot.updateTab(id: tabID) { $0.hasExternalUpdate = conflict }
                }
            }
        }

        setupLayout()
        leftController.applySectionHeightRatios(sectionHeightRatios)
        applyInitialFrame(initialFrame, cascadeFrom: cascadeFrom, defaultSize: defaultSize)

        applyTheme(activeConfig.theme)
        let targetWidth = max(HTDesignTokens.Metrics.defaultSidebarWidth, CGFloat(appState.sidebarWidth))
        leftItem.maximumThickness = max(540, targetWidth)
        startWatchersAndRefreshWorkspaces()
        hasFinishedInit = true
        syncUI()
        if updateCheckpoint == nil, activeConfig.sessionRestoreMode == .auto {
            restoreAllPendingTerminals()
        }
        if let checkpoint = updateCheckpoint {
            mainHostController.setDockMode(GitLogDockMode(rawValue: checkpoint.gitLogMode) ?? .collapsed)
            mainHostController.setRightStageVisible(checkpoint.rightStageVisible)
            if let tabID = checkpoint.focusedTabID, let leafID = checkpoint.focusedLeafID {
                mainAreaController.requestTerminalFocus(tabID: tabID, leafID: leafID)
            }
        }
        startSessionRadarPolling()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func applyInitialFrame(_ savedFrame: WindowFrame?, cascadeFrom anchorWindow: NSWindow?, defaultSize: NSSize) {
        guard let window else { return }

        if let savedFrame {
            let width = max(640, savedFrame.width)
            let height = max(440, savedFrame.height)
            let rect = NSRect(x: savedFrame.x, y: savedFrame.y, width: width, height: height)
            let clamped = Self.clampFrameToVisibleScreens(rect)
            window.setFrame(clamped, display: false)
            return
        }

        if let anchorWindow {
            let anchorFrame = anchorWindow.frame
            let offset: CGFloat = 28
            let candidate = NSRect(
                x: anchorFrame.origin.x + offset,
                y: anchorFrame.origin.y - offset,
                width: anchorFrame.size.width,
                height: anchorFrame.size.height
            )
            let screen = anchorWindow.screen ?? NSScreen.main ?? NSScreen.screens.first
            if let visible = screen?.visibleFrame {
                var origin = candidate.origin
                if origin.x + candidate.width > visible.maxX {
                    origin.x = visible.minX + offset
                }
                if origin.y < visible.minY {
                    origin.y = visible.maxY - candidate.height - offset
                }
                let finalRect = NSRect(origin: origin, size: candidate.size)
                window.setFrame(Self.clampFrameToVisibleScreens(finalRect), display: false)
            } else {
                window.setFrame(candidate, display: false)
            }
            return
        }

        window.setContentSize(defaultSize)
        window.center()
    }

    private static func clampFrameToVisibleScreens(_ rect: NSRect) -> NSRect {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return rect }

        let targetScreen = screens.first { screen in
            let visible = screen.visibleFrame
            let intersection = visible.intersection(rect)
            return !intersection.isNull && intersection.width >= 120 && intersection.height >= 80
        } ?? NSScreen.main ?? screens[0]

        let visible = targetScreen.visibleFrame
        let width = min(rect.width, visible.width)
        let height = min(rect.height, visible.height)
        let minX = visible.minX
        let maxX = max(visible.minX, visible.maxX - width)
        let minY = visible.minY
        let maxY = max(visible.minY, visible.maxY - height)
        let x = min(max(rect.origin.x, minX), maxX)
        let y = min(max(rect.origin.y, minY), maxY)
        return NSRect(x: x, y: y, width: width, height: height)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if updatePrepared { return false }
        if isTerminating {
            return true
        }
        guard !windowClosePending, confirmClose() else { return false }
        windowClosePending = true
        let tabs = Set(appState.allTerminalWorks().map(\.tabID))
        Task { [weak self] in
            guard let self else { return }
            defer { self.windowClosePending = false }
            do {
                try await PersistentTerminalController.shared.terminate(tabIDs: tabs)
                sender.close()
            } catch { self.showTerminalCloseError(error) }
        }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        saveStateImmediately()
        shutdownServices()
        onWillClose?(self)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        guard hasFinishedInit else { return }
        onDidBecomeKey?(self)
        refreshActiveGitState()
        if let activeWorkspace = appState.activeWorkspace {
            refreshOpenDiffTabs(in: activeWorkspace)
        }
        refreshSessionRadar(force: false)
    }

    func windowDidMove(_ notification: Notification) {
        guard hasFinishedInit else { return }
        onDidChangeFrame?()
    }

    func windowDidResize(_ notification: Notification) {
        guard hasFinishedInit else { return }
        onDidChangeFrame?()
    }

    func confirmClose() -> Bool {
        let dirtyTabs = dirtyFileTabs()
        let activeTerminalCount = appState.allTerminalWorks().count

        if dirtyTabs.isEmpty && activeTerminalCount == 0 {
            return true
        }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Close Window?"

        if dirtyTabs.isEmpty {
            let termWord = activeTerminalCount == 1 ? "terminal" : "terminals"
            alert.informativeText = "This window has \(activeTerminalCount) open \(termWord). Are you sure you want to close it?"
            alert.addButton(withTitle: "Close Window")
            alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
            alert.hideAppIcon()
            return alert.runModal() == .alertFirstButtonReturn
        }

        let fileWord = dirtyTabs.count == 1 ? "file" : "files"
        var info = "You have \(dirtyTabs.count) unsaved \(fileWord) in this window."
        if activeTerminalCount > 0 {
            let termWord = activeTerminalCount == 1 ? "terminal" : "terminals"
            info += " Closing will also terminate \(activeTerminalCount) open \(termWord)."
        }
        info += " Do you want to save your changes before closing?"
        alert.informativeText = info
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

    func saveStateImmediately() {
        saveCurrentProjectNow(force: true)
    }

    func prepareForAppUpdate() async throws {
        guard !updatePrepared, !windowClosePending, closingTerminalTabs.isEmpty,
              !mainAreaController.hasUnprotectedTerminal,
              formattingTabIDs.isEmpty, pendingSaveTabIDs.isEmpty,
              backgroundPluginCount == 0, gitMutationCount == 0, busyGitRemoteWorkspaces.isEmpty else {
            throw PersistentTerminalError.unavailable("Обновление отложено: выполняется Git, formatter, действие плагина или закрытие вкладки.")
        }
        updatePrepared = true
        do { try await gitService.prepareForAppUpdate() }
        catch { updatePrepared = false; throw error }
        pendingSaveWorkItem?.cancel()
        pendingCoalescedSyncWorkItem?.cancel()
        radarTimer?.invalidate()
        radarScanTask?.cancel()
        for watcher in fileWatchers.values { watcher.stop() }
        fileWatchers.removeAll()
    }

    func cancelAppUpdatePreparation() async {
        await gitService.cancelAppUpdatePreparation()
        isTerminating = false
        updatePrepared = false
        startWatchersAndRefreshWorkspaces()
        startSessionRadarPolling()
        syncUI()
    }

    var mountedTerminalReferences: [PersistentTerminalReference] { mainAreaController.mountedTerminalReferences }
    #if DEBUG
    var attachmentDiagnostics: String { mainAreaController.attachmentDiagnostics }
    #endif

    func beginUpdateDetach() {
        isTerminating = true
        mainAreaController.tearDownAll()
    }

    func restoreBuffersAfterCancelledUpdate(_ snapshot: UpdateWindowCheckpoint) {
        mainAreaController.prepareRestoredEditors(snapshot.editors, placeholderLeafIDs: snapshot.placeholderLeafIDs)
    }

    func captureUpdateWindow(liveReferences: Set<PersistentTerminalReference>) throws -> UpdateWindowCheckpoint {
        let project = HammertimeProject.snapshot(id: currentProject.id, name: currentProject.name, appState: appState,
            sectionHeightRatios: sectionHeightRatios, storeRevision: lastSyncedProjectRevision)
        let editors = try mainAreaController.captureUpdateEditors(dirtyTabIDs: Set(dirtyFileTabs().map(\.tabID)))
        let placeholders = Set(appState.allTerminalWorks().flatMap { item in
            item.session.splitRoot.leafSessionIDs.filter { leafID in
                guard let ref = item.session.persistentReferences[leafID] else { return true }
                return !liveReferences.contains(ref)
            }
        })
        let tab = appState.activeWorkspace?.activeTab
        let leaf: UUID? = { if case .terminal(let session) = tab?.kind { return session.focusedLeafID }; return nil }()
        return UpdateWindowCheckpoint(window: WindowSnapshot(id: windowID, projectID: project.id, frame: currentWindowFrame),
            project: project, editors: editors, focusedTabID: tab?.id, focusedLeafID: leaf,
            placeholderLeafIDs: placeholders, gitLogMode: mainHostController.dockMode.rawValue,
            rightStageVisible: mainHostController.isRightStageOpen)
    }

    func shutdownServices() {
        pendingSaveWorkItem?.cancel()
        pendingSaveWorkItem = nil
        quickOpenIndexTask?.cancel()
        quickOpenIndexTask = nil
        radarTimer?.invalidate()
        radarTimer = nil
        radarScanTask?.cancel()
        radarScanTask = nil

        for watcher in fileWatchers.values {
            watcher.stop()
        }
        fileWatchers.removeAll()
        mainAreaController.tearDownAll()
    }

    var isAgentControlEnabled: Bool {
        globalConfig.enableAgentControl || configs.values.contains(where: \.enableAgentControl)
    }

    func pluginAgentsWithHooks() -> [AgentPreset] {
        activeConfig.agents.filter {
            $0.installHooksCommand != nil || $0.uninstallHooksCommand != nil
        }
    }

    func containsTerminalSession(id sessionID: UUID) -> Bool {
        appState.workspaceID(forSessionID: sessionID) != nil
    }

    func noteIncompleteControlEvents(sessionID: UUID) {
        for work in appState.allTerminalWorks() where work.session.splitRoot.leafSessionIDs.contains(sessionID) {
            updateTabAcrossWorkspaces(tabID: work.tabID) { context in
                context.updateTerminalSessionIfChanged(tabID: work.tabID) { session in
                    session.agentState.attentionReason = "Часть событий не доставлена. Проверьте состояние в терминале."
                    session.agentState.status = .needsInput
                }
            }
        }
        scheduleSyncUI()
        refreshSessionRadar(force: true)
    }

    func containsWorkspace(id workspaceID: UUID) -> Bool {
        appState.workspaces.contains(where: { $0.id == workspaceID })
    }

    func containsWorkspace(containingFileURL fileURL: URL) -> Bool {
        let resolvedFilePath = fileURL.resolvingSymlinksInPath().path
        return appState.workspaces.contains { ws in
            let rootPath = ws.rootURL.resolvingSymlinksInPath().path
            let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
            return resolvedFilePath == rootPath || resolvedFilePath.hasPrefix(prefix)
        }
    }

    func terminalLocation(forSessionID sessionID: UUID) -> (workspaceID: UUID, tabID: UUID)? {
        guard let match = appState.allTerminalWorks().first(where: {
            $0.session.id == sessionID
                || $0.tabID == sessionID
                || $0.session.splitRoot.leafSessionIDs.contains(sessionID)
        }) else {
            return nil
        }
        return (match.workspaceID, match.tabID)
    }

    private func activeControlSocketPath() -> String? {
        guard isAgentControlEnabled else { return nil }
        return controlSocketPathProvider?()
    }

    private func terminalControlEnvironment(
        for workspace: WorkspaceContext,
        session: TerminalSession
    ) -> [String: String] {
        var env: [String: String] = [
            "HAMMERTIME_ISOLATION": session.isolationMode.envValue,
        ]
        if let wtMeta = session.isolationMode.worktreeMetadata {
            env["HAMMERTIME_WORKTREE_PATH"] = wtMeta.worktreePath.path
        }

        guard let socketPath = activeControlSocketPath() else {
            return env
        }

        env["HAMMERTIME_SOCKET"] = socketPath
        env["HAMMERTIME_SESSION_ID"] = session.id.uuidString
        env["HAMMERTIME_WORKSPACE_ID"] = workspace.id.uuidString

        if let hammerPath = HammertimeAppDelegate.resolveHammerCLIPath() {
            let binDir = URL(fileURLWithPath: hammerPath).deletingLastPathComponent().path
            let existingPath = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
            let pathComponents = existingPath.split(separator: ":").map(String.init)
            if !pathComponents.contains(binDir) {
                env["PATH"] = "\(binDir):\(existingPath)"
            }
        }

        return env
    }

    func handleControlEvent(_ event: ControlAgentEvent) -> Bool {
        let transition: (workspaceID: UUID, tabID: UUID, previousStatus: AgentSessionStatus, newStatus: AgentSessionStatus)?
        if let sessionID = event.sessionID {
            transition = appState.applyAgentEvent(event, matchingSessionID: sessionID)
        } else if let cwd = event.cwd {
            transition = appState.applyAgentEvent(event, matchingCWD: cwd, preferredAgentHint: "codex")
        } else {
            transition = nil
        }
        guard let transition else {
            return false
        }

        let isFocused = NSApp.isActive
            && (window?.isKeyWindow == true)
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
            onPostNotification?(
                notifTitle,
                notifBody,
                transition.workspaceID,
                transition.tabID
            )
        }

        syncUI()
        return true
    }

    func handleControlOpen(path: String, line: Int?, column: Int?, sessionID: UUID?) -> ControlResponse {
        let fileURL = URL(fileURLWithPath: path).standardizedFileURL
        guard let workspaceID = resolveWorkspaceID(forFileURL: fileURL, sessionID: sessionID) else {
            return .failure("no workspace available")
        }
        appState.stageLayoutMode = .terminal
        appState.selectWorkspace(id: workspaceID)
        appState.updateWorkspace(id: workspaceID) { context in
            _ = context.openFile(fileURL, line: line, column: column)
        }
        applyTheme(activeConfig.theme)
        syncUI()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        return .success
    }

    func handleControlDiff(path: String, sessionID: UUID?) -> ControlResponse {
        let fileURL = URL(fileURLWithPath: path).standardizedFileURL
        guard let workspaceID = resolveWorkspaceID(forFileURL: fileURL, sessionID: sessionID) else {
            return .failure("no workspace available")
        }
        appState.stageLayoutMode = .terminal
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
        mainAreaController.didSaveBuffer(for: tabID, text: content)
    }

    private var activeConfig: HammertimeConfig {
        guard let wsID = appState.activeWorkspaceID else { return globalConfig }
        return configs[wsID] ?? globalConfig
    }

    func promptOpenProject() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.canCreateDirectories = true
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

        guard let rawPath = HammertimeNamePrompt.run(
            title: "New File",
            subtitle: workspace.name,
            placeholder: "filename.swift",
            confirmTitle: "Create",
            relativeTo: window
        ) else { return }

        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if trimmed.hasPrefix("/") {
            showAlert(
                title: "Invalid File Path",
                message: "File path must be relative to the workspace root.",
                style: .warning
            )
            return
        }

        let relativePath = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !relativePath.isEmpty else { return }

        let components = relativePath.split(separator: "/", omittingEmptySubsequences: false)
        if components.contains("..") || components.contains(".") || components.contains("") {
            showAlert(
                title: "Invalid File Path",
                message: "File path cannot contain '..' or invalid path segments.",
                style: .warning
            )
            return
        }

        let rootURL = workspace.rootURL.standardizedFileURL
        let targetURL = rootURL.appendingPathComponent(relativePath).standardizedFileURL
        guard FileTreeOperations.isContained(targetURL, in: rootURL) else {
            showAlert(
                title: "Invalid File Path",
                message: "File path must stay inside the workspace root.",
                style: .warning
            )
            return
        }
        let parentDir = targetURL.deletingLastPathComponent()
        do {
            appState.updateActiveWorkspace { context in
                context.agentTracker.recordEditorSave(for: targetURL)
            }
            try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: targetURL.path) {
                try Data().write(to: targetURL)
            }
            appState.stageLayoutMode = .terminal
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
            appState.stageLayoutMode = .terminal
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
        quickOpenIndexTask?.cancel()
        let rootURL = workspace.rootURL
        let ignoredNames = Set(activeConfig.ignoredDirectories)
        quickOpenController.show(
            mode: .projectFiles,
            relativeTo: window,
            rootURL: rootURL,
            entries: [],
            recentAndAgentFiles: workspace.recentAndAgentFiles(),
            agentTouchedURLs: workspace.agentTracker.agentTouchedURLs,
            isIndexing: true
        )
        quickOpenIndexTask = Task { [weak self] in
            let entries = await Task.detached(priority: .userInitiated) {
                ProjectFileIndex.collectFiles(
                    in: rootURL,
                    ignoredNames: ignoredNames
                )
            }.value
            guard let self, !Task.isCancelled else { return }
            self.quickOpenController.updateProjectEntries(
                entries,
                for: rootURL,
                isIndexing: false
            )
        }
    }

    func showRecentAndAgentFiles() {
        guard let workspace = appState.activeWorkspace else { return }
        quickOpenIndexTask?.cancel()
        quickOpenIndexTask = nil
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
        let socketPath = activeControlSocketPath()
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

    // MARK: - Live CLI Session Radar

    func showSessionRadar() {
        sessionRadarHUDController.present(snapshot: radarSnapshot, relativeTo: window)
        refreshSessionRadar(force: true)
    }

    private func startSessionRadarPolling() {
        radarTimer?.invalidate()
        radarTimer = Timer.scheduledTimer(withTimeInterval: 3.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshSessionRadar(force: false)
            }
        }
        refreshSessionRadar(force: true)
    }

    private func refreshSessionRadar(force: Bool) {
        guard !updatePrepared else { return }
        guard force || NSApp.isActive || sessionRadarHUDController.isVisible else { return }
        if !force, inFlightRadarGeneration != nil { return }

        radarScanGeneration &+= 1
        let generation = radarScanGeneration
        inFlightRadarGeneration = generation

        let workspaceTargets: [RadarWorkspaceTarget] = appState.workspaces.map { ws in
            let worktreeRoots = appState.worktreeSessions(forRepository: ws.rootURL)
                .compactMap { $0.session.isolationMode.worktreeMetadata?.worktreePath }
            return RadarWorkspaceTarget(
                id: ws.id,
                name: ws.name,
                rootURL: ws.rootURL,
                additionalRootURLs: worktreeRoots
            )
        }

        let activeWorkspaceID = appState.activeWorkspaceID
        let activeTabID = appState.activeWorkspace?.activeTab?.id
        var internalTerminals: [RadarInternalTerminalSnapshot] = []
        var resumeCandidates: [InternalTerminalResumeCandidate] = []
        var liveCwdByTabID: [UUID: URL] = [:]

        for work in appState.allTerminalWorks() {
            let branch = work.session.isolationMode.worktreeMetadata?.branch ?? gitStatuses[work.workspaceID]?.branch.head
            let presentation = TerminalSmartTitleResolver.resolve(
                session: work.session,
                branchName: branch,
                workspaceName: work.workspaceName
            )
            let isFocused = (work.workspaceID == activeWorkspaceID && activeTabID == work.tabID)
            let liveCwd = mainAreaController.workingDirectory(forTab: work.tabID, leafID: work.session.id)
            let cwd = liveCwd ?? work.session.workingDirectory
            if let liveCwd, work.session.pendingRestore == nil {
                liveCwdByTabID[work.tabID] = liveCwd
            }
            let inferredAgent = Self.inferInternalAgentKind(for: work.session)
            for leafID in work.session.splitRoot.leafSessionIDs {
                let leaf = work.session.leafSnapshots[leafID]
                let reference = leaf?.persistentReference
                let leafCwd = leaf.map { URL(fileURLWithPath: $0.workingDirectoryPath) } ?? cwd
                let leafAgent = leaf?.agentKind ?? (leafID == work.session.id ? inferredAgent : .genericCLI)
                internalTerminals.append(
                RadarInternalTerminalSnapshot(
                    workspaceID: work.workspaceID,
                    workspaceName: work.workspaceName,
                    tabID: work.tabID,
                    title: presentation.primaryTitle,
                    statusText: presentation.tickerText ?? "В фоне",
                    severity: presentation.severity,
                    workingDirectory: leafCwd,
                    branchName: branch,
                    isFocused: isFocused && (work.session.focusedLeafID ?? work.session.id) == leafID,
                    agentKind: leafAgent,
                    resumeSessionID: leaf?.resumeSessionID ?? (leafID == work.session.id ? work.session.detectedResumeSessionID : nil),
                    lastActivityAt: work.session.agentState.updatedAt ?? work.session.lastInteractedAt ?? Date(),
                    persistentReference: reference
                )
            )
            if work.session.pendingRestore == nil || reference != nil {
                resumeCandidates.append(
                    InternalTerminalResumeCandidate(
                        tabID: reference == nil ? work.tabID : leafID,
                        workingDirectory: leafCwd,
                        initialCommand: leafID == work.session.id ? work.session.initialCommand : nil,
                        inferredAgentKind: leafAgent,
                        existingResumeSessionID: leaf?.resumeSessionID ?? (leafID == work.session.id ? work.session.detectedResumeSessionID : nil),
                        persistentReference: reference
                    )
                )
            }
            }
        }

        let liveRegistry = liveInstanceRegistry
        radarScanTask?.cancel()
        radarScanTask = Task.detached(priority: .utility) { [weak self] in
            let output = SessionRadarEngine.scanDetailed(
                workspaces: workspaceTargets,
                internalTerminals: internalTerminals,
                resumeCandidates: resumeCandidates,
                liveRegistry: liveRegistry
            )
            let wasCancelled = Task.isCancelled
            await MainActor.run { [weak self] in
                guard let self else { return }
                if self.inFlightRadarGeneration == generation {
                    self.inFlightRadarGeneration = nil
                }
                guard !wasCancelled, self.radarScanGeneration == generation else { return }

                let metadataChanged = self.applyResolvedTerminalMetadata(
                    output.resolvedTerminalMetadata,
                    liveCwds: liveCwdByTabID
                )
                let nextSnapshot = output.snapshot
                let itemsChanged = self.radarSnapshot.items != nextSnapshot.items
                self.radarSnapshot = nextSnapshot
                if self.sessionRadarHUDController.isVisible {
                    self.sessionRadarHUDController.update(snapshot: nextSnapshot)
                }
                if metadataChanged {
                    self.syncUI(scheduleSave: false)
                    self.scheduleProjectSave()
                } else if itemsChanged {
                    self.syncRadarUI()
                }
                self.onLiveTerminalsChanged?()
            }
        }
    }

    private func applyResolvedTerminalMetadata(
        _ resolvedByTabID: [UUID: ResolvedInternalTerminalMetadata],
        liveCwds: [UUID: URL]
    ) -> Bool {
        var didChange = false
        for wsIndex in appState.workspaces.indices {
            let tabIDs = appState.workspaces[wsIndex].terminalTabs().map(\.id)
            for tabID in tabIDs {
                let resolved = resolvedByTabID[tabID]
                let liveCwd = liveCwds[tabID]
                appState.workspaces[wsIndex].updateTerminalSession(tabID: tabID) { session in
                    for leafID in session.splitRoot.leafSessionIDs {
                        guard let leafResolved = resolvedByTabID[leafID], var leaf = session.leafSnapshots[leafID] else { continue }
                        let before = leaf
                        if let kind = leafResolved.agentKind { leaf.agentKind = kind }
                        if let sid = leafResolved.resumeSessionID { leaf.resumeSessionID = sid }
                        session.leafSnapshots[leafID] = leaf
                        if before != leaf { didChange = true }
                    }
                    let resolved = resolved ?? resolvedByTabID[session.focusedLeafID ?? session.id]
                    guard session.pendingRestore == nil else { return }
                    if let liveCwd, session.workingDirectory != liveCwd.standardizedFileURL {
                        session.workingDirectory = liveCwd.standardizedFileURL
                        didChange = true
                    }
                    if let resolved {
                        if let kind = resolved.agentKind, session.detectedAgentKind != kind {
                            session.detectedAgentKind = kind
                            didChange = true
                        }
                        if let sid = resolved.resumeSessionID, session.detectedResumeSessionID != sid {
                            session.detectedResumeSessionID = sid
                            didChange = true
                        }
                        if let summary = resolved.summary, !summary.isEmpty, session.detectedSessionSummary != summary {
                            session.detectedSessionSummary = summary
                            didChange = true
                        }
                    }
                }
            }
        }
        return didChange
    }

    private func handleRadarContinue(_ item: RadarSessionItem, openInSplit: Bool) {
        switch item.origin {
        case .persistentTerminal(let reference, let owner):
            if let owner, owner.instanceID != PersistentTerminalController.shared.instanceID,
               owner.process.status != .gone {
                guard owner.process.status == .alive,
                      let app = NSRunningApplication(processIdentifier: owner.process.pid) else {
                    showAlert(title: "Терминал занят", message: "Не удалось проверить владельца. Повторите подключение позже.")
                    return
                }
                app.activate(options: [])
                return
            }
            if (NSApp.delegate as? HammertimeAppDelegate)?.focusPersistentTerminal(reference, openInSplit: openInSplit) == true {
                return
            }
            Task { [weak self] in
                guard let self else { return }
                let availability = await PersistentTerminalController.shared.availability(reference)
                guard availability == .available else {
                    self.showAlert(title: "Не удалось подключиться", message: "Состояние терминала изменилось. Обновите радар и повторите подключение.")
                    return
                }
                self.openPersistentRadarSession(item, reference: reference, openInSplit: openInSplit)
            }
        case .hammertimeBackground(let workspaceID, let tabID):
            if openInSplit {
                openTerminalInSplitMode(workspaceID: workspaceID, tabID: tabID)
            } else {
                focusTerminalWork(workspaceID: workspaceID, tabID: tabID)
            }
            window?.makeKeyAndOrderFront(nil)

        case .recentHistory:
            openResumedRadarSession(item: item, openInSplit: openInSplit)

        case .externalProcess(let pid, _, let parentAppName, _):
            guard let resumeCmd = item.resumeCommand else {
                openResumedRadarSession(item: item, openInSplit: openInSplit)
                return
            }

            let alert = NSAlert()
            alert.alertStyle = .informational
            alert.messageText = "Продолжить сессию \(item.agentKind.displayName) в Hammertime?"
            let sourceText = item.origin.fullSourceDescription
            alert.informativeText = """
            Сессия сейчас работает снаружи (\(sourceText)).
            Папка: \(item.workingDirectory.path)
            Команда: \(resumeCmd)

            Чтобы два процесса не конфликтовали за одну историю, можно мягко остановить внешний процесс (SIGTERM) и сразу подхватить сессию здесь.
            """
            alert.addButton(withTitle: "Перехватить в Hammertime")
            alert.addButton(withTitle: "Открыть параллельно")
            let parentTitle = parentAppName.map { "Перейти в \($0)" } ?? "Перейти в терминал"
            alert.addButton(withTitle: parentTitle)
            alert.addButton(withTitle: "Отмена").keyEquivalent = "\u{1b}"
            alert.hideAppIcon()

            switch alert.runModal() {
            case .alertFirstButtonReturn:
                let kind = item.agentKind
                Task.detached(priority: .userInitiated) { [weak self] in
                    let sent = MacOSProcessScanner.terminateExternalAgentProcess(pid: pid, expectedKind: kind)
                    if sent {
                        let deadline = Date().addingTimeInterval(1.2)
                        while Date() < deadline && MacOSProcessScanner.isProcessAlive(pid: pid) {
                            try? await Task.sleep(nanoseconds: 80_000_000)
                        }
                    }
                    let stopped = sent && !MacOSProcessScanner.isProcessAlive(pid: pid)
                    await MainActor.run { [weak self] in
                        if stopped {
                            self?.openResumedRadarSession(item: item, openInSplit: openInSplit)
                        } else {
                            self?.showAlert(title: "Сессия ещё работает", message: "Не удалось подтвердить остановку. Новая сессия не запускалась.")
                        }
                    }
                }
            case .alertSecondButtonReturn:
                openResumedRadarSession(item: item, openInSplit: openInSplit)
            case .alertThirdButtonReturn:
                activateExternalParentApp(for: item)
            default:
                break
            }
        }
    }

    func focusPersistentTerminal(_ reference: PersistentTerminalReference, openInSplit: Bool) -> Bool {
        guard let work = appState.allTerminalWorks().first(where: { $0.session.persistentReferences.values.contains(reference) }) else { return false }
        if openInSplit { openTerminalInSplitMode(workspaceID: work.workspaceID, tabID: work.tabID) }
        else { focusTerminalWork(workspaceID: work.workspaceID, tabID: work.tabID) }
        mainAreaController.requestTerminalFocus(tabID: work.tabID, leafID: reference.leafID)
        window?.makeKeyAndOrderFront(nil)
        return true
    }

    private func openPersistentRadarSession(_ item: RadarSessionItem, reference: PersistentTerminalReference, openInSplit: Bool) {
        if let wsID = item.matchedWorkspaceID, appState.workspaces.contains(where: { $0.id == wsID }) {
            appState.selectWorkspace(id: wsID)
        } else {
            _ = openOrSelectWorkspace(resolveWorkspaceRootURL(for: item.workingDirectory), openDefaultTreeIfEmpty: false)
        }
        guard let workspace = appState.activeWorkspace else { return }
        let session = TerminalSession(id: reference.leafID, title: item.title,
            workingDirectory: item.workingDirectory, detectedAgentKind: item.agentKind,
            detectedResumeSessionID: item.sessionID, focusedLeafID: reference.leafID,
            leafSnapshots: [reference.leafID: TerminalLeafSnapshot(workingDirectoryPath: item.workingDirectory.path,
                title: item.title, agentKind: item.agentKind, resumeSessionID: item.sessionID, persistentReference: reference)])
        var tabID: UUID?
        appState.updateActiveWorkspace { tabID = $0.openTerminal(session).id }
        guard let tabID else { return }
        if openInSplit { openTerminalInSplitMode(workspaceID: workspace.id, tabID: tabID) }
        else { focusTerminalWork(workspaceID: workspace.id, tabID: tabID) }
        scheduleProjectSave()
    }

    private func openResumedRadarSession(item: RadarSessionItem, openInSplit: Bool) {
        if let wsID = item.matchedWorkspaceID,
           appState.workspaces.contains(where: { $0.id == wsID }) {
            appState.selectWorkspace(id: wsID)
            appState.setWorkspaceCollapsed(wsID, collapsed: false)
        } else {
            let targetRoot = resolveWorkspaceRootURL(for: item.workingDirectory)
            _ = openOrSelectWorkspace(targetRoot, openDefaultTreeIfEmpty: false)
        }
        guard let workspace = appState.activeWorkspace else { return }

        let resumeCmd = item.resumeCommand
        let cleanTitle = item.compactDisplayTitle.isEmpty ? item.title : item.compactDisplayTitle
        let title = resumeCmd != nil ? cleanTitle : "zsh · \(item.workingDirectory.lastPathComponent)"
        let validSessionID = item.sessionID.flatMap {
            SessionRadarResumeCommandBuilder.isValidSessionID($0) ? $0 : nil
        }
        let session = TerminalSession(
            title: title,
            workingDirectory: item.workingDirectory,
            foregroundProcess: resumeCmd != nil ? item.agentKind.shortTag : "zsh",
            activity: resumeCmd != nil ? .running : .idle,
            initialCommand: resumeCmd,
            detectedAgentKind: item.agentKind.supportsResume ? item.agentKind : nil,
            detectedResumeSessionID: validSessionID,
            detectedSessionSummary: resumeCmd != nil ? cleanTitle : item.previewText,
            lastInteractedAt: Date()
        )
        var createdTabID: UUID?
        appState.updateActiveWorkspace { context in
            let tab = context.openTerminal(session)
            createdTabID = tab.id
        }
        if openInSplit, let createdTabID {
            openTerminalInSplitMode(workspaceID: workspace.id, tabID: createdTabID)
        } else {
            appState.stageLayoutMode = .terminal
            syncUI()
        }
        scheduleProjectSave()
        onLiveTerminalsChanged?()
        if let createdTabID {
            mainAreaController.requestTerminalFocus(tabID: createdTabID, leafID: session.id)
        }
        window?.makeKeyAndOrderFront(nil)

        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 600_000_000)
            self?.refreshSessionRadar(force: true)
        }
    }

    private func resolveWorkspaceRootURL(for directory: URL) -> URL {
        let normalized = directory.standardizedFileURL
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
        if normalized.path == home.path || normalized.path == "/" {
            return normalized
        }
        // Walk up to nearest .git directory/file (stopping before $HOME and /) so sessions started
        // in a subdirectory open the repository root as a workspace rather than a nested subfolder.
        var cursor = normalized
        let fm = FileManager.default
        for _ in 0..<8 {
            if cursor.path == home.path || cursor.path == "/" {
                break
            }
            let dotGit = cursor.appendingPathComponent(".git")
            if fm.fileExists(atPath: dotGit.path) {
                return cursor
            }
            let parent = cursor.deletingLastPathComponent().standardizedFileURL
            if parent.path == cursor.path { break }
            cursor = parent
        }
        return normalized
    }

    private func activateExternalParentApp(for item: RadarSessionItem) {
        guard case .externalProcess(_, _, let parentAppName, let parentBundleID) = item.origin else { return }
        let running = NSWorkspace.shared.runningApplications
        if let bundleID = parentBundleID,
           let match = running.first(where: { $0.bundleIdentifier == bundleID }) {
            match.activate()
            return
        }
        if let parentAppName, !parentAppName.isEmpty {
            let lower = parentAppName.lowercased()
            if let exact = running.first(where: { ($0.localizedName ?? "").lowercased() == lower }) {
                exact.activate()
                return
            }
            if let partial = running.first(where: { ($0.localizedName ?? "").lowercased().contains(lower) }) {
                partial.activate()
                return
            }
        }
        NSSound.beep()
    }

    private static func inferInternalAgentKind(for session: TerminalSession) -> RadarAgentKind {
        if let pendingAgent = session.pendingRestore?.agentKind, pendingAgent.supportsResume {
            return pendingAgent
        }
        if let detected = session.detectedAgentKind, detected.supportsResume {
            return detected
        }
        let combined = [
            session.foregroundProcess ?? "",
            session.initialCommand ?? "",
            session.title,
        ].joined(separator: " ").lowercased()
        if combined.contains("antigravity") || combined.contains("agy") {
            return .agy
        }
        if combined.contains("codex") {
            return .codex
        }
        if combined.contains("claude") {
            return .claude
        }
        if combined.contains("opencode") {
            return .opencode
        }
        return .genericCLI
    }

    private func runPluginActionFromPalette(_ action: PluginAction) {
        let workspace = appState.activeWorkspace
        let socketPath = activeControlSocketPath()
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
        let socketPath = activeControlSocketPath()
        let context = mainAreaController.editorActionContext(
            for: editorTabID,
            in: workspace,
            socketPath: socketPath
        ) ?? PluginActionContextData(
            workspaceRoot: workspace.rootURL,
            socketPath: socketPath
        )
        runPluginAction(action, context: context)
    }

    private func runFileTreePluginAction(_ action: PluginAction, targetURL: URL?) {
        let workspace = appState.activeWorkspace
        let context = PluginActionContextData(
            workspaceRoot: workspace?.rootURL,
            fileURL: targetURL,
            socketPath: activeControlSocketPath()
        )
        runPluginAction(action, context: context)
    }

    private func runPluginAction(_ action: PluginAction, context: PluginActionContextData) {
        guard !updatePrepared else { return }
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

        backgroundPluginCount += 1
        Task { [weak self] in
            defer { self?.backgroundPluginCount -= 1 }
            do {
                _ = try await PluginActionService.runBackground(action: action, context: context)
            } catch {
                await MainActor.run {
                    self?.showAlert(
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
        guard let activeGroup = workspace.activeGroup else { return }
        if let activeTab = activeGroup.activeTab {
            closeTab(groupID: activeGroup.id, tabID: activeTab.id)
        } else if workspace.mainPaneRoot.allTabGroups.count > 1 {
            closeGroup(id: activeGroup.id)
        }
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

    func focusCommitInput(amend: Bool = false) {
        guard appState.activeWorkspace != nil else { return }
        if !appState.isSidebarVisible || !appState.visibleSections.contains(.git) {
            appState.isSidebarVisible = true
            appState.visibleSections.insert(.git)
            appState.focusedSection = .git
            syncUI()
        }
        leftController.focusCommitInput(amend: amend)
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
        guard !updatePrepared else { return }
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
                message: "No formatter is configured for \(ext). Add a [[formatters]] entry in ~/.config/hammertime/config.toml or .hammertime.toml."
            )
            return
        }

        formattingTabIDs.insert(tabID)
        Task { @MainActor [weak self] in
            defer {
                if let self {
                    self.formattingTabIDs.remove(tabID)
                    if self.pendingSaveTabIDs.remove(tabID) != nil,
                       let currentWSIndex = self.appState.workspaces.firstIndex(where: { $0.mainPaneRoot.tab(withID: tabID) != nil }),
                       let currentTab = self.appState.workspaces[currentWSIndex].mainPaneRoot.tab(withID: tabID),
                       let currentFileURL = currentTab.fileURL,
                       let latestText = self.mainAreaController.currentText(for: tabID) {
                        self.finishSavingTab(
                            content: latestText,
                            to: currentFileURL,
                            tabID: tabID,
                            workspaceIndex: currentWSIndex
                        )
                    }
                }
            }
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
        appState.stageLayoutMode = .terminal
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
        appState.stageLayoutMode = .terminal
        appState.updateActiveWorkspace { context in
            _ = context.splitGroup(id: workspace.activeGroupID, axis: axis)
        }
        syncUI()
    }

    private func openOrSelectWorkspace(_ url: URL, openDefaultTreeIfEmpty: Bool) -> WorkspaceContext {
        let normalized = url.standardizedFileURL
        let context = appState.addOrSelectWorkspace(rootURL: normalized)
        let wsConfig = HammertimeConfigLoader.load(projectRoot: context.rootURL)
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
        onAgentControlConfigChanged?()
        if hasFinishedInit {
            refreshSessionRadar(force: true)
        }
        return appState.workspaces.first(where: { $0.id == context.id }) ?? context
    }

    private func closeWorkspace(id workspaceID: UUID) {
        guard confirmCloseWorkspace(id: workspaceID) else { return }
        let tabs = Set(appState.workspaces.first(where: { $0.id == workspaceID })?.terminalTabs().map(\.id) ?? [])
        closeTerminals(tabIDs: tabs) { [weak self] in self?.finishClosingWorkspace(id: workspaceID) }
    }

    private func finishClosingWorkspace(id workspaceID: UUID) {
        if let watcher = fileWatchers.removeValue(forKey: workspaceID) {
            watcher.stop()
        }
        if let workspace = appState.workspaces.first(where: { $0.id == workspaceID }) {
            for group in workspace.mainPaneRoot.allTabGroups {
                for tab in group.tabs {
                    diffCache.removeValue(forKey: tab.id)
                    diffLoadGenerations.removeValue(forKey: tab.id)
                    gitGutterGenerations.removeValue(forKey: tab.id)
                    pendingSaveTabIDs.remove(tab.id)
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
        onAgentControlConfigChanged?()
        syncUI()
        refreshSessionRadar(force: true)
    }

    private func selectWorkspace(id workspaceID: UUID) {
        appState.selectWorkspace(id: workspaceID)
        applyTheme(activeConfig.theme)
        syncUI()
        refreshGitState(for: workspaceID)
    }

    var currentTheme: HammertimeTheme {
        activeConfig.theme
    }

    var availableThemePalettes: [HammertimeColorPalette] {
        activeConfig.availableThemes()
    }

    func resolvePalette(for theme: HammertimeTheme) -> HammertimeColorPalette? {
        activeConfig.resolvePalette(for: theme)
    }

    var activeProjectConfigURL: URL? {
        guard let rootURL = appState.activeWorkspace?.rootURL else { return nil }
        let candidate = rootURL.appendingPathComponent(".hammertime.toml")
        return FileManager.default.fileExists(atPath: candidate.path) ? candidate : nil
    }

    func applyBroadcastSettingsUpdate(_ editable: HammertimeConfigWriter.EditableSettings) {
        let clampedTabLimit = max(0, editable.tabLimit)
        globalConfig.theme = editable.theme
        globalConfig.editorFontName = editable.editorFontName
        globalConfig.editorFontSize = editable.editorFontSize
        globalConfig.tabWidth = editable.tabWidth
        globalConfig.tabLimit = clampedTabLimit
        globalConfig.formatOnSave = editable.formatOnSave
        globalConfig.enableAgentControl = editable.enableAgentControl
        globalConfig.sessionRestoreMode = editable.sessionRestoreMode

        for index in appState.workspaces.indices {
            let wsID = appState.workspaces[index].id
            var wsConfig = configs[wsID] ?? globalConfig
            wsConfig.theme = editable.theme
            wsConfig.editorFontName = editable.editorFontName
            wsConfig.editorFontSize = editable.editorFontSize
            wsConfig.tabWidth = editable.tabWidth
            wsConfig.tabLimit = clampedTabLimit
            wsConfig.formatOnSave = editable.formatOnSave
            wsConfig.enableAgentControl = editable.enableAgentControl
            wsConfig.sessionRestoreMode = editable.sessionRestoreMode
            configs[wsID] = wsConfig
            appState.workspaces[index].tabLimit = clampedTabLimit
            mainAreaController.applyConfig(wsConfig, to: appState.workspaces[index])
        }

        syncUI()
    }

    func applyBroadcastAgentsUpdate(_ agents: [AgentPreset]) {
        globalConfig.agents = agents
        for workspace in appState.workspaces {
            if agents.isEmpty {
                configs[workspace.id]?.agents = []
            } else {
                let wsConfig = HammertimeConfigLoader.load(projectRoot: workspace.rootURL)
                configs[workspace.id]?.agents = wsConfig.agents
            }
        }
        syncUI()
    }

    func applyBroadcastKeybindingsUpdate(
        _ keybindings: [KeybindingAction: KeybindingShortcut],
        allowCtrlShortcutsInTerminal: Bool
    ) {
        globalConfig.keybindings = keybindings
        globalConfig.allowCtrlShortcutsInTerminal = allowCtrlShortcutsInTerminal
        for workspaceID in Array(configs.keys) {
            configs[workspaceID]?.keybindings = keybindings
            configs[workspaceID]?.allowCtrlShortcutsInTerminal = allowCtrlShortcutsInTerminal
        }
    }

    func applyBroadcastTheme(_ theme: HammertimeTheme) {
        globalConfig.theme = theme
        for workspaceID in Array(configs.keys) {
            configs[workspaceID]?.theme = theme
        }
        syncUI()
    }

    func refreshWindowTheme(theme: HammertimeTheme, palette: HammertimeColorPalette?) {
        window?.appearance = NSApp.appearance
        if let window {
            window.backgroundColor = HTColors.canvasFrame.resolvedColor(for: window.effectiveAppearance)
        }
        mainAreaController.refreshTheme(theme: theme, palette: palette)
        rightStageController.refreshTheme(theme: theme, palette: palette)
        mainHostController.refreshTheme()
        leftController.refreshTheme()
        shellToolbar.refreshTheme()
        rootController?.refreshTheme()
        refreshHTThemeHierarchy(in: window)
        quickOpenController.refreshTheme()
        findInFilesController.refreshTheme()
        commandPaletteController.refreshTheme()
        sessionRadarHUDController.refreshTheme()
    }

    func openProjectConfigFile() {
        guard let url = activeProjectConfigURL else { return }
        openFileInMainWindow(url)
    }

    func openFileInMainWindow(_ url: URL) {
        let standardized = url.standardizedFileURL
        if appState.activeWorkspace == nil {
            _ = openOrSelectWorkspace(standardized.deletingLastPathComponent(), openDefaultTreeIfEmpty: false)
        }
        appState.stageLayoutMode = .terminal
        appState.updateActiveWorkspace { context in
            context.openFile(standardized)
        }
        syncUI()
        window?.makeKeyAndOrderFront(nil)
    }

    private func applyTheme(_ theme: HammertimeTheme) {
        if let onRequestApplyTheme {
            onRequestApplyTheme(theme)
            return
        }
        let palette = activeConfig.resolvePalette(for: theme)
        if lastAppliedFallbackTheme == theme, lastAppliedFallbackPalette == palette {
            return
        }
        lastAppliedFallbackTheme = theme
        lastAppliedFallbackPalette = palette
        HammertimeAppDelegate.applyGlobalAppearance(theme: theme, palette: palette)
        refreshWindowTheme(theme: theme, palette: palette)
    }

    private func applyConfiguredSidebarWidth() {
        let splitView = splitViewController.splitView
        splitView.layoutSubtreeIfNeeded()
        guard splitView.bounds.width > 400 else { return }
        if appState.isSidebarVisible {
            let targetWidth = max(HTDesignTokens.Metrics.defaultSidebarWidth, CGFloat(appState.sidebarWidth))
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
        hasLocalUnsavedProjectChanges = true
        onLiveTerminalsChanged?()
        pendingSaveWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.saveCurrentProjectNow(force: false)
        }
        pendingSaveWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: item)
    }

    func invalidateProjectsCache() {
        cachedProjects = nil
    }

    func reloadSharedUIPreferences() {
        leftController.reloadSharedUIPreferences()
        gitLogController.reloadSharedUIPreferences()
        syncUI()
    }

    func buildPublishedLiveTerminals() -> [LivePublishedTerminal] {
        var published: [LivePublishedTerminal] = []
        for work in appState.allTerminalWorks() {
            let branch = work.session.isolationMode.worktreeMetadata?.branch
                ?? gitStatuses[work.workspaceID]?.branch.head
            let presentation = TerminalSmartTitleResolver.resolve(
                session: work.session,
                branchName: branch,
                workspaceName: work.workspaceName
            )
            let liveCwd = mainAreaController.workingDirectory(forTab: work.tabID, leafID: work.session.id)
            let cwd = liveCwd ?? work.session.workingDirectory
            let inferredAgent = Self.inferInternalAgentKind(for: work.session)
            let status: RadarSessionStatus
            switch presentation.severity {
            case .attention: status = .needsInput
            case .error: status = .error
            case .working: status = .working
            case .done, .idle: status = .idle
            }
            let wsRootPath = appState.workspaces.first(where: { $0.id == work.workspaceID })?.rootURL.standardizedFileURL.path
                ?? cwd.standardizedFileURL.path
            published.append(
                LivePublishedTerminal(
                    tabID: work.tabID,
                    workspaceID: work.workspaceID,
                    workspaceName: work.workspaceName,
                    workspaceRootPath: wsRootPath,
                    title: presentation.primaryTitle,
                    manualTitle: work.session.manualTitle,
                    workingDirectoryPath: cwd.standardizedFileURL.path,
                    branchName: branch,
                    isWorktree: work.session.isolationMode.isWorktree,
                    agentKind: inferredAgent.supportsResume ? inferredAgent : (work.session.detectedAgentKind ?? .genericCLI),
                    resumeSessionID: work.session.detectedResumeSessionID ?? work.session.pendingRestore?.resumeSessionID,
                    summary: work.session.detectedSessionSummary ?? work.session.agentState.currentTask,
                    status: status,
                    lastActivityAt: work.session.agentState.updatedAt ?? work.session.lastInteractedAt ?? Date(),
                    isPendingRestore: work.session.pendingRestore != nil,
                    persistentReferences: work.session.persistentReferences.isEmpty ? nil : work.session.persistentReferences
                )
            )
        }
        return published
    }

    /// Non-destructively merges updates written to disk by another Hammertime instance (Dev <-> Release)
    /// when this window becomes active without disturbing any live open PTYs in the current window.
    func syncProjectFromDiskIfNewer() {
        guard hasFinishedInit, !isTerminating else { return }
        guard let diskProject = projectStore.loadProject(id: currentProject.id),
              diskProject.storeRevision > lastSyncedProjectRevision else {
            return
        }

        let canonicalPath: (String) -> String = { raw in
            let url = URL(fileURLWithPath: raw).standardizedFileURL
            let resolved = FileTreeOperations.resolvedPathForContainment(url)
            return (resolved.count > 1 && resolved.hasSuffix("/")) ? String(resolved.dropLast()) : resolved
        }

        var existingIndexByPath: [String: Int] = [:]
        for (idx, ws) in appState.workspaces.enumerated() {
            existingIndexByPath[canonicalPath(ws.rootURL.path)] = idx
        }

        var didChangeUI = false
        for savedWS in diskProject.workspaces {
            let key = canonicalPath(savedWS.rootPath)
            if let idx = existingIndexByPath[key] {
                // If local workspace has no terminals while the closed/peer instance saved terminals there,
                // restore them as pendingRestore tabs so the user can resume in 1 click.
                if appState.workspaces[idx].terminalTabs().isEmpty {
                    let restoredWS = savedWS.toWorkspaceContext()
                    let incomingTerminals = restoredWS.terminalTabs()
                    if !incomingTerminals.isEmpty {
                        for tab in incomingTerminals {
                            if case .terminal(let session) = tab.kind {
                                _ = appState.workspaces[idx].openTerminal(session)
                                didChangeUI = true
                            }
                        }
                    }
                }
            } else {
                let restoredWS = savedWS.toWorkspaceContext()
                appState.workspaces.append(restoredWS)
                let wsConfig = HammertimeConfigLoader.load(projectRoot: restoredWS.rootURL)
                configs[restoredWS.id] = wsConfig
                appState.workspaces[appState.workspaces.count - 1].tabLimit = wsConfig.tabLimit
                startWatcherIfNeeded(for: restoredWS.id, rootURL: restoredWS.rootURL)
                refreshGitState(for: restoredWS.id)
                existingIndexByPath[key] = appState.workspaces.count - 1
                didChangeUI = true
            }
        }

        lastSyncedProjectRevision = diskProject.storeRevision
        currentProject.storeRevision = diskProject.storeRevision
        if didChangeUI {
            syncUI()
        }
        refreshSessionRadar(force: true)
    }

    private func listProjectsCached() -> [HammertimeProject] {
        if let cachedProjects {
            return cachedProjects
        }
        let loaded = projectStore.listProjects()
        cachedProjects = loaded
        return loaded
    }

    private func saveCurrentProjectNow(force: Bool) {
        pendingSaveWorkItem?.cancel()
        pendingSaveWorkItem = nil

        // Flush freshest live Ghostty working directories before writing snapshot to disk.
        for wsIndex in appState.workspaces.indices {
            for tab in appState.workspaces[wsIndex].terminalTabs() {
                guard case .terminal(let session) = tab.kind, session.pendingRestore == nil else { continue }
                if let liveCwd = mainAreaController.workingDirectory(forTab: tab.id, leafID: session.id)?.standardizedFileURL,
                   liveCwd != session.workingDirectory {
                    appState.workspaces[wsIndex].updateTerminalSession(tabID: tab.id) { current in
                        current.workingDirectory = liveCwd
                    }
                }
            }
        }

        let snapshot = HammertimeProject.snapshot(
            id: currentProject.id,
            name: currentProject.name,
            appState: appState,
            sectionHeightRatios: sectionHeightRatios,
            updatedAt: Date(),
            storeRevision: lastSyncedProjectRevision
        )

        if !force && snapshot.hasSameLayout(as: currentProject) {
            hasLocalUnsavedProjectChanges = false
            return
        }

        // If an untouched window is terminating while a peer instance wrote a newer revision to disk,
        // avoid overwriting the fresher peer state with a stale snapshot.
        if isTerminating && !hasLocalUnsavedProjectChanges && snapshot.hasSameLayout(as: currentProject) {
            if let diskRev = projectStore.loadProjectRevision(id: currentProject.id),
               diskRev > lastSyncedProjectRevision {
                return
            }
        }

        if force {
            projectSaveGeneration &+= 1
            if let saved = try? projectStore.saveProjectMerged(snapshot, baseRevision: lastSyncedProjectRevision) {
                applySavedProjectResult(saved)
            }
            return
        }

        projectSaveGeneration &+= 1
        let generation = projectSaveGeneration
        let store = projectStore
        let baseRevision = lastSyncedProjectRevision
        Self.projectSaveQueue.async { [weak self] in
            guard let saved = try? store.saveProjectMerged(snapshot, baseRevision: baseRevision) else {
                return
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.projectSaveGeneration == generation else { return }
                self.applySavedProjectResult(saved)
            }
        }
    }

    private func applySavedProjectResult(_ saved: HammertimeProject) {
        currentProject = saved
        lastSyncedProjectRevision = saved.storeRevision
        hasLocalUnsavedProjectChanges = false
        if var projects = cachedProjects,
           let idx = projects.firstIndex(where: { $0.id == saved.id }) {
            projects[idx] = saved
            cachedProjects = projects
        } else {
            cachedProjects = nil
        }
    }

    private func switchToProject(id: UUID) {
        guard id != currentProject.id else { return }
        saveCurrentProjectNow(force: true)
        guard let target = projectStore.loadProject(id: id) else { return }
        applyLoadedProject(target)
    }

    private func applyLoadedProject(_ project: HammertimeProject) {
        for watcher in fileWatchers.values {
            watcher.stop()
        }
        fileWatchers.removeAll()
        gitStatuses.removeAll()
        gitBranches.removeAll()
        gitStashes.removeAll()
        busyGitRemoteWorkspaces.removeAll()
        gitRefreshGenerations.removeAll()
        diffLoadGenerations.removeAll()
        gitGutterGenerations.removeAll()
        configs.removeAll()
        diffCache.removeAll()
        pendingSaveTabIDs.removeAll()

        mainAreaController.tearDownAll()

        let restored = project.restoreAppState()
        currentProject = project
        lastSyncedProjectRevision = project.storeRevision
        hasLocalUnsavedProjectChanges = false
        appState = restored.appState
        sectionHeightRatios = restored.sectionHeightRatios
        for index in appState.workspaces.indices {
            let workspace = appState.workspaces[index]
            let wsConfig = HammertimeConfigLoader.load(projectRoot: workspace.rootURL)
            configs[workspace.id] = wsConfig
            appState.workspaces[index].tabLimit = wsConfig.tabLimit
        }

        applyTheme(activeConfig.theme)
        leftController.applySectionHeightRatios(sectionHeightRatios)
        applyConfiguredSidebarWidth()
        startWatchersAndRefreshWorkspaces()
        onAgentControlConfigChanged?()
        onProjectIdentityChanged?()
        syncUI()
        if activeConfig.sessionRestoreMode == .auto {
            restoreAllPendingTerminals()
        }
        refreshSessionRadar(force: true)
    }

    private func newProjectPrompt() {
        let alert = NSAlert()
        alert.messageText = "New Project"
        alert.informativeText = "Enter a name for the new project:"
        alert.addButton(withTitle: "Create")
        alert.addButton(withTitle: "Cancel")

        let existingCount = listProjectsCached().count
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
        let newProject = HammertimeProject.snapshot(
            name: projectName,
            appState: newState,
            sectionHeightRatios: sectionHeightRatios
        )
        try? projectStore.saveProject(newProject)
        invalidateProjectsCache()
        onProjectsListChanged?()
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
        invalidateProjectsCache()
        onProjectsListChanged?()
        syncUI()
    }

    private func deleteCurrentProject() {
        let allProjects = listProjectsCached()
        guard allProjects.count > 1 else { return }

        let deletedID = currentProject.id
        try? projectStore.deleteProject(id: deletedID)
        invalidateProjectsCache()
        onProjectsListChanged?()

        let remaining = listProjectsCached()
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
        var reloadPairs: [(tabID: UUID, content: String?)] = []
        appState.updateWorkspace(id: workspaceID) { context in
            for url in urls {
                let action = context.applyExternalFileChange(at: url)
                if case .autoReload(let tabID) = action {
                    if FileContentClassifier.classifyFile(at: url) == .text {
                        if let content = self.readFileText(at: url) {
                            reloadPairs.append((tabID, content))
                        }
                    } else {
                        reloadPairs.append((tabID, nil))
                    }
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
        mainHostController.attachRightStageController(rightStageController)
        splitViewController.addSplitViewItem(leftItem)
        splitViewController.addSplitViewItem(mainItem)

        wireCallbacks()

        let root = RootContainerViewController(
            toolbar: shellToolbar,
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
        toolRail.onNewWorktree = { [weak self] in
            self?.promptNewWorktreeTerminal()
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
            self?.toggleSidebar(section: .workspaces)
        }
        toolRail.onGit = { [weak self] in
            self?.toggleSidebar(section: .git)
        }
        toolRail.onSearch = { [weak self] in
            self?.showFindInFiles()
        }

        shellToolbar.onSelectStageMode = { [weak self] mode in
            guard let self else { return }
            self.appState.stageLayoutMode = mode
            if mode == .split {
                let slots = self.appState.visibleStageTerminalSlots()
                self.appState.primarySplitTerminalID = slots.first?.work.tabID
                self.appState.secondarySplitTerminalID = slots.count > 1 ? slots[1].work.tabID : nil
            }
            self.syncUI()
        }
        shellToolbar.onRestoreAllPendingTerminals = { [weak self] in
            self?.restoreAllPendingTerminals()
        }
        shellToolbar.onJumpAttention = { [weak self] in
            self?.jumpToNextAttentionTerminal()
        }
        shellToolbar.onOpenSessionRadar = { [weak self] in
            self?.showSessionRadar()
        }
        shellToolbar.onToggleGitLog = { [weak self] in
            self?.toggleGitLogDock()
        }
        shellToolbar.onToggleStagePanel = { [weak self] in
            self?.toggleRightStagePanel()
        }
        shellToolbar.onDropIntoStage = { [weak self] item in
            self?.handleStageDrop(item)
        }
        shellToolbar.onOpenCommandPalette = { [weak self] in
            self?.showCommandPalette()
        }
        shellToolbar.onOpenProjectMenu = { [weak self] anchor in
            self?.leftController.presentProjectMenu(from: anchor)
        }
        shellToolbar.onBifrostTapped = { [weak self] in
            self?.triggerMolotilkaSplitFlap()
        }
        mainAreaController.onBifrostTapped = { [weak self] in
            self?.triggerMolotilkaSplitFlap()
        }

        sidebarIsolationFilterPill.onSelect = { [weak self] raw in
            guard let self, let filter = SidebarIsolationFilter(rawValue: raw) else { return }
            self.sidebarIsolationFilter = filter
            self.syncUI()
        }
        leftController.workspacePodsController.setHeaderFilterAccessory(sidebarIsolationFilterPill, height: 32)
        leftController.workspacePodsController.terminalFilterPredicate = { [weak self] work in
            guard let self else { return true }
            switch self.sidebarIsolationFilter {
            case .all: return true
            case .worktree: return work.session.isolationMode.isWorktree
            case .local: return !work.session.isolationMode.isWorktree
            }
        }
        leftController.workspacePodsController.isolationPresentationProvider = { [weak self] work in
            guard let self else { return (nil, nil, false, false) }
            let isGit = self.gitStatuses[work.workspaceID] != nil
            switch work.session.isolationMode {
            case .worktree(let meta):
                return (.worktree, "WT · \(meta.branch)", false, true)
            case .local:
                return (.local, "Local", isGit, false)
            }
        }
        stageDeckController.isolationPresentationProvider = { [weak self] work in
            guard let self else { return (nil, nil, false) }
            let isGit = self.gitStatuses[work.workspaceID] != nil
            switch work.session.isolationMode {
            case .worktree(let meta):
                return (.worktree, "WT · \(meta.branch)", false)
            case .local:
                return (.local, "Local", isGit)
            }
        }
        stageDeckController.onPromoteToWorktree = { [weak self] wsID, tabID in
            self?.promoteTerminalToWorktree(workspaceID: wsID, tabID: tabID)
        }
        mainAreaController.onPromoteTerminalToWorktree = { [weak self] tabID in
            guard let self, let work = self.appState.allTerminalWorks().first(where: { $0.tabID == tabID }) else { return }
            self.promoteTerminalToWorktree(workspaceID: work.workspaceID, tabID: tabID)
        }
        mainAreaController.onMergeTerminalWorktree = { [weak self] tabID in
            guard let self, let work = self.appState.allTerminalWorks().first(where: { $0.tabID == tabID }) else { return }
            self.mergeTerminalWorktree(workspaceID: work.workspaceID, tabID: tabID)
        }

        gitLogController.onCreateWorktreeAtRevision = { [weak self] baseRef in
            self?.promptNewWorktreeTerminal(baseRef: baseRef)
        }
        gitLogController.onSelectWorktreeOverlay = { [weak self] overlay in
            guard let self, let wsID = overlay.workspaceID, let tabID = overlay.terminalTabID else { return }
            self.focusTerminalWork(workspaceID: wsID, tabID: tabID)
        }

        stageDeckController.onFocusTerminalWork = { [weak self] wsID, tabID in
            self?.focusTerminalWork(workspaceID: wsID, tabID: tabID)
        }
        stageDeckController.onExpandToSingleTerminal = { [weak self] wsID, tabID in
            guard let self else { return }
            self.appState.stageLayoutMode = .terminal
            self.focusTerminalWork(workspaceID: wsID, tabID: tabID)
        }
        stageDeckController.onRequestNewTerminal = { [weak self] in
            self?.addTerminalSession()
        }

        mainHostController.onDockModeChanged = { [weak self] _ in
            self?.syncUI()
        }
        mainHostController.onRightStageVisibilityChanged = { [weak self] _ in
            self?.syncUI()
        }

        rightStageController.onToggleWide = { [weak self] in
            guard let self else { return }
            self.mainHostController.toggleRightStageWide()
            self.rightStageController.setWideState(self.mainHostController.isRightStageWideMode)
        }
        rightStageController.onClose = { [weak self] in
            self?.mainHostController.setRightStageVisible(false)
        }
        rightStageController.onOpenFileInMainEditor = { [weak self] url in
            self?.openFileInMainWindow(url)
        }
        rightStageController.onOpenDiffInMainWindow = { [weak self] url, staged in
            guard let self, let wsID = self.appState.activeWorkspaceID else { return }
            self.openDiffInMainTab(fileURL: url, staged: staged, workspaceID: wsID)
        }
        rightStageController.onOpenProjectTreeInMainWindow = { [weak self] in
            guard let self else { return }
            self.appState.stageLayoutMode = .terminal
            self.appState.updateActiveWorkspace { context in
                _ = context.openProjectTree()
            }
            self.syncUI()
        }
        rightStageController.onSendTextToAgent = { [weak self] text in
            self?.sendStageContextToActiveAgent(text)
        }
        rightStageController.onSendReferenceToTerminal = { [weak self] ref, tabID in
            guard let self, let wsID = self.appState.activeWorkspaceID else { return }
            _ = self.pasteTextToTerminal(ref, tabID: tabID, in: wsID)
        }
        rightStageController.gitChangesProvider = { [weak self] in
            guard let self,
                  let wsID = self.appState.activeWorkspaceID,
                  let workspace = self.appState.activeWorkspace,
                  let status = self.gitStatuses[wsID] else {
                return []
            }
            var items: [(path: String, fileURL: URL, staged: Bool)] = []
            for entry in status.unstagedEntries {
                items.append((entry.path, workspace.rootURL.appendingPathComponent(entry.path), false))
            }
            for entry in status.stagedEntries {
                items.append((entry.path, workspace.rootURL.appendingPathComponent(entry.path), true))
            }
            return items
        }
        rightStageController.openFilesProvider = { [weak self] in
            guard let workspace = self?.appState.activeWorkspace else { return [] }
            var seen: Set<String> = []
            var items: [(title: String, fileURL: URL)] = []
            for group in workspace.mainPaneRoot.allTabGroups {
                for tab in group.tabs {
                    guard case .file = tab.kind, let url = tab.fileURL else { continue }
                    let key = url.standardizedFileURL.path
                    if seen.insert(key).inserted {
                        items.append((tab.title, url))
                    }
                }
            }
            return items
        }
        rightStageController.onRequestLoadDiffInStage = { [weak self] fileURL, staged in
            self?.openDiffInRightStage(fileURL: fileURL, staged: staged)
        }
        rightStageController.onRequestOpenFileInStage = { [weak self] fileURL in
            self?.openFileInRightStage(fileURL: fileURL)
        }
        rightStageController.onRequestOpenProjectTreeInStage = { [weak self] in
            self?.openProjectTreeInRightStage()
        }
        rightStageController.onReceiveStageDrop = { [weak self] item in
            self?.handleStageDrop(item)
        }
        rightStageController.onOpenInTerminal = { [weak self] directoryURL in
            self?.addTerminalSession(workingDirectory: directoryURL)
        }
        rightStageController.onWillMutateFileTreePaths = { [weak self] urls in
            self?.recordUserFileMutations(urls)
        }
        rightStageController.onDidRenameFileTreeItem = { [weak self] oldURL, newURL in
            self?.handleFileTreeRenamedItem(from: oldURL, to: newURL)
        }
        rightStageController.onDidDeleteFileTreeItems = { [weak self] urls in
            self?.handleFileTreeDeletedItems(at: urls)
        }
        rightStageController.openTerminalTargetsProvider = { [weak self] in
            self?.appState.activeWorkspace?.terminalTabs().map { (tabID: $0.id, title: $0.title) } ?? []
        }
        rightStageController.onSendFileTreeURLsToTerminal = { [weak self] urls, targetTerminalTabID in
            self?.sendFileURLsToTerminal(urls, fromTabID: nil, targetTerminalTabID: targetTerminalTabID)
        }
        rightStageController.fileTreePluginActionsProvider = { [weak self] targetURL in
            guard let self else { return [] }
            return self.activeConfig.actions.filter { $0.matches(context: .fileTree, fileURL: targetURL) }
        }
        rightStageController.onRunFileTreePluginAction = { [weak self] action, targetURL in
            self?.runFileTreePluginAction(action, targetURL: targetURL)
        }

        gitLogController.onGitMutationCompleted = { [weak self] rootURL in
            guard let self else { return }
            if let ws = self.appState.workspaces.first(where: { $0.rootURL.standardizedFileURL == rootURL.standardizedFileURL }) {
                self.refreshGitState(for: ws.id)
                self.refreshOpenDiffTabs(in: ws)
                self.mainAreaController.refreshProjectTrees(in: ws)
            }
        }
        gitLogController.onGitError = { [weak self] title, message in
            self?.showGitErrorAlert(title: title, message: message)
        }
        gitLogController.onOpenFileInEditor = { [weak self] fileURL in
            self?.openFileInMainWindow(fileURL)
        }
        gitLogController.onOpenExternalDiff = { [weak self] fileURL, title, diff in
            guard let self else { return }
            self.rightStageController.showDiff(
                workspaceRootURL: self.appState.activeWorkspace?.rootURL,
                fileURL: fileURL,
                title: title,
                diff: diff,
                isReadOnly: true
            )
            self.mainHostController.setRightStageVisible(true)
            self.syncUI()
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
        leftController.onToggleWorkspaceCollapse = { [weak self] workspaceID in
            guard let self else { return }
            self.appState.toggleWorkspaceCollapsed(workspaceID)
            self.syncUI()
        }
        leftController.onNewTerminalInWorkspace = { [weak self] workspaceID in
            guard let self else { return }
            self.appState.selectWorkspace(id: workspaceID)
            self.appState.setWorkspaceCollapsed(workspaceID, collapsed: false)
            self.addTerminalSession()
        }
        leftController.onLaunchAgentInWorkspace = { [weak self] workspaceID, preset in
            guard let self else { return }
            self.appState.selectWorkspace(id: workspaceID)
            self.appState.setWorkspaceCollapsed(workspaceID, collapsed: false)
            self.launchAgent(preset)
        }
        leftController.onNewWorktreeInWorkspace = { [weak self] workspaceID in
            self?.promptNewWorktreeTerminal(workspaceID: workspaceID)
        }
        leftController.onPromoteTerminalToWorktree = { [weak self] workspaceID, tabID in
            self?.promoteTerminalToWorktree(workspaceID: workspaceID, tabID: tabID)
        }
        leftController.onMergeTerminalWorktree = { [weak self] workspaceID, tabID in
            self?.mergeTerminalWorktree(workspaceID: workspaceID, tabID: tabID)
        }
        leftController.onCloseWorkspace = { [weak self] workspaceID in
            self?.closeWorkspace(id: workspaceID)
        }
        leftController.onFocusTerminalWork = { [weak self] workspaceID, tabID in
            self?.focusTerminalWork(workspaceID: workspaceID, tabID: tabID)
        }
        leftController.onSplitTerminalWork = { [weak self] workspaceID, tabID in
            self?.openTerminalInSplitMode(workspaceID: workspaceID, tabID: tabID)
        }
        leftController.onRenameTerminalWork = { [weak self] workspaceID, tabID, title in
            guard let self else { return }
            self.appState.setTerminalManualTitle(title, tabID: tabID, in: workspaceID)
            self.syncUI()
        }
        leftController.onCloseTerminalWork = { [weak self] workspaceID, tabID in
            self?.closeTerminalWork(workspaceID: workspaceID, tabID: tabID)
        }
        leftController.onContinueRadarSession = { [weak self] item in
            self?.handleRadarContinue(item, openInSplit: false)
        }
        leftController.onOpenSessionRadar = { [weak self] in
            self?.showSessionRadar()
        }
        sessionRadarHUDController.onContinueSession = { [weak self] item, openInSplit in
            self?.handleRadarContinue(item, openInSplit: openInSplit)
        }
        sessionRadarHUDController.onFocusParentApp = { [weak self] item in
            self?.activateExternalParentApp(for: item)
        }
        sessionRadarHUDController.onRefreshRequested = { [weak self] in
            self?.refreshSessionRadar(force: true)
        }
        leftController.onOpenDiff = { [weak self] url, staged in
            guard let self, let wsID = self.appState.activeWorkspaceID else { return }
            self.appState.stageLayoutMode = .terminal
            var createdTab: MainTabItem?
            self.appState.updateActiveWorkspace { context in
                createdTab = context.openDiff(url, staged: staged)
            }
            self.syncUI()
            if let createdTab {
                self.loadDiff(for: createdTab, in: wsID)
            }
        }
        leftController.onOpenDiffInSplit = { [weak self] url, staged in
            guard let self, let wsID = self.appState.activeWorkspaceID else { return }
            self.appState.stageLayoutMode = .terminal
            var createdTab: MainTabItem?
            self.appState.updateActiveWorkspace { context in
                let newGroupID = context.splitGroup(id: context.activeGroupID, axis: .vertical)
                createdTab = context.openDiff(url, staged: staged, inGroup: newGroupID)
            }
            self.syncUI()
            if let createdTab {
                self.loadDiff(for: createdTab, in: wsID)
            }
        }
        leftController.onOpenDiffInStage = { [weak self] url, staged in
            self?.openDiffInRightStage(fileURL: url, staged: staged)
        }
        leftController.onOpenFile = { [weak self] url in
            guard let self else { return }
            self.appState.stageLayoutMode = .terminal
            self.appState.updateActiveWorkspace { context in
                context.openFile(url)
            }
            self.syncUI()
        }
        leftController.onOpenFileInStage = { [weak self] url in
            self?.openFileInRightStage(fileURL: url)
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
        leftController.onCommit = { [weak self] message, amend in
            self?.performCommit(message: message, amend: amend)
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
        leftController.onForcePush = { [weak self] in
            self?.gitForcePush()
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
        leftController.onOpenGitConsole = { [weak self] in
            self?.onOpenGitConsole?()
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
        mainAreaController.onCloseOtherTabs = { [weak self] groupID, keepingTabID in
            guard let self,
                  let group = self.appState.activeWorkspace?.mainPaneRoot.group(for: groupID) else {
                return
            }
            let others = group.tabs.map(\.id).filter { $0 != keepingTabID }
            for otherID in others {
                self.closeTab(groupID: groupID, tabID: otherID)
            }
        }
        mainAreaController.onMoveTab = { [weak self] tabID, sourceGroupID, targetGroupID, targetIndex in
            guard let self else { return }
            self.appState.updateActiveWorkspace { context in
                _ = context.moveTab(id: tabID, from: sourceGroupID, to: targetGroupID, at: targetIndex)
            }
            self.syncUI()
        }
        mainAreaController.onSplitGroup = { [weak self] groupID, axis in
            guard let self else { return }
            self.appState.stageLayoutMode = .terminal
            self.appState.updateActiveWorkspace { context in
                _ = context.splitGroup(id: groupID, axis: axis)
            }
            self.syncUI()
        }
        mainAreaController.onSplitTab = { [weak self] groupID, tabID, axis in
            guard let self else { return }
            self.appState.stageLayoutMode = .terminal
            self.appState.updateActiveWorkspace { context in
                _ = context.splitTabIntoNewGroup(tabID: tabID, fromGroup: groupID, axis: axis)
            }
            self.syncUI()
        }
        mainAreaController.onCloseGroup = { [weak self] groupID in
            self?.closeGroup(id: groupID)
        }
        mainAreaController.onOpenTabInStage = { [weak self] _, tabID in
            guard let self,
                  let tab = self.appState.activeWorkspace?.mainPaneRoot.tab(withID: tabID) else {
                return
            }
            switch tab.kind {
            case .diff(let staged):
                if let fileURL = tab.fileURL {
                    self.openDiffInRightStage(fileURL: fileURL, staged: staged)
                }
            case .file:
                if let fileURL = tab.fileURL {
                    self.openFileInRightStage(fileURL: fileURL)
                }
            case .projectTree:
                self.openProjectTreeInRightStage()
            case .terminal:
                break
            }
        }
        mainAreaController.onNewFile = { [weak self] in
            self?.promptNewFile()
        }
        mainAreaController.onNewTerminal = { [weak self] in
            self?.addTerminalSession()
        }
        mainAreaController.onOpenProjectTree = { [weak self] groupID in
            guard let self else { return }
            self.appState.stageLayoutMode = .terminal
            self.appState.updateActiveWorkspace { context in
                _ = context.openProjectTree(inGroup: groupID)
            }
            self.syncUI()
        }
        mainAreaController.onOpenDiff = { [weak self] groupID, url, staged in
            guard let self, let wsID = self.appState.activeWorkspaceID else { return }
            self.appState.stageLayoutMode = .terminal
            var createdTab: MainTabItem?
            self.appState.updateActiveWorkspace { context in
                createdTab = context.openDiff(url, staged: staged, inGroup: groupID)
            }
            self.syncUI()
            if let createdTab {
                self.loadDiff(for: createdTab, in: wsID)
            }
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
            guard let self else { return }
            self.appState.stageLayoutMode = .terminal
            self.appState.updateActiveWorkspace { context in
                context.openFile(url)
            }
            self.syncUI()
        }
        mainAreaController.onOpenFileInStage = { [weak self] url in
            self?.openFileInRightStage(fileURL: url)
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
            let config: HammertimeConfig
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
            guard let self else { return }
            self.appState.stageLayoutMode = .terminal
            self.appState.updateActiveWorkspace { context in
                context.openFile(url, line: line, column: 1)
            }
            self.syncUI()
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
        mainAreaController.onTerminalLeafSnapshotChanged = { [weak self] tabID, leafID, snapshot in
            guard let self else { return }
            self.updateTabAcrossWorkspaces(tabID: tabID) { context in
                context.updateTerminalSessionIfChanged(tabID: tabID) { session in
                    guard session.splitRoot.leafSessionIDs.contains(leafID) else { return }
                    session.leafSnapshots[leafID] = snapshot
                }
            }
            self.scheduleSyncUI()
        }
        mainAreaController.onTerminalLeafConnected = { [weak self] tabID, _ in
            guard let self, self.mainAreaController.hasHostsForAllLeaves(tabID: tabID) else { return }
            self.updateTabAcrossWorkspaces(tabID: tabID) { context in
                context.updateTerminalSessionIfChanged(tabID: tabID) { session in
                    session.pendingRestore = nil
                }
            }
            self.scheduleSyncUI()
        }
        mainAreaController.onTerminalSplitRootChanged = { [weak self] tabID, tree in
            self?.updateTabAcrossWorkspaces(tabID: tabID) { context in
                context.updateTerminalSessionIfChanged(tabID: tabID) { session in
                    guard session.splitRoot.leafSessionIDs == tree.leafSessionIDs else { return }
                    session.splitRoot = tree
                }
            }
            self?.scheduleProjectSave()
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
        mainAreaController.onTerminalLeafFocused = { [weak self] tabID, leafID in
            guard let self else { return }
            self.updateTabAcrossWorkspaces(tabID: tabID) { context in
                context.updateTerminalSessionIfChanged(tabID: tabID) { session in
                    session.focusedLeafID = leafID
                }
            }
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
            guard let self else { return }
            self.appState.stageLayoutMode = .terminal
            self.appState.updateActiveWorkspace { context in
                context.openFile(url, line: line, column: column)
            }
            self.syncUI()
        }
        mainAreaController.onResumePendingTerminal = { [weak self] tabID in
            self?.activatePendingTerminal(tabID: tabID, resumeAgent: true)
        }
        mainAreaController.onOpenPendingShellOnly = { [weak self] tabID in
            self?.activatePendingTerminal(tabID: tabID, resumeAgent: false)
        }

        quickOpenController.onSelectFile = { [weak self] url in
            guard let self else { return }
            self.appState.stageLayoutMode = .terminal
            self.appState.updateActiveWorkspace { context in
                context.openFile(url)
            }
            self.syncUI()
        }
        quickOpenController.onClose = { [weak self] in
            self?.quickOpenIndexTask?.cancel()
            self?.quickOpenIndexTask = nil
        }

        findInFilesController.onSelectMatch = { [weak self] match in
            guard let self else { return }
            self.appState.stageLayoutMode = .terminal
            self.appState.updateActiveWorkspace { context in
                context.openFile(match.url, line: match.line, column: match.column)
            }
            self.syncUI()
        }

        commandPaletteController.onSelectAction = { [weak self] action in
            self?.runPluginActionFromPalette(action)
        }
        commandPaletteController.onSelectTheme = { [weak self] theme in
            self?.onRequestSelectTheme?(theme)
        }
        commandPaletteController.onOpenSettings = { [weak self] in
            self?.onRequestShowSettings?()
        }
        commandPaletteController.onNewWindow = { [weak self] in
            self?.onRequestNewWindow?()
        }
        commandPaletteController.onOpenGitConsole = { [weak self] in
            self?.onOpenGitConsole?()
        }
    }

    private func closeTab(groupID: UUID, tabID: UUID) {
        let workspaceID = appState.activeWorkspaceID
        var terminalIDs: Set<UUID> = []
        if let workspace = appState.activeWorkspace,
           let tab = workspace.mainPaneRoot.tab(withID: tabID) {
            switch tab.kind {
            case .terminal(let session):
                terminalIDs.insert(tabID)
                guard confirmCloseTerminal(session: session, closingPaneOnly: false) else {
                    return
                }
            case .file:
                if tab.isDirty, let fileURL = tab.fileURL {
                    guard confirmCloseDirtyFileTab(
                        workspaceID: workspace.id,
                        tabID: tab.id,
                        fileURL: fileURL,
                        title: tab.title
                    ) else {
                        return
                    }
                }
            case .diff, .projectTree:
                break
            }
        }
        closeTerminals(tabIDs: terminalIDs) { [weak self] in
            self?.finishClosingTab(groupID: groupID, tabID: tabID, workspaceID: workspaceID)
        }
    }

    private func finishClosingTab(groupID: UUID, tabID: UUID, workspaceID: UUID?) {
        diffCache.removeValue(forKey: tabID)
        diffLoadGenerations.removeValue(forKey: tabID)
        gitGutterGenerations.removeValue(forKey: tabID)
        pendingSaveTabIDs.remove(tabID)
        if let index = appState.workspaces.firstIndex(where: { $0.id == workspaceID }) {
            _ = appState.workspaces[index].closeTab(id: tabID, inGroup: groupID)
        }
        syncUI()
    }

    private func closeGroup(id groupID: UUID) {
        guard let workspace = appState.activeWorkspace,
              workspace.mainPaneRoot.allTabGroups.count > 1,
              let group = workspace.mainPaneRoot.group(for: groupID) else {
            return
        }
        for tab in group.tabs {
            switch tab.kind {
            case .terminal(let session):
                guard confirmCloseTerminal(session: session, closingPaneOnly: false) else {
                    return
                }
            case .file:
                if tab.isDirty, let fileURL = tab.fileURL {
                    guard confirmCloseDirtyFileTab(
                        workspaceID: workspace.id,
                        tabID: tab.id,
                        fileURL: fileURL,
                        title: tab.title
                    ) else {
                        return
                    }
                }
            case .diff, .projectTree:
                break
            }
        }
        let terminalIDs = Set(group.tabs.compactMap { tab -> UUID? in
            if case .terminal = tab.kind { return tab.id }; return nil
        })
        closeTerminals(tabIDs: terminalIDs) { [weak self] in
            guard let self, let index = self.appState.workspaces.firstIndex(where: { $0.id == workspace.id }) else { return }
            for tab in group.tabs {
                self.diffCache.removeValue(forKey: tab.id)
                self.diffLoadGenerations.removeValue(forKey: tab.id)
                self.gitGutterGenerations.removeValue(forKey: tab.id)
                self.pendingSaveTabIDs.remove(tab.id)
            }
            _ = self.appState.workspaces[index].closeGroup(id: groupID)
            self.syncUI()
        }
    }

    private func closeTerminals(tabIDs: Set<UUID>, leafID: UUID? = nil, completion: @escaping @MainActor () -> Void) {
        guard !isTerminating, closingTerminalTabs.isDisjoint(with: tabIDs) else { return }
        guard !tabIDs.isEmpty else { completion(); return }
        closingTerminalTabs.formUnion(tabIDs)
        Task { [weak self] in
            guard let self else { return }
            defer { self.closingTerminalTabs.subtract(tabIDs) }
            do {
                try await PersistentTerminalController.shared.terminate(tabIDs: tabIDs, leafID: leafID)
                completion()
            } catch { self.showTerminalCloseError(error) }
        }
    }

    private func showTerminalCloseError(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = "Не удалось закрыть терминал"
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    private func confirmCloseDirtyFileTab(
        workspaceID: UUID,
        tabID: UUID,
        fileURL: URL,
        title: String
    ) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Do you want to save the changes made to \"\(title)\"?"
        alert.informativeText = "Your changes will be lost if you don't save them."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Don't Save")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        alert.hideAppIcon()

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            return saveDirtyTabs([(workspaceID: workspaceID, tabID: tabID, fileURL: fileURL)])
        case .alertSecondButtonReturn:
            return true
        default:
            return false
        }
    }

    private func closeTerminalWork(workspaceID: UUID, tabID: UUID) {
        if let workspace = appState.workspaces.first(where: { $0.id == workspaceID }),
           let tab = workspace.mainPaneRoot.tab(withID: tabID),
           case .terminal(let session) = tab.kind,
           !confirmCloseTerminal(session: session, closingPaneOnly: false) {
            return
        }
        closeTerminals(tabIDs: [tabID]) { [weak self] in
            guard let self else { return }
            self.diffCache.removeValue(forKey: tabID)
            self.appState.updateWorkspace(id: workspaceID) { context in
                for group in context.mainPaneRoot.allTabGroups where group.tabs.contains(where: { $0.id == tabID }) {
                    _ = context.closeTab(id: tabID, inGroup: group.id)
                    break
                }
            }
            self.syncUI()
        }
    }

    private func saveTab(id tabID: UUID, content: String) {
        guard !updatePrepared else { return }
        guard let wsIndex = appState.workspaces.firstIndex(where: { $0.mainPaneRoot.tab(withID: tabID) != nil }),
              let tab = appState.workspaces[wsIndex].mainPaneRoot.tab(withID: tabID),
              let fileURL = tab.fileURL
        else { return }

        let wsID = appState.workspaces[wsIndex].id
        let rootURL = appState.workspaces[wsIndex].rootURL
        let config = configs[wsID] ?? globalConfig

        if formattingTabIDs.contains(tabID) {
            pendingSaveTabIDs.insert(tabID)
            return
        }

        if let formatter = config.formatter(for: fileURL, forSave: true) {
            formattingTabIDs.insert(tabID)
            Task { @MainActor [weak self] in
                defer {
                    self?.formattingTabIDs.remove(tabID)
                    self?.pendingSaveTabIDs.remove(tabID)
                }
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
                        let textToWrite = self.mainAreaController.currentText(for: tabID) ?? content
                        self.finishSavingTab(
                            content: textToWrite,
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
              let fileURL = tab.fileURL
        else { return }

        let content: String?
        if FileContentClassifier.classifyFile(at: fileURL) == .text {
            guard let text = readFileText(at: fileURL) else { return }
            content = text
        } else {
            content = nil
        }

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

    func gitForcePush() {
        guard let workspace = appState.activeWorkspace,
              let status = gitStatuses[workspace.id],
              !busyGitRemoteWorkspaces.contains(workspace.id)
        else { return }

        let branchText = status.branch.head.map { "branch \"\($0)\"" } ?? "the current branch"
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Force push \(branchText)?"
        alert.informativeText = "Running git push --force-with-lease will rewrite remote history if no new upstream commits were pushed."
        let forceButton = alert.addButton(withTitle: "Force Push")
        forceButton.hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        alert.hideAppIcon()
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        runGitMutation(failureTitle: "Force Push Failed", isRemote: true) { repoURL, service in
            try await service.push(in: repoURL, forceWithLease: true)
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
        guard let name = HammertimeNamePrompt.run(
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

        guard let message = HammertimeNamePrompt.run(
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

    private func performCommit(message: String, amend: Bool = false) {
        guard !updatePrepared else { return }
        guard let workspace = appState.activeWorkspace else { return }
        let wsID = workspace.id
        let rootURL = workspace.rootURL
        let service = gitService
        gitMutationCount += 1
        Task { [weak self] in
            defer { self?.gitMutationCount -= 1 }
            do {
                try await service.commit(in: rootURL, message: message, amend: amend)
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
                        title: amend ? "Amend Failed" : "Commit Failed",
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
        guard !updatePrepared else { return }
        guard let workspace = appState.activeWorkspace else { return }
        let wsID = workspace.id
        if isRemote {
            guard !busyGitRemoteWorkspaces.contains(wsID) else { return }
            busyGitRemoteWorkspaces.insert(wsID)
            syncUI()
        }
        let rootURL = workspace.rootURL
        let service = gitService
        gitMutationCount += 1
        Task { [weak self] in
            defer { self?.gitMutationCount -= 1 }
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
                    self.showGitErrorAlert(
                        title: failureTitle,
                        message: error.localizedDescription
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
                    self.gitLogController.notifyGitRepositoryChanged(for: rootURL)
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
        let generation = (gitGutterGenerations[tabID] ?? 0) &+ 1
        gitGutterGenerations[tabID] = generation
        Task { [weak self] in
            let diffOutput = await service.diffAgainstHead(in: rootURL, path: relPath)
            let markers: [Int: GitGutterLineKind]
            if let diffOutput, let fileDiff = GitDiffParser.parseSingle(diffOutput) {
                markers = GitGutterDiff.markers(from: fileDiff)
            } else {
                markers = [:]
            }
            await MainActor.run {
                guard let self,
                      self.gitGutterGenerations[tabID] == generation,
                      self.appState.workspaces.contains(where: { $0.mainPaneRoot.tab(withID: tabID) != nil })
                else { return }
                self.mainAreaController.setGitGutterMarkers(markers, for: tabID)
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
                if case .file = tab.kind, let fileURL = tab.fileURL {
                    if FileContentClassifier.classifyFile(at: fileURL) == .text {
                        if let text = readFileText(at: fileURL) {
                            mainAreaController.reloadBuffer(for: tab.id, content: text)
                        }
                    } else {
                        mainAreaController.reloadBuffer(for: tab.id, content: nil)
                    }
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
        let generation = (diffLoadGenerations[tabID] ?? 0) &+ 1
        diffLoadGenerations[tabID] = generation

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
                    guard let self,
                          self.diffLoadGenerations[tabID] == generation,
                          self.appState.workspaces.first(where: { $0.id == workspaceID })?.mainPaneRoot.tab(withID: tabID) != nil
                    else { return }
                    self.diffCache[tabID] = (parsed, isUntracked)
                    self.syncUI()
                }
            } catch {
                await MainActor.run {
                    guard let self,
                          self.diffLoadGenerations[tabID] == generation,
                          self.appState.workspaces.first(where: { $0.id == workspaceID })?.mainPaneRoot.tab(withID: tabID) != nil
                    else { return }
                    self.diffCache[tabID] = (nil, isUntracked)
                    self.syncUI()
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
            rightStageController.refreshProjectTree()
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
            diffLoadGenerations.removeValue(forKey: tabID)
            gitGutterGenerations.removeValue(forKey: tabID)
            pendingSaveTabIDs.remove(tabID)
        }
        syncUI()
        if let workspace = appState.workspaces.first(where: { $0.id == wsID }) {
            mainAreaController.refreshProjectTrees(in: workspace)
            rightStageController.refreshProjectTree()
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
        let launchCommand = PluginActionService.agentLaunchCommand(for: preset)
        let session = TerminalSession(
            id: sessionID,
            title: preset.name,
            workingDirectory: workspace.rootURL,
            foregroundProcess: preset.name,
            activity: .running,
            initialCommand: launchCommand,
            detectedAgentKind: ClaudeHooksConfig.isClaudePreset(id: preset.id, command: preset.command) ? .claude : nil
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

    func focusTerminalWork(workspaceID: UUID, tabID: UUID) {
        if appState.stageLayoutMode == .split {
            let existingSlots = appState.visibleStageTerminalSlots()
            if existingSlots.contains(where: { $0.work.tabID == tabID }) {
                appState.primarySplitTerminalID = existingSlots.first?.work.tabID
                appState.secondarySplitTerminalID = existingSlots.count > 1 ? existingSlots[1].work.tabID : nil
            } else {
                let previousPrimary = existingSlots.first?.work.tabID
                appState.primarySplitTerminalID = tabID
                if let previousPrimary, previousPrimary != tabID {
                    appState.secondarySplitTerminalID = previousPrimary
                } else if let second = existingSlots.dropFirst().first?.work.tabID, second != tabID {
                    appState.secondarySplitTerminalID = second
                }
            }
        }
        appState.focusTerminal(tabID: tabID, in: workspaceID)
        applyTheme(activeConfig.theme)
        clearTerminalBell(tabID: tabID, syncAfter: false)
        syncUI()
        if let workspace = appState.activeWorkspace {
            mainAreaController.focusActiveTerminal(in: workspace)
        }
    }

    private func pendingRestoreTerminalCount() -> Int {
        appState.allTerminalWorks().filter { $0.session.pendingRestore != nil }.count
    }

    private func activatePendingTerminal(tabID: UUID, resumeAgent: Bool) {
        var focusedWorkspaceID: UUID?
        var focusedLeafID: UUID?
        let now = Date()

        for wsIndex in appState.workspaces.indices {
            guard appState.workspaces[wsIndex].mainPaneRoot.tab(withID: tabID) != nil else { continue }
            focusedWorkspaceID = appState.workspaces[wsIndex].id
            appState.workspaces[wsIndex].updateTerminalSession(tabID: tabID) { session in
                guard let descriptor = session.pendingRestore else { return }
                let command = resumeAgent
                    ? (descriptor.resumeCommand ?? descriptor.agentLaunchFallbackCommand)
                    : nil
                session.pendingRestore = nil
                session.initialCommand = command
                session.lastInteractedAt = now
                if !resumeAgent {
                    session.detectedAgentKind = nil
                    session.detectedResumeSessionID = nil
                }
                focusedLeafID = session.id
            }
            break
        }

        guard let focusedWorkspaceID else { return }
        if appState.stageLayoutMode == .terminal {
            appState.focusTerminal(tabID: tabID, in: focusedWorkspaceID)
        }
        syncUI()
        if let focusedLeafID {
            mainAreaController.requestTerminalFocus(tabID: tabID, leafID: focusedLeafID)
        }
        scheduleProjectSave()
    }

    func restoreAllPendingTerminals() {
        var restoredAny = false
        let now = Date()

        for wsIndex in appState.workspaces.indices {
            let tabIDs = appState.workspaces[wsIndex].terminalTabs().map(\.id)
            for tabID in tabIDs {
                appState.workspaces[wsIndex].updateTerminalSession(tabID: tabID) { session in
                    guard session.persistentReferences.isEmpty else { return }
                    guard let descriptor = session.pendingRestore else { return }
                    let command = descriptor.resumeCommand ?? descriptor.agentLaunchFallbackCommand
                    session.pendingRestore = nil
                    session.initialCommand = command
                    session.lastInteractedAt = now
                    restoredAny = true
                }
            }
        }

        guard restoredAny else { return }
        syncUI()
        if let workspace = appState.activeWorkspace {
            mainAreaController.focusActiveTerminal(in: workspace)
        }
        scheduleProjectSave()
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
        guard !isTerminating, !windowClosePending else { return }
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
        closeTerminals(tabIDs: [tabID], leafID: leafID) { [weak self] in
            self?.finishClosingTerminalLeaf(tabID: tabID, leafID: leafID)
        }
    }

    private func finishClosingTerminalLeaf(tabID: UUID, leafID: UUID) {
        guard let wsIndex = appState.workspaces.firstIndex(where: { $0.mainPaneRoot.tab(withID: tabID) != nil }) else { return }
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
        if session.pendingRestore != nil && session.persistentReferences.isEmpty {
            return true
        }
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
            didChange = context.updateTerminalSessionIfChanged(tabID: tabID) { session in
                if session.title != title {
                    session.title = title
                }
            }
        }
        if didChange {
            scheduleSyncUI()
        }
    }

    private func updateTerminalDirectory(tabID: UUID, url: URL) {
        let normalized = url.standardizedFileURL
        var didChange = false
        updateTabAcrossWorkspaces(tabID: tabID) { context in
            didChange = context.updateTerminalSessionIfChanged(tabID: tabID) { session in
                if session.workingDirectory != normalized {
                    session.workingDirectory = normalized
                }
            }
        }
        if didChange {
            scheduleSyncUI()
        }
    }

    private func markTerminalBell(tabID: UUID) {
        var didChange = false
        updateTabAcrossWorkspaces(tabID: tabID) { context in
            didChange = context.updateTerminalSessionIfChanged(tabID: tabID) { session in
                if session.activity != .bell {
                    session.activity = .bell
                }
            }
        }
        if didChange {
            scheduleSyncUI()
        }
    }

    private func clearTerminalBell(tabID: UUID, syncAfter: Bool = true) {
        var didChange = false
        updateTabAcrossWorkspaces(tabID: tabID) { context in
            didChange = context.updateTerminalSessionIfChanged(tabID: tabID) { session in
                if session.activity == .bell {
                    session.activity = .idle
                }
            }
        }
        if didChange && syncAfter {
            scheduleSyncUI()
        }
    }

    private func updateTerminalActivity(tabID: UUID, activity: TerminalActivityState) {
        var didChange = false
        updateTabAcrossWorkspaces(tabID: tabID) { context in
            didChange = context.updateTerminalSessionIfChanged(tabID: tabID) { session in
                if session.activity != .bell, session.activity != activity {
                    session.activity = activity
                }
            }
        }
        if didChange {
            scheduleSyncUI()
        }
    }

    private func updateTerminalCommandFinished(tabID: UUID, exitCode: Int?, durationNanos: UInt64) {
        var didChange = false
        updateTabAcrossWorkspaces(tabID: tabID) { context in
            didChange = context.updateTerminalSessionIfChanged(tabID: tabID) { session in
                session.lastExitCode = exitCode
                session.lastCommandDurationNanos = durationNanos
                if session.activity != .bell {
                    session.activity = .idle
                }
            }
        }
        if didChange {
            scheduleSyncUI()
        }
    }

    private func scheduleSyncUI() {
        guard pendingCoalescedSyncWorkItem == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingCoalescedSyncWorkItem = nil
            self.syncUI()
        }
        pendingCoalescedSyncWorkItem = work
        DispatchQueue.main.async(execute: work)
    }

    private func syncRadarUI() {
        shellToolbar.updateRadarCounts(
            live: radarSnapshot.liveWorkingCount,
            attention: radarSnapshot.attentionCount,
            external: radarSnapshot.liveExternalCount
        )
        leftController.updateRadarSnapshot(radarSnapshot, workspaces: appState.workspaces)
    }

    private func syncUI(scheduleSave: Bool = true) {
        guard !updatePrepared else { return }
        pendingCoalescedSyncWorkItem?.cancel()
        pendingCoalescedSyncWorkItem = nil
        let activeWorkspace = appState.activeWorkspace
        window?.title = activeWorkspace.map { "Hammertime — \($0.name)" } ?? "Hammertime"

        leftItem.isCollapsed = !appState.isSidebarVisible

        let isProjectTreeActive: Bool = {
            guard let activeTab = activeWorkspace?.activeTab, case .projectTree = activeTab.kind else {
                return false
            }
            return true
        }()
        let attentionCount = appState.attentionTerminalCount()
        toolRail.update(
            isSidebarVisible: appState.isSidebarVisible,
            visibleSections: appState.visibleSections,
            focusedSection: appState.focusedSection,
            isProjectTreeActive: isProjectTreeActive,
            agents: activeConfig.agents,
            attentionCount: attentionCount
        )

        let pendingRestoreCount = pendingRestoreTerminalCount()
        shellToolbar.update(
            projectName: currentProject.name,
            activeWorkspaceName: activeWorkspace?.name,
            stageMode: appState.stageLayoutMode,
            attentionCount: attentionCount,
            isGitLogOpen: mainHostController.dockMode != .collapsed,
            isStageOpen: mainHostController.isRightStageOpen,
            showsStageButton: true,
            radarLiveCount: radarSnapshot.liveWorkingCount,
            radarAttentionCount: radarSnapshot.attentionCount,
            radarExternalCount: radarSnapshot.liveExternalCount,
            pendingRestoreCount: pendingRestoreCount
        )
        let activeGitStatus = activeWorkspace.flatMap { gitStatuses[$0.id] }
        rightStageController.updateContext(
            workspaceID: activeWorkspace?.id,
            workspaceRootURL: activeWorkspace?.rootURL,
            config: activeConfig
        )
        rightStageController.updateProjectTreeState(
            rootURL: activeWorkspace?.rootURL,
            gitStatus: activeGitStatus,
            agentTouchedURLs: activeWorkspace?.agentTracker.agentTouchedURLs ?? [],
            workspaceName: activeWorkspace?.name
        )

        let activeBranches = activeWorkspace.flatMap { gitBranches[$0.id] } ?? []
        let activeStashes = activeWorkspace.flatMap { gitStashes[$0.id] } ?? []
        let isGitRemoteBusy = activeWorkspace.map { busyGitRemoteWorkspaces.contains($0.id) } ?? false
        let agentControlEnabled = isAgentControlEnabled
        leftController.update(
            appState: appState,
            projects: listProjectsCached(),
            activeProjectID: currentProject.id,
            activeProjectName: currentProject.name,
            gitStatus: activeGitStatus,
            gitStatuses: gitStatuses,
            branches: activeBranches,
            stashes: activeStashes,
            isGitRemoteBusy: isGitRemoteBusy,
            showAgentStatus: agentControlEnabled,
            agents: activeConfig.agents,
            radarSnapshot: radarSnapshot
        )

        stageDeckController.update(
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
        gitLogController.setWorkspaceRoot(activeWorkspace?.rootURL, gitStatus: activeGitStatus)
        refreshWorktreeOverlays()

        if scheduleSave {
            scheduleProjectSave()
        }
    }

    // MARK: - Bifrost Split-Flap ("Табло вылета · МОЛОТИЛКА")

    private func triggerMolotilkaSplitFlap() {
        shellToolbar.playMolotilkaSplitFlap()
        mainAreaController.playMolotilkaEmptyState()
    }

    // MARK: - Worktree Orchestrator Actions

    func promptNewWorktreeTerminal(
        workspaceID: UUID? = nil,
        baseRef: String? = nil
    ) {
        guard let targetWSID = workspaceID ?? appState.activeWorkspaceID ?? appState.workspaces.first?.id,
              let workspace = appState.workspaces.first(where: { $0.id == targetWSID }) else {
            return
        }

        let terminalDirectory: URL = {
            if let pair = mainAreaController.activeTerminalTabAndLeaf(in: workspace),
               let liveDir = mainAreaController.workingDirectory(forTab: pair.tabID, leafID: pair.leafID) {
                return liveDir
            }
            if let activeTab = workspace.activeTab,
               case .terminal(let session) = activeTab.kind {
                return session.workingDirectory
            }
            return workspace.rootURL
        }()

        let service = worktreeService
        let fallbackRepoURL = workspace.rootURL
        Task { [weak self] in
            let repoURL = await service.resolveMainRepositoryRoot(for: terminalDirectory) ?? fallbackRepoURL
            let uniqueBranch = await service.uniqueBranchName(base: "wt/task", in: repoURL)
            let defaultDir = repoURL
                .appendingPathComponent(GitWorktreeService.defaultRepoLocalDirectoryName, isDirectory: true)
                .standardizedFileURL
            let defaultTarget = (try? service.resolveRepoLocalWorktreePath(repoURL: repoURL, branch: uniqueBranch))
                ?? defaultDir.appendingPathComponent("wt-task", isDirectory: true).standardizedFileURL

            await MainActor.run {
                guard let self else { return }
                let sheet = WorktreePromptSheetController(
                    mode: .create(baseRef: baseRef),
                    repositoryRoot: repoURL,
                    defaultBranch: uniqueBranch,
                    defaultWorktreeDirectory: defaultDir,
                    defaultTargetPath: defaultTarget
                )
                guard let req = sheet.runModal(relativeTo: self.window) else { return }

                self.appState.selectWorkspace(id: targetWSID)
                self.appState.setWorkspaceCollapsed(targetWSID, collapsed: false)

                guard !self.updatePrepared else { return }
                self.gitMutationCount += 1
                Task { [weak self] in
                    defer { self?.gitMutationCount -= 1 }
                    do {
                        let targetURL = try service.resolveCustomWorktreePath(req.rawWorktreePath, relativeTo: repoURL)
                        let metadata = try await service.createWorktree(
                            in: repoURL,
                            branch: req.branch,
                            baseRef: baseRef,
                            targetPath: targetURL
                        )
                        await MainActor.run {
                            guard let self,
                                  let ws = self.appState.workspaces.first(where: { $0.id == targetWSID }) else { return }
                            self.spawnTerminalSession(
                                in: ws,
                                workingDirectory: metadata.worktreePath,
                                preset: nil,
                                manualTitle: nil,
                                isolationMode: .worktree(metadata)
                            )
                            self.refreshGitState(for: ws.id)
                            self.gitLogController.notifyGitRepositoryChanged(for: repoURL)
                        }
                    } catch {
                        await MainActor.run {
                            self?.showGitErrorAlert(title: "Failed to Create Worktree", message: error.localizedDescription)
                        }
                    }
                }
            }
        }
    }

    private func spawnTerminalSession(
        in workspace: WorkspaceContext,
        workingDirectory: URL,
        preset: AgentPreset?,
        manualTitle: String?,
        isolationMode: TerminalIsolationMode
    ) {
        let sessionID = UUID()
        let title: String
        let foreground: String?
        let initialCommand: String?
        let activity: TerminalActivityState

        if let preset {
            initialCommand = PluginActionService.agentLaunchCommand(for: preset)
            title = preset.name
            foreground = preset.name
            activity = .running
        } else {
            initialCommand = nil
            title = "zsh"
            foreground = "zsh"
            activity = .idle
        }

        let session = TerminalSession(
            id: sessionID,
            title: title,
            manualTitle: manualTitle,
            workingDirectory: workingDirectory,
            foregroundProcess: foreground,
            activity: activity,
            initialCommand: initialCommand,
            isolationMode: isolationMode,
            detectedAgentKind: preset.flatMap { ClaudeHooksConfig.isClaudePreset(id: $0.id, command: $0.command) ? .claude : nil }
        )
        var createdTabID: UUID?
        appState.updateWorkspace(id: workspace.id) { context in
            createdTabID = context.openTerminal(session).id
        }
        syncUI()
        if let createdTabID {
            mainAreaController.requestTerminalFocus(tabID: createdTabID, leafID: session.id)
        }
    }

    private func promoteTerminalToWorktree(workspaceID: UUID, tabID: UUID) {
        guard let workspace = appState.workspaces.first(where: { $0.id == workspaceID }),
              let work = appState.allTerminalWorks().first(where: { $0.workspaceID == workspaceID && $0.tabID == tabID }),
              !work.session.isolationMode.isWorktree else {
            return
        }

        let terminalDirectory = mainAreaController.activeWorkingDirectory(forTab: tabID) ?? work.session.workingDirectory
        let suggested = WorktreeSlugGenerator.suggestedBranchName(
            fromTitle: work.session.manualTitle ?? work.session.agentState.currentTask ?? work.session.title
        )
        let service = worktreeService
        let fallbackRepoURL = workspace.rootURL

        Task { [weak self] in
            let repoURL = await service.resolveMainRepositoryRoot(for: terminalDirectory) ?? fallbackRepoURL
            let uniqueBranch = await service.uniqueBranchName(base: suggested, in: repoURL)
            let defaultDir = repoURL
                .appendingPathComponent(GitWorktreeService.defaultRepoLocalDirectoryName, isDirectory: true)
                .standardizedFileURL
            let defaultTarget = (try? service.resolveRepoLocalWorktreePath(repoURL: repoURL, branch: uniqueBranch))
                ?? defaultDir.appendingPathComponent("wt-task", isDirectory: true).standardizedFileURL

            await MainActor.run {
                guard let self else { return }
                let sheet = WorktreePromptSheetController(
                    mode: .promote(terminalDirectory: terminalDirectory),
                    repositoryRoot: repoURL,
                    defaultBranch: uniqueBranch,
                    defaultWorktreeDirectory: defaultDir,
                    defaultTargetPath: defaultTarget
                )
                guard let req = sheet.runModal(relativeTo: self.window) else { return }

                guard !self.updatePrepared else { return }
                self.gitMutationCount += 1
                Task { [weak self] in
                    defer { self?.gitMutationCount -= 1 }
                    do {
                        let targetURL = try service.resolveCustomWorktreePath(req.rawWorktreePath, relativeTo: repoURL)
                        let result = try await service.promoteLocalToWorktree(
                            in: repoURL,
                            branch: req.branch,
                            targetPath: targetURL
                        )
                        await MainActor.run {
                            guard let self,
                                  let ws = self.appState.workspaces.first(where: { $0.id == workspaceID }) else { return }
                            let newSession = TerminalSession(
                                title: work.session.title,
                                manualTitle: work.session.manualTitle ?? work.session.agentState.currentTask,
                                workingDirectory: result.metadata.worktreePath,
                                foregroundProcess: work.session.foregroundProcess,
                                activity: .idle,
                                isolationMode: .worktree(result.metadata)
                            )
                            var newTabID: UUID?
                            self.appState.updateWorkspace(id: ws.id) { ctx in
                                newTabID = ctx.openTerminal(newSession).id
                            }
                            self.syncUI()
                            if let newTabID {
                                self.mainAreaController.requestTerminalFocus(tabID: newTabID, leafID: newSession.id)
                            }
                            self.refreshGitState(for: ws.id)
                            self.gitLogController.notifyGitRepositoryChanged(for: repoURL)
                        }
                    } catch {
                        await MainActor.run {
                            self?.showGitErrorAlert(title: "Не удалось перенести в Worktree", message: error.localizedDescription)
                        }
                    }
                }
            }
        }
    }

    private func mergeTerminalWorktree(workspaceID: UUID, tabID: UUID) {
        guard let work = appState.allTerminalWorks().first(where: { $0.workspaceID == workspaceID && $0.tabID == tabID }),
              let metadata = work.session.isolationMode.worktreeMetadata else {
            return
        }

        let service = worktreeService
        Task { [weak self] in
            let wtStatus = try? await service.gitService.status(in: metadata.worktreePath)
            let dirtyCount = wtStatus?.totalChangesCount ?? 0
            await MainActor.run {
                guard let self else { return }
                let defaultMsg = "feat: \(work.session.manualTitle ?? metadata.branch)"
                let sheet = WorktreeMergeSheetController(
                    metadata: metadata,
                    defaultCommitMessage: defaultMsg,
                    dirtyFileCount: dirtyCount
                )
                guard let req = sheet.runModal(relativeTo: self.window) else { return }
                guard !self.updatePrepared else { return }
                self.gitMutationCount += 1
                Task { [weak self] in
                    defer { self?.gitMutationCount -= 1 }
                    do {
                        let result = try await service.squashAndMergeWorktree(
                            metadata: metadata,
                            commitMessage: req.commitMessage,
                            commitDirtyWorktreeFirst: req.commitDirtyWorktreeFirst,
                            deleteBranchAfterMerge: req.deleteBranchAfterMerge
                        )
                        await MainActor.run {
                            guard let self else { return }
                            self.closeTerminals(tabIDs: [tabID]) { [weak self] in
                                guard let self else { return }
                                self.appState.updateWorkspace(id: workspaceID) { ctx in
                                    ctx.closeTab(id: tabID, inGroup: work.groupID)
                                }
                                self.syncUI()
                                self.refreshGitState(for: workspaceID)
                                self.gitLogController.notifyGitRepositoryChanged(for: metadata.mainRepositoryURL)
                                self.showAlert(
                                    title: "Squash & Merge Completed",
                                    message: "Committed \(String(result.commitHash.prefix(7))) into \(result.targetBranch) and removed worktree."
                                )
                            }
                        }
                    } catch {
                        await MainActor.run {
                            self?.showGitErrorAlert(title: "Squash & Merge Halted", message: error.localizedDescription)
                        }
                    }
                }
            }
        }
    }

    private func refreshWorktreeOverlays(force: Bool = false) {
        guard let activeRoot = appState.activeWorkspace?.rootURL,
              let activeWSID = appState.activeWorkspaceID,
              let activeStatus = gitStatuses[activeWSID] else {
            if lastWorktreeOverlayKey != nil {
                lastWorktreeOverlayKey = nil
                worktreeOverlayTask?.cancel()
                gitLogController.updateOverlays([], branchAnnotations: [:])
            }
            return
        }
        let works = appState.allTerminalWorks()
        let worktreeSig = works.compactMap { work -> String? in
            guard case .worktree(let meta) = work.session.isolationMode else { return nil }
            return "\(work.tabID.uuidString)|\(meta.branch)|\(meta.worktreePath.path)|\(work.session.activity.rawValue)|\(work.session.agentState.status.rawValue)"
        }
        let key = WorktreeOverlayKey(
            activeRootPath: activeRoot.standardizedFileURL.path,
            gitHead: activeStatus.branch.head,
            worktreeSignature: worktreeSig
        )
        if !force, key == lastWorktreeOverlayKey {
            return
        }
        lastWorktreeOverlayKey = key
        let service = worktreeService
        worktreeOverlayTask?.cancel()
        worktreeOverlayTask = Task { [weak self] in
            let bundle = await WorktreeOverlayBridge.buildOverlays(
                for: activeRoot,
                works: works,
                worktreeService: service
            )
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self,
                      self.appState.activeWorkspace?.rootURL.standardizedFileURL == activeRoot.standardizedFileURL else { return }
                self.gitLogController.updateOverlays(bundle.overlayNodes, branchAnnotations: bundle.branchAnnotations)
            }
        }
    }

    private func openTerminalInSplitMode(workspaceID: UUID, tabID: UUID) {
        let all = appState.allTerminalWorks()
        let activeTerminalID: UUID? = {
            guard let ws = appState.activeWorkspace else { return nil }
            if let activeTab = ws.activeTab, case .terminal = activeTab.kind {
                return activeTab.id
            }
            return ws.preferredTerminalTabID()
        }()

        if let activeTerminalID, activeTerminalID != tabID, all.contains(where: { $0.tabID == activeTerminalID }) {
            appState.primarySplitTerminalID = activeTerminalID
            appState.secondarySplitTerminalID = tabID
        } else if let other = all.first(where: { $0.tabID != tabID && $0.workspaceID == workspaceID })
            ?? all.first(where: { $0.tabID != tabID }) {
            appState.primarySplitTerminalID = tabID
            appState.secondarySplitTerminalID = other.tabID
        } else {
            appState.primarySplitTerminalID = tabID
            appState.secondarySplitTerminalID = nil
        }

        appState.stageLayoutMode = .split
        appState.focusTerminal(tabID: tabID, in: workspaceID)
        clearTerminalBell(tabID: tabID, syncAfter: false)
        syncUI()
        if let workspace = appState.activeWorkspace {
            mainAreaController.focusActiveTerminal(in: workspace)
        }
    }

    func toggleGitLogDock() {
        mainHostController.toggleGitLogDock()
    }

    func toggleRightStagePanel() {
        mainHostController.toggleRightStage()
        rightStageController.setWideState(mainHostController.isRightStageWideMode)
    }

    func openActiveOrFirstDiff() {
        guard let workspace = appState.activeWorkspace,
              let wsID = appState.activeWorkspaceID else {
            NSSound.beep()
            return
        }

        if let activeTab = workspace.activeTab {
            switch activeTab.kind {
            case .diff:
                if let activeGroup = workspace.activeGroup {
                    let fallbackInGroup = activeGroup.tabs.first(where: {
                        if case .terminal = $0.kind { return true }
                        return false
                    }) ?? activeGroup.tabs.first(where: {
                        if case .diff = $0.kind { return false }
                        return true
                    })
                    if let targetTab = fallbackInGroup {
                        appState.updateActiveWorkspace { context in
                            _ = context.selectTab(id: targetTab.id, inGroup: activeGroup.id)
                        }
                        syncUI()
                        if case .terminal = targetTab.kind, let refreshed = appState.activeWorkspace {
                            mainAreaController.focusActiveTerminal(in: refreshed)
                        }
                        return
                    }
                }
                if let terminalTabID = workspace.preferredTerminalTabID() {
                    appState.focusTerminal(tabID: terminalTabID, in: wsID)
                    syncUI()
                    if let refreshed = appState.activeWorkspace {
                        mainAreaController.focusActiveTerminal(in: refreshed)
                    }
                    return
                }
                loadDiff(for: activeTab, in: wsID)
                return

            case .file:
                if let fileURL = activeTab.fileURL {
                    let staged = preferredStagedFlag(for: fileURL, in: workspace, workspaceID: wsID)
                    openDiffInMainTab(fileURL: fileURL, staged: staged, workspaceID: wsID)
                    return
                }

            case .terminal, .projectTree:
                break
            }
        }

        if let activeGroup = workspace.activeGroup,
           let existingDiff = activeGroup.tabs.first(where: {
               if case .diff = $0.kind { return true }
               return false
           }) {
            appState.stageLayoutMode = .terminal
            appState.updateActiveWorkspace { context in
                _ = context.selectTab(id: existingDiff.id, inGroup: activeGroup.id)
            }
            syncUI()
            loadDiff(for: existingDiff, in: wsID)
            return
        }

        if let status = gitStatuses[wsID] {
            if let entry = status.unstagedEntries.first {
                let url = workspace.rootURL.appendingPathComponent(entry.path)
                openDiffInMainTab(fileURL: url, staged: false, workspaceID: wsID)
                return
            }
            if let entry = status.stagedEntries.first {
                let url = workspace.rootURL.appendingPathComponent(entry.path)
                openDiffInMainTab(fileURL: url, staged: true, workspaceID: wsID)
                return
            }
        }

        for group in workspace.mainPaneRoot.allTabGroups {
            if let existingDiff = group.tabs.first(where: {
                if case .diff = $0.kind { return true }
                return false
            }) {
                appState.stageLayoutMode = .terminal
                appState.updateActiveWorkspace { context in
                    _ = context.selectTab(id: existingDiff.id, inGroup: group.id)
                }
                syncUI()
                loadDiff(for: existingDiff, in: wsID)
                return
            }
        }

        NSSound.beep()
    }

    func openActiveInRightStage() {
        guard let workspace = appState.activeWorkspace,
              let wsID = appState.activeWorkspaceID else {
            mainHostController.setRightStageVisible(true)
            rightStageController.setWideState(mainHostController.isRightStageWideMode)
            syncUI()
            return
        }

        if let activeTab = workspace.activeTab {
            switch activeTab.kind {
            case .diff(let staged):
                if let fileURL = activeTab.fileURL {
                    openDiffInRightStage(fileURL: fileURL, staged: staged)
                    return
                }
            case .file:
                if let fileURL = activeTab.fileURL {
                    if let relPath = relativePath(for: fileURL, rootURL: workspace.rootURL),
                       let entry = gitStatuses[wsID]?.entries.first(where: { $0.path == relPath }) {
                        let staged = entry.isStaged && !entry.isUnstaged && !entry.isUntracked
                        openDiffInRightStage(fileURL: fileURL, staged: staged)
                    } else {
                        openFileInRightStage(fileURL: fileURL)
                    }
                    return
                }
            case .projectTree:
                openProjectTreeInRightStage()
                return
            case .terminal:
                break
            }
        }

        if let status = gitStatuses[wsID] {
            if let entry = status.unstagedEntries.first {
                openDiffInRightStage(fileURL: workspace.rootURL.appendingPathComponent(entry.path), staged: false)
                return
            }
            if let entry = status.stagedEntries.first {
                openDiffInRightStage(fileURL: workspace.rootURL.appendingPathComponent(entry.path), staged: true)
                return
            }
        }

        mainHostController.setRightStageVisible(true)
        rightStageController.setWideState(mainHostController.isRightStageWideMode)
        syncUI()
    }

    func openDiffInRightStage(fileURL: URL, staged: Bool) {
        guard let workspace = appState.activeWorkspace,
              let wsID = appState.activeWorkspaceID else { return }
        guard let relPath = relativePath(for: fileURL, rootURL: workspace.rootURL) else {
            openFileInRightStage(fileURL: fileURL)
            return
        }

        let isUntracked = !staged && (gitStatuses[wsID]?.entries.first { $0.path == relPath }?.isUntracked ?? false)
        let service = gitService
        let rootURL = workspace.rootURL
        let terminals = workspace.terminalTabs().map { DiffTerminalTarget(tabID: $0.id, title: $0.title) }
        let preferredTerminal = workspace.preferredTerminalTabID()
        let title = staged ? "\(fileURL.lastPathComponent) (Staged)" : fileURL.lastPathComponent

        stageDiffLoadGeneration &+= 1
        let generation = stageDiffLoadGeneration

        mainHostController.setRightStageVisible(true)
        rightStageController.setWideState(mainHostController.isRightStageWideMode)

        Task { [weak self] in
            let parsed: GitFileDiff?
            do {
                let rawDiff: String
                if isUntracked {
                    rawDiff = try await service.untrackedDiff(in: rootURL, path: relPath)
                } else {
                    rawDiff = try await service.diff(in: rootURL, path: relPath, staged: staged)
                }
                parsed = GitDiffParser.parseSingle(rawDiff)
            } catch {
                parsed = nil
            }
            await MainActor.run {
                guard let self,
                      self.stageDiffLoadGeneration == generation,
                      self.appState.activeWorkspaceID == wsID else {
                    return
                }
                self.rightStageController.showDiff(
                    workspaceRootURL: rootURL,
                    fileURL: fileURL,
                    title: title,
                    diff: parsed,
                    staged: staged,
                    isUntracked: isUntracked,
                    isReadOnly: true,
                    availableTerminals: terminals,
                    preferredTerminalTabID: preferredTerminal
                )
                self.mainHostController.setRightStageVisible(true)
                self.rightStageController.setWideState(self.mainHostController.isRightStageWideMode)
                self.syncUI()
            }
        }
    }

    func openFileInRightStage(fileURL: URL) {
        let wsID = appState.activeWorkspaceID
        let wsRoot = appState.activeWorkspace?.rootURL
        rightStageController.openTarget(
            .localFile(fileURL),
            requestedTab: .auto,
            workspaceID: wsID,
            workspaceRootURL: wsRoot
        )
        mainHostController.setRightStageVisible(true)
        rightStageController.setWideState(mainHostController.isRightStageWideMode)
        syncUI()
    }

    func openProjectTreeInRightStage() {
        guard let workspace = appState.activeWorkspace else { return }
        let wsID = workspace.id
        rightStageController.showProjectTree(
            workspaceID: wsID,
            rootURL: workspace.rootURL,
            gitStatus: gitStatuses[wsID],
            agentTouchedURLs: workspace.agentTracker.agentTouchedURLs,
            workspaceName: workspace.name
        )
        mainHostController.setRightStageVisible(true)
        rightStageController.setWideState(mainHostController.isRightStageWideMode)
        syncUI()
    }

    func handleStageDrop(_ item: StageDropItem) {
        switch item {
        case .gitDiff(let fileURL, let staged):
            openDiffInRightStage(fileURL: fileURL, staged: staged)

        case .gitCommitFile(let commitHash, let path, let parentHash):
            openCommitFileDiffInRightStage(commitHash: commitHash, path: path, parentHash: parentHash)

        case .mainTab(let tabID, let sourceGroupID):
            guard let workspace = appState.activeWorkspace,
                  let tab = workspace.mainPaneRoot.tab(withID: tabID) else {
                NSSound.beep()
                return
            }
            switch tab.kind {
            case .diff(let staged):
                if let fileURL = tab.fileURL {
                    openDiffInRightStage(fileURL: fileURL, staged: staged)
                }
            case .file:
                if let fileURL = tab.fileURL {
                    openFileInRightStage(fileURL: fileURL)
                }
            case .terminal:
                appState.stageLayoutMode = .terminal
                appState.updateActiveWorkspace { context in
                    _ = context.splitTabIntoNewGroup(tabID: tabID, fromGroup: sourceGroupID, axis: .vertical)
                }
                syncUI()
            case .projectTree:
                openProjectTreeInRightStage()
            }

        case .stageTarget(let target):
            switch target {
            case .localFile(let url):
                openFileInRightStage(fileURL: url)
            case .webURL:
                let wsID = appState.activeWorkspaceID
                let wsRoot = appState.activeWorkspace?.rootURL
                rightStageController.openTarget(
                    target,
                    requestedTab: .preview,
                    workspaceID: wsID,
                    workspaceRootURL: wsRoot
                )
                mainHostController.setRightStageVisible(true)
                rightStageController.setWideState(mainHostController.isRightStageWideMode)
                syncUI()
            }
        }
    }

    private func openCommitFileDiffInRightStage(commitHash: String, path: String, parentHash: String?) {
        guard let workspace = appState.activeWorkspace,
              let wsID = appState.activeWorkspaceID else { return }
        let rootURL = workspace.rootURL
        let fileURL = rootURL.appendingPathComponent(path).standardizedFileURL
        let title = "\(fileURL.lastPathComponent) @ \(String(commitHash.prefix(7)))"
        let service = gitService
        let terminals = workspace.terminalTabs().map { DiffTerminalTarget(tabID: $0.id, title: $0.title) }
        let preferredTerminal = workspace.preferredTerminalTabID()

        stageDiffLoadGeneration &+= 1
        let generation = stageDiffLoadGeneration

        mainHostController.setRightStageVisible(true)
        rightStageController.setWideState(mainHostController.isRightStageWideMode)

        Task { [weak self] in
            let parsed: GitFileDiff?
            do {
                let raw = try await service.readCommitFileDiff(
                    in: rootURL,
                    hash: commitHash,
                    path: path,
                    parentHash: parentHash
                )
                parsed = GitDiffParser.parseSingle(raw)
            } catch {
                parsed = nil
            }
            await MainActor.run {
                guard let self,
                      self.stageDiffLoadGeneration == generation,
                      self.appState.activeWorkspaceID == wsID else { return }
                self.rightStageController.showDiff(
                    workspaceRootURL: rootURL,
                    fileURL: fileURL,
                    title: title,
                    diff: parsed,
                    staged: false,
                    isUntracked: false,
                    isReadOnly: true,
                    availableTerminals: terminals,
                    preferredTerminalTabID: preferredTerminal
                )
                self.mainHostController.setRightStageVisible(true)
                self.rightStageController.setWideState(self.mainHostController.isRightStageWideMode)
                self.syncUI()
            }
        }
    }

    private func preferredStagedFlag(for fileURL: URL, in workspace: WorkspaceContext, workspaceID: UUID) -> Bool {
        guard let relPath = relativePath(for: fileURL, rootURL: workspace.rootURL),
              let entry = gitStatuses[workspaceID]?.entries.first(where: { $0.path == relPath }) else {
            return false
        }
        return entry.isStaged && !entry.isUnstaged && !entry.isUntracked
    }

    private func openDiffInMainTab(fileURL: URL, staged: Bool, workspaceID: UUID) {
        appState.stageLayoutMode = .terminal
        var createdTab: MainTabItem?
        appState.updateActiveWorkspace { context in
            createdTab = context.openDiff(fileURL, staged: staged)
        }
        syncUI()
        if let createdTab {
            loadDiff(for: createdTab, in: workspaceID)
        }
    }

    func handleControlOpenStage(
        target: StageTarget,
        tab: StageTabKind,
        sessionID: UUID?
    ) -> ControlResponse {
        if let sessionID, let location = terminalLocation(forSessionID: sessionID) {
            appState.selectWorkspace(id: location.workspaceID)
        }
        let wsID = appState.activeWorkspaceID
        let wsRoot = appState.activeWorkspace?.rootURL
        rightStageController.openTarget(
            target,
            requestedTab: tab,
            workspaceID: wsID,
            workspaceRootURL: wsRoot
        )
        mainHostController.setRightStageVisible(true)
        syncUI()
        window?.makeKeyAndOrderFront(nil)
        return .success
    }

    private func sendStageContextToActiveAgent(_ text: String) {
        guard !text.isEmpty else { return }
        if let workspace = appState.activeWorkspace,
           let tabID = workspace.preferredTerminalTabID() {
            _ = pasteTextToTerminal(text, tabID: tabID, in: workspace.id)
            return
        }
        if let anyWork = appState.allTerminalWorks().first {
            _ = pasteTextToTerminal(text, tabID: anyWork.tabID, in: anyWork.workspaceID)
            return
        }
        showAlert(
            title: "No Open Terminal",
            message: "Open a terminal or agent session first to receive Stage context."
        )
    }

    private func showGitErrorAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Open Git Console")
        alert.hideAppIcon()
        if let window {
            alert.beginSheetModal(for: window) { [weak self] response in
                if response == .alertSecondButtonReturn {
                    self?.onOpenGitConsole?()
                }
            }
        } else {
            let response = alert.runModal()
            if response == .alertSecondButtonReturn {
                onOpenGitConsole?()
            }
        }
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
private final class HammertimeSplitViewController: NSSplitViewController {
    var onSidebarWidthChanged: ((Double) -> Void)?

    override func loadView() {
        let customSplit = HTSplitView()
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
private final class RootContainerViewController: NSViewController, HTThemeRefreshable {
    var onDropURLs: (([URL]) -> Void)?
    var onFirstAppear: (() -> Void)?

    private let toolbar: MainShellToolbarView
    private let toolRail: ToolRailView
    private let splitViewController: NSSplitViewController
    private var hasAppeared = false

    init(toolbar: MainShellToolbarView, toolRail: ToolRailView, splitViewController: NSSplitViewController) {
        self.toolbar = toolbar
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
        dropView.wantsLayer = true
        dropView.onDropURLs = { [weak self] urls in
            self?.onDropURLs?(urls)
        }
        view = dropView
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        addChild(splitViewController)

        let splitView = splitViewController.view
        toolbar.translatesAutoresizingMaskIntoConstraints = false
        toolRail.translatesAutoresizingMaskIntoConstraints = false
        splitView.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(toolbar)
        view.addSubview(toolRail)
        view.addSubview(splitView)

        NSLayoutConstraint.activate([
            toolbar.topAnchor.constraint(equalTo: view.topAnchor),
            toolbar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            toolbar.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            toolRail.topAnchor.constraint(equalTo: toolbar.bottomAnchor),
            toolRail.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            toolRail.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            splitView.topAnchor.constraint(equalTo: toolbar.bottomAnchor),
            splitView.leadingAnchor.constraint(equalTo: toolRail.trailingAnchor),
            splitView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -6),
            splitView.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -2),
        ])
        refreshTheme()
    }

    func refreshTheme() {
        view.layer?.backgroundColor = HTColors.canvasFrame.resolvedCGColor(in: view)
        toolbar.refreshTheme()
        toolRail.refreshTheme()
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
