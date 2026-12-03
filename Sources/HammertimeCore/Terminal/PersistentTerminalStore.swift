import Darwin
import Foundation

@_silgen_name("flock")
private func terminalFlock(_ fd: Int32, _ operation: Int32) -> Int32

/// A separate registry, never merged with project JSON. Call its I/O off the main actor.
public struct PersistentTerminalStore: Sendable {
    public let directory: URL

    public init(baseDirectory: URL) {
        directory = URL(fileURLWithPath: FileTreeOperations.resolvedPathForContainment(baseDirectory), isDirectory: true)
            .appendingPathComponent("persistent-terminals", isDirectory: true)
    }

    public func namespaceID() throws -> UUID {
        try withLock { try loadNamespace().id }
    }

    public func record(for reference: PersistentTerminalReference) throws -> PersistentTerminalRecord? {
        try withLock {
            try validate(reference)
            return try readRecord(reference)
        }
    }

    public func allRecords() throws -> [PersistentTerminalRecord] {
        try withLock {
            let namespace = try loadNamespace()
            let urls = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent.hasPrefix("leaf-") && $0.pathExtension == "json" }
            guard urls.count <= 4096 else { throw PersistentTerminalError.unavailable("Слишком большой реестр терминалов.") }
            return try urls.sorted { $0.path < $1.path }.map { url in
                let record: PersistentTerminalRecord = try readJSON(at: url)
                guard record.reference.isValid, record.reference.namespaceID == namespace.id,
                      recordURL(record.reference).lastPathComponent == url.lastPathComponent else {
                    throw PersistentTerminalError.invalidReference
                }
                return record
            }
        }
    }

    func save(_ record: PersistentTerminalRecord) throws {
        try withLock {
            try validate(record.reference)
            try writeJSON(record, to: recordURL(record.reference))
        }
    }

    func update<T>(_ reference: PersistentTerminalReference,
                   _ body: (inout PersistentTerminalRecord?) throws -> T) throws -> T {
        try withLock {
            try validate(reference)
            var record = try readRecord(reference)
            let result = try body(&record)
            if let record {
                guard record.reference == reference else { throw PersistentTerminalError.invalidReference }
                try writeJSON(record, to: recordURL(reference))
            } else if try privateFileExists(recordURL(reference)) {
                try FileManager.default.removeItem(at: recordURL(reference))
            }
            return result
        }
    }

    private struct Namespace: Codable {
        var formatVersion = 1
        var id: UUID
        var uid: UInt32
    }

    private func loadNamespace() throws -> Namespace {
        let url = directory.appendingPathComponent("namespace.json")
        if try privateFileExists(url) {
            let value: Namespace = try readJSON(at: url)
            guard value.formatVersion == 1, value.uid == geteuid() else { throw PersistentTerminalError.wrongNamespace }
            return value
        }
        let value = Namespace(id: UUID(), uid: geteuid())
        try writeJSON(value, to: url)
        return value
    }

    func validate(_ reference: PersistentTerminalReference) throws {
        guard reference.isValid else { throw PersistentTerminalError.invalidReference }
        guard reference.namespaceID == (try loadNamespace()).id else { throw PersistentTerminalError.wrongNamespace }
    }

    private func recordURL(_ reference: PersistentTerminalReference) -> URL {
        directory.appendingPathComponent("leaf-\(reference.leafID.uuidString)-\(reference.generationID.uuidString).json")
    }

    func readRecord(_ reference: PersistentTerminalReference) throws -> PersistentTerminalRecord? {
        let url = recordURL(reference)
        guard try privateFileExists(url) else { return nil }
        let record: PersistentTerminalRecord = try readJSON(at: url)
        guard record.reference == reference else { throw PersistentTerminalError.invalidReference }
        return record
    }

    func readJSON<T: Decodable>(at url: URL) throws -> T {
        guard try privateFileExists(url) else { throw PersistentTerminalError.io("Запись сессии исчезла.") }
        let data = try Data(contentsOf: url, options: [.mappedIfSafe])
        guard data.count <= 1_048_576 else { throw PersistentTerminalError.io("Запись сессии слишком большая.") }
        return try JSONDecoder().decode(T.self, from: data)
    }

    func writeJSON<T: Encodable>(_ value: T, to url: URL) throws {
        _ = try privateFileExists(url)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(value)
        guard data.count <= 1_048_576 else { throw PersistentTerminalError.io("Запись сессии слишком большая.") }
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        guard try Data(contentsOf: url) == data else { throw PersistentTerminalError.io("Не удалось проверить запись сессии.") }
    }

    func privateFileExists(_ url: URL) throws -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            if errno == ENOENT { return false }
            throw PersistentTerminalError.unsafePath(url.path)
        }
        guard info.st_uid == geteuid(), (info.st_mode & S_IFMT) == S_IFREG,
              (info.st_mode & 0o077) == 0, info.st_size <= 1_048_576 else {
            throw PersistentTerminalError.unsafePath(url.path)
        }
        return true
    }

    func withLock<T>(_ body: () throws -> T) throws -> T {
        guard !directory.path.utf8.contains(0) else { throw PersistentTerminalError.unsafePath(directory.path) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        var info = stat()
        guard lstat(directory.path, &info) == 0, info.st_uid == geteuid(),
              (info.st_mode & S_IFMT) == S_IFDIR, (info.st_mode & 0o077) == 0 else {
            throw PersistentTerminalError.unsafePath(directory.path)
        }
        let path = directory.appendingPathComponent(".lock").path
        let fd = Darwin.open(path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, mode_t(0o600))
        guard fd >= 0 else { throw PersistentTerminalError.unsafePath(path) }
        defer { Darwin.close(fd) }
        guard fstat(fd, &info) == 0, info.st_uid == geteuid(), (info.st_mode & S_IFMT) == S_IFREG,
              (info.st_mode & 0o077) == 0 else { throw PersistentTerminalError.unsafePath(path) }
        let deadline = ProcessInfo.processInfo.systemUptime + 0.5
        while terminalFlock(fd, LOCK_EX | LOCK_NB) != 0 {
            guard (errno == EWOULDBLOCK || errno == EINTR), ProcessInfo.processInfo.systemUptime < deadline else {
                throw PersistentTerminalError.lockBusy
            }
            usleep(10_000)
        }
        defer { _ = terminalFlock(fd, LOCK_UN) }
        return try body()
    }
}
