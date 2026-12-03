import Darwin
import Foundation

public enum AppBundleInstaller {
    /// Runs from the immutable transaction directory, outside the replaced bundle.
    public static func install(transactionID id: UUID, store: UpdateCheckpointStore) async throws {
        guard let helper = TerminalProcessIdentity.read(pid: getpid()) else { throw PersistentTerminalError.ownershipChanged }
        var transaction = try store.updateTransaction(id) { value in
            guard value.helperProcess == nil || value.helperProcess?.status == .gone,
                  [.verified, .waitingForExit].contains(value.stage) else {
                throw PersistentTerminalError.unavailable("Установщик уже работает или этап обновления изменился.")
            }
            value.helperProcess = helper
        }
        do {
            if let source = transaction.sourceProcess {
                guard transaction.stage == .waitingForExit else { throw PersistentTerminalError.ownershipChanged }
                try await waitForExit(source, seconds: 30)
            }
            let target = URL(fileURLWithPath: transaction.targetPath)
            let staged = URL(fileURLWithPath: transaction.stagedPath)
            guard try AppBundleUpdateService.runningProcesses(in: target).isEmpty else {
                throw PersistentTerminalError.unavailable("Целевое приложение ещё работает. Замена отложена.")
            }
            let candidate = try await AppBundleUpdateService.inspect(staged)
            guard candidate.build == transaction.targetBuild else { throw PersistentTerminalError.incompatible("Подготовленная сборка изменилась.") }
            if FileManager.default.fileExists(atPath: target.path) {
                let old = try await AppBundleUpdateService.inspect(target, requireUpdateProtocol: false)
                guard old.build == transaction.sourceBuild, old.identifier == candidate.identifier,
                      old.teamIdentifier == nil || old.teamIdentifier == candidate.teamIdentifier else {
                    throw PersistentTerminalError.incompatible("Целевой бандл изменился после подготовки.")
                }
            }
            transaction = try store.updateTransaction(id) { try $0.advance(to: .replacing) }
            try exchangeWholeBundle(transaction)
            if transaction.sourceProcess == nil {
                try store.updateTransaction(id) { try $0.advance(to: .committed) }
                return // Installing a stopped app does not open it.
            }
            try store.updateTransaction(id) { try $0.advance(to: .launching) }
            try await launch(transaction, store: store)
            try await awaitReady(transactionID: id, store: store)
        } catch {
            _ = try? store.updateTransaction(id) { value in
                guard value.stage != .committed else { return }
                value.lastError = error.localizedDescription
                try value.advance(to: .recoveryNeeded)
            }
            throw error
        }
    }

    /// Recovery is explicit and repeatable; live or unknown owners always block it.
    public static func recover(transactionID id: UUID, store: UpdateCheckpointStore) async throws {
        let initial = try store.transaction(id)
        if [.recovered, .committed, .cancelled].contains(initial.stage) { return }
        if [.staging, .verified, .preparing].contains(initial.stage), try !store.hasCheckpoint(id) {
            try store.updateTransaction(id) { value in
                guard (value.sourceProcess == nil || value.sourceProcess?.status == .gone),
                      (value.helperProcess == nil || value.helperProcess?.status == .gone) else {
                    throw PersistentTerminalError.unavailable("Подготовка ещё выполняется; повторный установщик не запущен.")
                }
                try value.advance(to: .cancelled)
            }
            return // No detach or replacement happened; ordinary startup is safe.
        }
        if let childID = initial.recoveryTransactionID {
            let child = try store.transaction(childID)
            if [.ready, .committed].contains(child.stage) {
                if child.stage == .ready { try store.updateTransaction(childID) { try $0.advance(to: .committed) } }
                try store.updateTransaction(id) { try $0.advance(to: .recovered) }
                return
            }
            guard child.newProcess == nil || child.newProcess?.status == .gone,
                  child.helperProcess == nil || child.helperProcess?.status == .gone else {
                throw PersistentTerminalError.unavailable("Восстановление уже работает; второй GUI не запущен.")
            }
        }
        guard let helper = TerminalProcessIdentity.read(pid: getpid()) else { throw PersistentTerminalError.ownershipChanged }
        let value = try store.updateTransaction(id) { value in
            guard (value.sourceProcess == nil || value.sourceProcess?.status == .gone),
                  (value.newProcess == nil || value.newProcess?.status == .gone),
                  (value.helperProcess == nil || value.helperProcess?.status == .gone) else {
                throw PersistentTerminalError.unavailable("Прежний GUI, новый GUI или установщик ещё работает. Восстановление отложено.")
            }
            try value.advance(to: .recoveryNeeded)
            value.helperProcess = helper
        }
        do {
            let target = URL(fileURLWithPath: value.targetPath)
            guard try AppBundleUpdateService.runningProcesses(in: target).isEmpty else {
                throw PersistentTerminalError.unavailable("Целевое приложение ещё работает.")
            }
            // Validate the immutable snapshot before changing the installed app.
            let checkpoint = value.sourceProcess == nil ? nil : try store.load(id)
            if let checkpoint {
                let projects = HammertimeProjectStore(baseDirectory: store.directory.deletingLastPathComponent())
                for window in checkpoint.windows { _ = try projects.loadProjectForUpdate(id: window.project.id) }
            }
            let current = try? await AppBundleUpdateService.inspect(target, requireUpdateProtocol: checkpoint != nil)
            if current?.build != value.sourceBuild {
                let backup = URL(fileURLWithPath: value.backupPath)
                let staged = URL(fileURLWithPath: value.stagedPath)
                let source = FileManager.default.fileExists(atPath: backup.path) ? backup : staged
                let old = try await AppBundleUpdateService.inspect(source, requireUpdateProtocol: checkpoint != nil)
                guard old.build == value.sourceBuild, current == nil || old.identifier == current?.identifier else {
                    throw PersistentTerminalError.incompatible("Резервная сборка несовместима со снимком восстановления.")
                }
                let exists = FileManager.default.fileExists(atPath: target.path)
                let result = exists
                    ? renameatx_np(AT_FDCWD, source.path, AT_FDCWD, target.path, UInt32(RENAME_SWAP))
                    : Darwin.rename(source.path, target.path)
                guard result == 0 else { throw PersistentTerminalError.io("Не удалось вернуть резервную сборку: \(String(cString: strerror(errno)))") }
            }
            guard var recoveredCheckpoint = checkpoint else {
                try store.updateTransaction(id) { try $0.advance(to: .recovered) }
                return
            }
            // Publish the child ID before launch: a second recovery observes the same owner.
            let recoveryID = UUID()
            recoveredCheckpoint.transactionID = recoveryID
            recoveredCheckpoint.targetBuild = value.sourceBuild
            var recovery = AppUpdateTransaction(id: recoveryID, targetPath: value.targetPath, stagedPath: value.stagedPath,
                backupPath: value.backupPath, sourceBuild: value.sourceBuild, targetBuild: value.sourceBuild,
                sourceProcess: recoveredCheckpoint.sourceOwner.process)
            recovery.expectedLeaves = value.expectedLeaves
            recovery.helperProcess = helper
            for stage: AppUpdateTransaction.Stage in [.verified, .preparing, .checkpointed, .detached, .waitingForExit, .replacing, .launching] {
                try recovery.advance(to: stage)
            }
            try store.save(recoveredCheckpoint)
            try store.saveTransaction(recovery)
            try store.updateTransaction(id) { $0.recoveryTransactionID = recoveryID }
            try await launch(recovery, store: store)
            try await awaitReady(transactionID: recoveryID, store: store)
            try store.updateTransaction(id) { try $0.advance(to: .recovered) }
        } catch {
            _ = try? store.updateTransaction(id) { $0.lastError = error.localizedDescription }
            throw error
        }
    }

