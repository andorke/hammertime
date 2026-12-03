import AppKit
import GhosttyTerminal
import HammertimeCore

/// GUI lifetime and terminal lifetime meet here; all registry/backend I/O stays in Core actors.
@MainActor
final class PersistentTerminalController {
    static let shared = PersistentTerminalController()

    let instanceID = UUID()
    let processIdentity = TerminalProcessIdentity.read(pid: getpid())
    let store: PersistentTerminalStore
    private let runtimes: PersistentTerminalRuntimeStore
    private var installation: Task<PersistentTerminalRuntime, Error>?
    private var services: [String: PersistentTerminalService] = [:]
    private var openingLeaves: [UUID: UUID] = [:]
    private var closingTabs: Set<UUID> = []
    private var closingLeaves: Set<UUID> = []
    private var closingAll = false
    private var updatePrepared = false

    init(baseDirectory: URL = HammertimeAppDelegate.storageBaseDirectory, runtime: PersistentTerminalRuntime? = nil) {
        store = PersistentTerminalStore(baseDirectory: baseDirectory)
        runtimes = PersistentTerminalRuntimeStore(baseDirectory: baseDirectory)
        if let runtime { installation = Task { runtime } }
    }

    var owner: PersistentTerminalOwner {
        get throws {
            guard let processIdentity else { throw PersistentTerminalError.unavailable("Не удалось определить экземпляр приложения.") }
            return PersistentTerminalOwner(instanceID: instanceID, process: processIdentity,
                        bundleID: Bundle.main.bundleIdentifier ?? "dev.hammertime.unbundled")
        }
    }

