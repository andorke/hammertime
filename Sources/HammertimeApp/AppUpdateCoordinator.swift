import AppKit
import HammertimeCore

@MainActor
final class AppUpdateCoordinator {
    let store: UpdateCheckpointStore
    private let terminals: PersistentTerminalController
    private var inputMonitor: Any?
    private(set) var isSwitching = false
    private(set) var waitingForTermination = false
    private(set) var preservesSessionsOnQuit = false
    private var preparedSnapshot: UpdateCheckpoint?
    private var preparedWindows: [MainWindowController] = []

    init(baseDirectory: URL, terminals: PersistentTerminalController = .shared) {
        store = UpdateCheckpointStore(baseDirectory: baseDirectory)
        self.terminals = terminals
    }

    func prepareForQuit(windows: [MainWindowController], activeWindowID: UUID?) async throws {
        guard !isSwitching else { throw PersistentTerminalError.ownershipChanged }
        isSwitching = true
        var frozen: [MainWindowController] = []
        var saved: UpdateCheckpoint?
        let store = store
        do {
            let owner = try terminals.owner
            let live = try await freezeForCheckpoint(windows, frozen: &frozen)
            let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
            let snapshot = UpdateCheckpoint(transactionID: UUID(), sourceBuild: build, targetBuild: build,
                sourceOwner: owner, windows: try captureWindows(windows, terminals: live), activeWindowID: activeWindowID, terminals: live)
            try await Task.detached { try store.saveForReopen(snapshot) }.value
            saved = snapshot
            // Write the token before marking sessions in transit. A crash at
            // any later point can then recover the sessions already marked.
            try await terminals.prepareHandoff(snapshot)
            for window in frozen { window.isTerminating = true }
        } catch {
            await cancelPreparation(frozen, checkpoint: saved, forQuit: true)
            throw error
        }
    }