    private static func awaitReady(transactionID id: UUID, store: UpdateCheckpointStore) async throws {
        let deadline = ContinuousClock.now + .seconds(60)
        while ContinuousClock.now < deadline {
            let current = try store.transaction(id)
            if current.stage == .ready {
                try store.updateTransaction(id) { try $0.advance(to: .committed) }
                return
            }
            if current.stage == .recoveryNeeded || current.newProcess?.status == .gone {
                throw PersistentTerminalError.unavailable(current.lastError ?? "Новый GUI завершился до готовности.")
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        try store.updateTransaction(id) {
            $0.lastError = "GUI не подтвердил восстановление вовремя. Процессы не остановлены."
            try $0.advance(to: .recoveryNeeded)
        }
        throw PersistentTerminalError.unavailable("GUI не подтвердил восстановление вовремя. Процессы не остановлены.")
    }

    public static func spawn(transactionID: UUID, store: UpdateCheckpointStore) throws {
        let directory = store.transactionDirectory(transactionID)
        let process = Process()
        process.executableURL = directory.appendingPathComponent("hammer")
        process.arguments = ["update-helper", "--transaction", transactionID.uuidString, "--store", store.directory.deletingLastPathComponent().path]
        process.standardInput = FileHandle.nullDevice
        let log = directory.appendingPathComponent("installer.log")
        guard FileManager.default.createFile(atPath: log.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw PersistentTerminalError.io("Не удалось создать журнал установки.")
        }
        let output = try FileHandle(forWritingTo: log)
        defer { try? output.close() }
        process.standardOutput = output
        process.standardError = output
        try process.run()
    }

    private static func waitForExit(_ identity: TerminalProcessIdentity, seconds: Int) async throws {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while identity.status != .gone {
            guard identity.status == .alive, ContinuousClock.now < deadline else {
                throw PersistentTerminalError.unavailable("Прежний интерфейс не завершился. Установщик не заменял его бандл и не посылал сигнал завершения.")
            }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    private static func exchangeWholeBundle(_ value: AppUpdateTransaction) throws {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: value.backupPath) else { throw PersistentTerminalError.unsafePath(value.backupPath) }
        if fm.fileExists(atPath: value.targetPath) {
            guard renameatx_np(AT_FDCWD, value.targetPath, AT_FDCWD, value.stagedPath, UInt32(RENAME_SWAP)) == 0 else {
                throw PersistentTerminalError.io("Атомарная замена не выполнена: \(String(cString: strerror(errno)))")
            }
            guard Darwin.rename(value.stagedPath, value.backupPath) == 0 else {
                throw PersistentTerminalError.io("Предыдущая сборка сохранена в staging; требуется восстановление журнала.")
            }
        } else {
            guard Darwin.rename(value.stagedPath, value.targetPath) == 0 else {
                throw PersistentTerminalError.io("Не удалось установить подготовленный бандл.")
            }
        }
    }

    private static func launch(_ value: AppUpdateTransaction, store: UpdateCheckpointStore) async throws {
        // LaunchServices may open the app without forwarding --args (observed
        // from a sandboxed updater). The store and checkpoint must be explicit.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: value.targetPath).appendingPathComponent("Contents/MacOS/HammertimeApp")
        process.arguments = ["--restore-update", value.id.uuidString, "--update-store", store.directory.deletingLastPathComponent().path]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }
}
