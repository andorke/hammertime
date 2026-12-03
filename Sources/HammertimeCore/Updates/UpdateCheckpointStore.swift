import Darwin
import Foundation

@_silgen_name("flock")
private func updateFlock(_ fd: Int32, _ operation: Int32) -> Int32

public struct UpdateCheckpointStore: Sendable {
    public let directory: URL

    public init(baseDirectory: URL) {
        directory = baseDirectory.standardizedFileURL.resolvingSymlinksInPath().appendingPathComponent("updates", isDirectory: true)
    }

    public func transactionDirectory(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString, isDirectory: true) }

    public func save(_ checkpoint: UpdateCheckpoint) throws {
        try checkpoint.validate()
        try withLock(checkpoint.transactionID) {
            let url = transactionDirectory(checkpoint.transactionID).appendingPathComponent("checkpoint.json")
            if try fileExists(url) {
                let old: UpdateCheckpoint = try readJSON(url)
                guard old == checkpoint else { throw PersistentTerminalError.unavailable("Снимок обновления уже записан.") }
                return
            }
            try writeJSON(checkpoint, to: url)
        }
    }

    public func load(_ id: UUID) throws -> UpdateCheckpoint {
        try withLock(id) {
            let checkpoint: UpdateCheckpoint = try readJSON(transactionDirectory(id).appendingPathComponent("checkpoint.json"))
            guard checkpoint.transactionID == id else { throw PersistentTerminalError.invalidReference }
            try checkpoint.validate()
            return checkpoint
        }
    }

    public func hasCheckpoint(_ id: UUID) throws -> Bool {
        try withLock(id) { try fileExists(transactionDirectory(id).appendingPathComponent("checkpoint.json")) }
    }

    /// Quit saves one pending workspace per app channel. Its build can change
    /// while the app is closed, independently of any installation journal.
    public func saveForReopen(_ checkpoint: UpdateCheckpoint) throws {
        try checkpoint.validate()
        let dir = try reopenDirectory(bundleID: checkpoint.sourceOwner.bundleID)
        try withLock(in: dir) {
            let url = dir.appendingPathComponent("checkpoint.json")
            guard try !fileExists(url) else {
                throw PersistentTerminalError.unavailable("Сначала откройте ранее сохранённую работу.")
            }
            do { try writeJSON(checkpoint, to: url) }
            catch { try? FileManager.default.removeItem(at: url); throw error }
        }
    }

    public func loadForReopen(bundleID: String) throws -> UpdateCheckpoint? {
        let dir = try reopenDirectory(bundleID: bundleID)
        guard FileManager.default.fileExists(atPath: dir.path) else { return nil }
        return try withLock(in: dir) {
            let url = dir.appendingPathComponent("checkpoint.json")
            guard try fileExists(url) else { return nil }
            let checkpoint: UpdateCheckpoint = try readJSON(url)
            try checkpoint.validate()
            guard checkpoint.sourceOwner.bundleID == bundleID,
                  checkpoint.sourceOwner.process.uid == geteuid(),
                  checkpoint.sourceOwner.process.status == .gone else {
                throw PersistentTerminalError.unavailable("Сохранённая работа ещё принадлежит другому экземпляру Hammertime.")
            }
            return checkpoint
        }
    }

    public func removeReopenCheckpoint(_ checkpoint: UpdateCheckpoint) throws {
        let dir = try reopenDirectory(bundleID: checkpoint.sourceOwner.bundleID)
        try withLock(in: dir) {
            let url = dir.appendingPathComponent("checkpoint.json")
            let current: UpdateCheckpoint = try readJSON(url)
            guard current.transactionID == checkpoint.transactionID else { throw PersistentTerminalError.ownershipChanged }
            try FileManager.default.removeItem(at: url)
        }
    }

    public func saveTransaction(_ transaction: AppUpdateTransaction) throws {
        try withLock(transaction.id) {
            guard transaction.formatVersion == 1 else { throw PersistentTerminalError.invalidReference }
            try writeJSON(transaction, to: transactionDirectory(transaction.id).appendingPathComponent("transaction.json"))
        }
    }

    /// Serialize reservations for the same destination across installers.
    public func reserve(_ transaction: AppUpdateTransaction) throws {
        try withLock(UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))) {
            guard try !unfinishedTransactions().contains(where: { $0.targetPath == transaction.targetPath }) else {
                throw PersistentTerminalError.unavailable("Для этого приложения уже есть незавершённое обновление. Сначала завершите его восстановление.")
            }
            try saveTransaction(transaction)
        }
    }

    public func transaction(_ id: UUID) throws -> AppUpdateTransaction {
        try withLock(id) {
            let value: AppUpdateTransaction = try readJSON(transactionDirectory(id).appendingPathComponent("transaction.json"))
            guard value.id == id, value.formatVersion == 1 else { throw PersistentTerminalError.invalidReference }
            return value
        }
    }

    @discardableResult
    public func updateTransaction(_ id: UUID, _ body: (inout AppUpdateTransaction) throws -> Void) throws -> AppUpdateTransaction {
        try withLock(id) {
            let url = transactionDirectory(id).appendingPathComponent("transaction.json")
            var value: AppUpdateTransaction = try readJSON(url)
            guard value.id == id, value.formatVersion == 1 else { throw PersistentTerminalError.invalidReference }
            try body(&value)
            try writeJSON(value, to: url)
            return value
        }
    }

    public func unfinishedTransactions() throws -> [AppUpdateTransaction] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        try ensureDirectory(directory)
        let paths = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        guard paths.count <= 1024 else { throw PersistentTerminalError.unavailable("Слишком много сохранённых обновлений.") }
        return try paths.compactMap { url in
            guard let id = UUID(uuidString: url.lastPathComponent),
                  FileManager.default.fileExists(atPath: url.appendingPathComponent("transaction.json").path) else { return nil }
            let value = try transaction(id)
            return [.committed, .cancelled, .recovered].contains(value.stage) ? nil : value
        }
    }

    private func withLock<T>(_ id: UUID, _ body: () throws -> T) throws -> T {
        try withLock(in: transactionDirectory(id), body)
    }

    private func reopenDirectory(bundleID: String) throws -> URL {
        guard !bundleID.isEmpty, bundleID.utf8.count <= 64,
              bundleID.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 46 }) else {
            throw PersistentTerminalError.invalidReference
        }
        return directory.appendingPathComponent("reopen-\(bundleID)", isDirectory: true)
    }

    private func withLock<T>(in dir: URL, _ body: () throws -> T) throws -> T {
        try ensureDirectory(directory)
        try ensureDirectory(dir)
        let fd = Darwin.open(dir.appendingPathComponent(".lock").path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, mode_t(0o600))
        guard fd >= 0 else { throw PersistentTerminalError.io("Не удалось заблокировать снимок обновления.") }
        defer { Darwin.close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == geteuid(), (info.st_mode & S_IFMT) == S_IFREG,
              (info.st_mode & 0o077) == 0 else { throw PersistentTerminalError.unsafePath(dir.path) }
        let deadline = ProcessInfo.processInfo.systemUptime + 0.5
        while updateFlock(fd, LOCK_EX | LOCK_NB) != 0 {
            guard (errno == EWOULDBLOCK || errno == EINTR), ProcessInfo.processInfo.systemUptime < deadline else {
                throw PersistentTerminalError.lockBusy
            }
            usleep(10_000)
        }
        defer { _ = updateFlock(fd, LOCK_UN) }
        return try body()
    }

    private func ensureDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_uid == geteuid(), (info.st_mode & S_IFMT) == S_IFDIR,
              (info.st_mode & 0o077) == 0 else { throw PersistentTerminalError.unsafePath(url.path) }
    }

    private func fileExists(_ url: URL) throws -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            if errno == ENOENT { return false }
            throw PersistentTerminalError.io("Не удалось прочитать снимок обновления.")
        }
        guard info.st_uid == geteuid(), (info.st_mode & S_IFMT) == S_IFREG,
              (info.st_mode & 0o077) == 0, info.st_size <= 67_108_864 else { throw PersistentTerminalError.unsafePath(url.path) }
        return true
    }

    private func readJSON<T: Decodable>(_ url: URL) throws -> T {
        guard try fileExists(url) else { throw PersistentTerminalError.io("Снимок обновления отсутствует.") }
        return try JSONDecoder().decode(T.self, from: Data(contentsOf: url, options: .mappedIfSafe))
    }

    private func writeJSON<T: Encodable>(_ value: T, to url: URL) throws {
        _ = try fileExists(url)
        let data = try JSONEncoder().encode(value)
        guard data.count <= 67_108_864 else { throw PersistentTerminalError.unavailable("Снимок обновления превышает 64 MB.") }
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        guard try Data(contentsOf: url) == data else { throw PersistentTerminalError.io("Снимок обновления не прошёл проверку записи.") }
    }
}