    func prepare(transactionID: UUID, windows: [MainWindowController], activeWindowID: UUID?,
                 drainEvents: () async -> Void) async throws {
        guard !isSwitching else { throw PersistentTerminalError.unavailable("Обновление уже подготавливается.") }
        isSwitching = true
        var checkpoint: UpdateCheckpoint?
        var frozen: [MainWindowController] = []
        let store = store
        do {
            let transaction = try await Task.detached { try store.transaction(transactionID) }.value
            let owner = try terminals.owner
            let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
            guard transaction.stage == .verified, transaction.sourceProcess == owner.process,
                  transaction.targetPath == Bundle.main.bundleURL.resolvingSymlinksInPath().path,
                  transaction.sourceBuild == build else { throw PersistentTerminalError.ownershipChanged }
            let candidate = try await AppBundleUpdateService.inspect(URL(fileURLWithPath: transaction.stagedPath))
            guard candidate.build == transaction.targetBuild, candidate.identifier == Bundle.main.bundleIdentifier else {
                throw PersistentTerminalError.incompatible("Подготовленная сборка не соответствует транзакции.")
            }
            let live = try await freezeForCheckpoint(windows, frozen: &frozen)
            var snapshot = UpdateCheckpoint(transactionID: transactionID, sourceBuild: transaction.sourceBuild,
                targetBuild: transaction.targetBuild, sourceOwner: owner, windows: [], activeWindowID: activeWindowID, terminals: live)
            checkpoint = snapshot
            try await terminals.prepareHandoff(snapshot)
            await drainEvents()
            snapshot.windows = try captureWindows(windows, terminals: live)
            checkpoint = snapshot
            let finalSnapshot = snapshot
            try await Task.detached {
                try store.updateTransaction(transactionID) { try $0.advance(to: .preparing) }
                try store.save(finalSnapshot)
                guard try store.load(transactionID) == finalSnapshot else { throw PersistentTerminalError.io("Снимок обновления не прошёл проверку.") }
                try store.updateTransaction(transactionID) {
                    $0.expectedLeaves = Set(finalSnapshot.terminals.map(\.reference))
                    try $0.advance(to: .checkpointed)
                }
            }.value
            for window in windows { window.beginUpdateDetach() }
            try await terminals.detachForUpdate(snapshot)
            try await Task.detached {
                try store.updateTransaction(transactionID) {
                    try $0.advance(to: .detached)
                    try $0.advance(to: .waitingForExit)
                }
                try AppBundleInstaller.spawn(transactionID: transactionID, store: store)
            }.value
            waitingForTermination = true
            preparedSnapshot = snapshot
            preparedWindows = windows
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(32))
                await self?.resumeAfterRefusedTermination()
            }
        } catch {
            await cancelPreparation(frozen, checkpoint: checkpoint)
            let message = error.localizedDescription
            _ = try? await Task.detached {
                try store.updateTransaction(transactionID) {
                    $0.lastError = message
                    if [.staging, .verified, .preparing, .checkpointed].contains($0.stage) { try $0.advance(to: .cancelled) }
                    else { try $0.advance(to: .recoveryNeeded) }
                }
            }.value
            throw error
        }
    }

    func resumeAfterRefusedTermination() async {
        guard waitingForTermination, let checkpoint = preparedSnapshot else { return }
        let store = store
        guard let transaction = try? await Task.detached(operation: { try store.transaction(checkpoint.transactionID) }).value,
              [.waitingForExit, .recoveryNeeded].contains(transaction.stage),
              transaction.sourceProcess == terminals.processIdentity, transaction.sourceProcess?.status == .alive,
              transaction.newProcess == nil else { return }
        waitingForTermination = false
        await cancelPreparation(preparedWindows, checkpoint: checkpoint)
        _ = try? await Task.detached {
            try store.updateTransaction(checkpoint.transactionID) { try $0.advance(to: .cancelled) }
        }.value
        let alert = NSAlert()
        alert.messageText = "Переключение отменено"
        alert.informativeText = transaction.lastError ?? "Интерфейс не завершился. Терминалы снова подключены, бандл не заменён."
        alert.runModal()
    }

    func beginRestoration() throws {
        guard !isSwitching else { throw PersistentTerminalError.ownershipChanged }
        isSwitching = true
        preservesSessionsOnQuit = true
    }

    func loadRestoration(transactionID: UUID) async throws -> UpdateCheckpoint {
        try beginRestoration()
        let store = store, owner = try terminals.owner
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        let bundlePath = Bundle.main.bundleURL.resolvingSymlinksInPath().path
        return try await Task.detached {
            let checkpoint = try store.load(transactionID)
            try store.updateTransaction(transactionID) { value in
                guard value.targetBuild == build, value.targetPath == bundlePath,
                      value.sourceProcess?.status == .gone,
                      value.newProcess == nil || value.newProcess == owner.process,
                      value.stage == .launching || value.stage == .restoring else { throw PersistentTerminalError.ownershipChanged }
                value.newProcess = owner.process
                if value.stage == .launching { try value.advance(to: .restoring) }
            }
            return checkpoint
        }.value
    }

    func confirmReady(_ checkpoint: UpdateCheckpoint, handled: Set<PersistentTerminalReference>,
                      windows: [MainWindowController], afterQuit: Bool) async throws {
        // Check the transferred live leaves. A preserved placeholder may refer
        // to an unavailable session or one owned by another GUI.
        let mounted = Set(windows.flatMap(\.mountedTerminalReferences)).intersection(handled)
        let deadline = ContinuousClock.now + .seconds(20)
        while true {
            // Occluded/background windows may not receive a display pass before
            // ready. Their new Ghostty views still need their final geometry.
            for window in windows { window.window?.contentView?.layoutSubtreeIfNeeded() }
            var connected = true
            for reference in mounted {
                if await terminals.availability(reference) == .missing { continue }
                if try await !terminals.isAttached(reference) { connected = false }
            }
            if connected { break }
            guard ContinuousClock.now < deadline else {
                #if DEBUG
                let diagnostics = windows.map(\.attachmentDiagnostics).joined(separator: "\n")
                NSLog("Hammertime update attachment: %@", diagnostics)
                let url = store.transactionDirectory(checkpoint.transactionID).appendingPathComponent("attachment-debug.log")
                try? await Task.detached {
                    try Data(diagnostics.utf8).write(to: url, options: .atomic)
                    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
                }.value
                #endif
                throw PersistentTerminalError.unavailable("Не все панели подтвердили подключение. Снимок работы сохранён.")
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        let store = store, owner = try terminals.owner
        try await Task.detached {
            if afterQuit {
                try store.removeReopenCheckpoint(checkpoint)
            } else {
                try store.updateTransaction(checkpoint.transactionID) {
                    try $0.acceptReady(transactionID: checkpoint.transactionID, build: checkpoint.targetBuild,
                                       process: owner.process, confirmedLeaves: handled)
                }
            }
        }.value
        isSwitching = false
        preservesSessionsOnQuit = false
    }

    func recordRestorationFailure(_ id: UUID?, error: any Error) async {
        let store = store, message = error.localizedDescription
        if let id {
            _ = try? await Task.detached {
                try store.updateTransaction(id) { $0.lastError = message; try $0.advance(to: .recoveryNeeded) }
            }.value
        }
        isSwitching = false
    }

    func preserveInterruptedWork() { preservesSessionsOnQuit = true }

    private func freezeForCheckpoint(_ windows: [MainWindowController], frozen: inout [MainWindowController]) async throws -> [UpdateTerminalCheckpoint] {
        // Freeze both input and operations which could change the saved state.
        inputMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]) { _ in nil }
        for window in windows {
            try await window.prepareForAppUpdate()
            frozen.append(window)
        }
        return try await terminals.prepareForUpdate()
    }

    private func captureWindows(_ windows: [MainWindowController], terminals: [UpdateTerminalCheckpoint]) throws -> [UpdateWindowCheckpoint] {
        let references = Set(terminals.map(\.reference))
        return try windows.map { try $0.captureUpdateWindow(liveReferences: references) }
    }

    private func cancelPreparation(_ windows: [MainWindowController], checkpoint: UpdateCheckpoint?, forQuit: Bool = false) async {
        await terminals.cancelUpdate(checkpoint)
        if forQuit, let checkpoint {
            let store = store
            try? await Task.detached { try store.removeReopenCheckpoint(checkpoint) }.value
        }
        for window in windows {
            if !forQuit, let saved = checkpoint?.windows.first(where: { $0.window.id == window.windowID }) {
                window.restoreBuffersAfterCancelledUpdate(saved)
            }
            await window.cancelAppUpdatePreparation()
        }
        removeInputMonitor()
        isSwitching = false
    }

    private func removeInputMonitor() {
        if let inputMonitor { NSEvent.removeMonitor(inputMonitor) }
        inputMonitor = nil
    }
}