    func openLeaf(leafID: UUID, sessionID: UUID, tabID: UUID, workspaceID: UUID,
                  directory: URL, initialCommand: String?, environment: [String: String],
                  reference: PersistentTerminalReference?,
                  replaceMissing: Bool = false,
                  agentKind: RadarAgentKind? = nil,
                  didReserve: (PersistentTerminalReference) -> Void) async throws -> (PersistentTerminalReference, PersistentTerminalAttachment) {
        try Task.checkCancellation()
        guard !updatePrepared, !closingAll, !closingTabs.contains(tabID), !closingLeaves.contains(leafID), openingLeaves[leafID] == nil else {
            throw PersistentTerminalError.unavailable("Изменяется состояние терминала. Повторите подключение.")
        }
        openingLeaves[leafID] = tabID
        defer { openingLeaves.removeValue(forKey: leafID) }
        try await checkPeerWriters()
        let service: PersistentTerminalService
        let selected: PersistentTerminalReference
        if let reference, !replaceMissing {
            selected = reference
            service = try await self.service(for: reference)
        } else {
            if let reference {
                guard await availability(reference) == .missing else {
                    throw PersistentTerminalError.unavailable("Состояние прежнего терминала изменилось. Повторите подключение.")
                }
            }
            let runtime = try await installRuntime()
            try Task.checkCancellation()
            guard !closingAll, !closingTabs.contains(tabID), !closingLeaves.contains(leafID) else { throw CancellationError() }
            service = self.service(for: runtime)
            selected = try await service.referenceForNewLeaf(leafID)
            // Save identity before starting the payload; failed creation is never
            // silently converted into a second start during the next UI update.
            didReserve(selected)
            var env = environment
            let socketPath = env["HAMMERTIME_SOCKET"]
            if socketPath != nil {
                env["HAMMERTIME_SESSION_ID"] = leafID.uuidString
                env["HAMMERTIME_ROUTE_ID"] = selected.generationID.uuidString
                env["HAMMERTIME_NAMESPACE_ID"] = selected.namespaceID.uuidString
                env["HAMMERTIME_STORE_PATH"] = store.directory.deletingLastPathComponent().path
            }
            var initialCommand = initialCommand
            if agentKind == .claude, socketPath != nil, let rawCommand = initialCommand {
                let store = store
                let bundledHelper = HammertimeAppDelegate.resolveHammerCLIPath()
                initialCommand = try await Task.detached {
                    if let bundledHelper, ClaudeHooksInstaller.isInstalled(expectedExecutablePath: bundledHelper) { return rawCommand }
                    let settings = try store.writeClaudeHookSettings(for: selected, helperURL: runtime.helperURL)
                    return ClaudeHooksConfig.commandWithSettings(rawCommand, settingsFilePath: settings.path)
                }.value
            }
            let command: [String]
            if let initialCommand, !initialCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                command = ["/bin/zsh", "-ilc", initialCommand + "; exec /bin/zsh -il"]
            } else {
                let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
                command = [shell, "-il"]
            }
            if URL(fileURLWithPath: command[0]).lastPathComponent == "zsh" {
                // Reuse the bundled Ghostty bootstrap, including the user's ZDOTDIR.
                if let original = env["ZDOTDIR"] ?? ProcessInfo.processInfo.environment["ZDOTDIR"] { env["GHOSTTY_ZSH_ZDOTDIR"] = original }
                env["ZDOTDIR"] = runtime.directory.appendingPathComponent("Ghostty/shell-integration/zsh").path
                env["GHOSTTY_SHELL_FEATURES"] = "cursor,title"
            }
            let record = PersistentTerminalRecord(reference: selected, sessionID: sessionID, tabID: tabID,
                            workspaceID: workspaceID, workingDirectoryPath: directory.path, owner: try owner)
            try await service.create(record, command: command, environment: env, controlSocketPath: socketPath)
        }
        guard !closingAll, !closingTabs.contains(tabID), !closingLeaves.contains(leafID) else { throw CancellationError() }
        // A replaced NSView may still be releasing its old client. Wait briefly
        // for that exit without detaching it or taking input from another view.
        for attempt in 0..<6 {
            try Task.checkCancellation()
            do {
                let owner = try owner
                let attachment = try await service.reconnect(selected, owner: owner)
                let store = store
                let socketPath = environment["HAMMERTIME_SOCKET"]
                try await Task.detached {
                    try store.relocateOwned(selected, owner: owner, sessionID: sessionID, tabID: tabID, workspaceID: workspaceID)
                    if let socketPath { try store.publishRoute(for: selected, owner: owner, socketPath: socketPath) }
                }.value
                if let socketPath {
                    Task.detached {
                        _ = try? ControlSocketClient.send(.routeEvents(routeID: selected.generationID, namespaceID: selected.namespaceID),
                            socketPath: socketPath, expectedOwner: owner.process)
                    }
                }
                return (selected, attachment)
            }
            catch PersistentTerminalError.occupied(let id) where id == instanceID && attempt < 5 {
                try await Task.sleep(for: .milliseconds(100))
            }
        }
        throw PersistentTerminalError.ownershipChanged
    }

    func isClosing(tabID: UUID, leafID: UUID) -> Bool {
        closingAll || closingTabs.contains(tabID) || closingLeaves.contains(leafID)
    }

    func availability(_ reference: PersistentTerminalReference) async -> PersistentTerminalAvailability {
        do { return await (try service(for: reference)).availability(reference, owner: try owner) }
        catch PersistentTerminalError.incompatible(let reason) { return .incompatible(reason) }
        catch { return .unknown(error.localizedDescription) }
    }

    func metadata(_ reference: PersistentTerminalReference) async throws -> PersistentTerminalMetadata {
        try await service(for: reference).metadata(reference)
    }

    func prepareForUpdate() async throws -> [UpdateTerminalCheckpoint] {
        guard !updatePrepared, openingLeaves.isEmpty, !closingAll, closingTabs.isEmpty, closingLeaves.isEmpty else {
            throw PersistentTerminalError.unavailable("Обновление отложено: терминал открывается или закрывается.")
        }
        updatePrepared = true
        do {
            try await checkPeerWriters()
            let store = store, owner = try owner
            let records = try await Task.detached { try store.allRecords() }.value
            var checkpoints: [UpdateTerminalCheckpoint] = []
            for record in records where record.owner == owner && record.state != .exited {
                let service = try await service(for: record.reference)
                let status = await service.availability(record.reference, owner: owner)
                if status == .missing { continue }
                switch status {
                case .available, .occupied(owner.instanceID): break
                default: throw PersistentTerminalError.unavailable("Нельзя передать терминал: \(status)")
                }
                let metadata = try await service.metadata(record.reference)
                guard metadata.shell == record.shell, metadata.shell.status == .alive else { throw PersistentTerminalError.ownershipChanged }
                checkpoints.append(UpdateTerminalCheckpoint(reference: record.reference, shell: metadata.shell,
                    wasAttached: try await service.isAttached(record.reference, owner: owner)))
            }
            return checkpoints
        } catch { updatePrepared = false; throw error }
    }

    func prepareHandoff(_ checkpoint: UpdateCheckpoint) async throws {
        let store = store, owner = try owner
        try await Task.detached {
            for terminal in checkpoint.terminals {
                let ref = terminal.reference
                try store.prepareHandoff(ref, owner: owner, handoff: PersistentTerminalHandoff(
                    transactionID: checkpoint.transactionID, token: checkpoint.handoffToken, targetBuild: checkpoint.targetBuild))
                if try store.hasControlRoute(for: ref) { try store.setRoutePhase(.handoff, reference: ref, owner: owner) }
            }
        }.value
    }

    func detachForUpdate(_ checkpoint: UpdateCheckpoint) async throws {
        let owner = try owner
        for terminal in checkpoint.terminals {
            try await service(for: terminal.reference).detach(terminal.reference, owner: owner)
        }
    }

    func cancelUpdate(_ checkpoint: UpdateCheckpoint?) async {
        let store = store
        if let checkpoint, let owner = try? owner {
            await Task.detached {
                for terminal in checkpoint.terminals {
                    try? store.cancelHandoff(terminal.reference, owner: owner, token: checkpoint.handoffToken)
                    if (try? store.hasControlRoute(for: terminal.reference)) == true {
                        try? store.setRoutePhase(.active, reference: terminal.reference, owner: owner)
                    }
                }
            }.value
        }
        updatePrepared = false
    }

    func restoreCheckpoint(_ checkpoint: UpdateCheckpoint, socketPath: String?) async throws -> Set<PersistentTerminalReference> {
        let owner = try owner, store = store
        var handled: Set<PersistentTerminalReference> = []
        for terminal in checkpoint.terminals {
            let ref = terminal.reference
            let service = try await service(for: ref)
            let availability = await service.availability(ref, owner: owner)
            if availability == .missing { handled.insert(ref); continue }
            let metadata = try await service.metadata(ref)
            guard metadata.shell == terminal.shell else { throw PersistentTerminalError.ownershipChanged }
            try await Task.detached {
                guard let record = try store.record(for: ref) else { throw PersistentTerminalError.ownershipChanged }
                if record.owner != owner {
                    _ = try store.claimOwner(ref, owner: owner, handoffToken: record.handoff == nil ? nil : checkpoint.handoffToken)
                }
                if try store.hasControlRoute(for: ref) {
                    try store.publishRoute(for: ref, owner: owner, socketPath: socketPath)
                }
            }.value
            handled.insert(ref)
        }
        return handled
    }

    func isAttached(_ reference: PersistentTerminalReference) async throws -> Bool {
        try await service(for: reference).isAttached(reference, owner: owner)
    }

    /// nil tabIDs means ordinary Quit, including sessions from previously visited projects.
    func terminate(tabIDs: Set<UUID>? = nil, leafID: UUID? = nil) async throws {
        let owner = try owner
        if let leafID { closingLeaves.insert(leafID) }
        else if let tabIDs { closingTabs.formUnion(tabIDs) }
        else { closingAll = true }
        defer {
            if let leafID { closingLeaves.remove(leafID) }
            else if let tabIDs { closingTabs.subtract(tabIDs) }
            else { closingAll = false }
        }
        let deadline = ContinuousClock.now + .seconds(15)
        while openingLeaves.contains(where: { leaf, tab in
            (tabIDs == nil || tabIDs!.contains(tab)) && (leafID == nil || leafID == leaf)
        }) {
            guard ContinuousClock.now < deadline else { throw PersistentTerminalError.unavailable("Терминал ещё запускается. Повторите закрытие.") }
            try await Task.sleep(for: .milliseconds(50))
        }
        let store = store
        let records = try await Task.detached { try store.allRecords() }.value
        for record in records where record.owner == owner && record.state != .exited
            && (tabIDs == nil || tabIDs!.contains(record.tabID))
            && (leafID == nil || record.reference.leafID == leafID) {
            try await service(for: record.reference).terminate(record.reference, owner: owner)
        }
    }

    private func service(for reference: PersistentTerminalReference) async throws -> PersistentTerminalService {
        if let existing = services[reference.runtimeID] { return existing }
        return service(for: try await runtimes.runtime(id: reference.runtimeID))
    }

    private func service(for runtime: PersistentTerminalRuntime) -> PersistentTerminalService {
        if let existing = services[runtime.id] { return existing }
        let created = PersistentTerminalService(store: store, runtime: runtime)
        services[runtime.id] = created
        return created
    }

    private func installRuntime() async throws -> PersistentTerminalRuntime {
        if let installation { return try await installation.value }
        guard let resources = Bundle.main.resourceURL, let executable = Bundle.main.executableURL,
              let ghostty = GhosttyRuntimeResources.directoryURL,
              let terminfo = GhosttyRuntimeResources.terminfoDirectoryURL else {
            throw PersistentTerminalError.incompatible("В сборке отсутствуют ресурсы терминала.")
        }
        let runtimes = runtimes
        let task = Task {
            try await runtimes.install(backendDirectory: resources.appendingPathComponent("TerminalRuntime"),
                    helperURL: executable.deletingLastPathComponent().appendingPathComponent("hammer"),
                    ghosttyDirectory: ghostty, terminfoDirectory: terminfo)
        }
        installation = task
        do { return try await task.value }
        catch { installation = nil; throw error }
    }

    private func checkPeerWriters() async throws {
        guard store.directory.deletingLastPathComponent().standardizedFileURL == HammertimeAppDelegate.storageBaseDirectory.standardizedFileURL else { return }
        guard !HammertimeAppDelegate.isIsolatedDevStorage else { return }
        let peers = NSWorkspace.shared.runningApplications.filter {
            ["dev.hammertime.app", "dev.hammertime.app.dev"].contains($0.bundleIdentifier ?? "")
        }.map(\.processIdentifier)
        let directory = HammertimeAppDelegate.storageBaseDirectory
        try await Task.detached {
            try LiveInstanceSessionRegistry(baseDirectory: directory).requirePersistentTerminalWriters(additionalWriterPIDs: peers)
        }.value
    }
}
