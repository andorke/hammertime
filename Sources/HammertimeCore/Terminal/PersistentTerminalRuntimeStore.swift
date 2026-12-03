import Darwin
import Foundation

/// Installs content-addressed runtimes outside a replaceable .app. Existing
/// directories are verified and reused, never overwritten or garbage-collected.
public actor PersistentTerminalRuntimeStore {
    public let directory: URL

    public init(baseDirectory: URL) {
        directory = baseDirectory.appendingPathComponent("runtime", isDirectory: true)
    }

    public func install(backendDirectory: URL, helperURL: URL,
                        ghosttyDirectory: URL, terminfoDirectory: URL) async throws -> PersistentTerminalRuntime {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try validateDirectory(directory)
        let staging = directory.appendingPathComponent(".staging-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: staging) }
        _ = try files(in: backendDirectory)
        _ = try files(in: ghosttyDirectory)
        _ = try files(in: terminfoDirectory)
        try FileManager.default.copyItem(at: backendDirectory, to: staging)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: staging.path)
        let temporary = PersistentTerminalRuntime(id: "staging", directory: staging)
        try FileManager.default.copyItem(at: helperURL, to: temporary.helperURL)
        try FileManager.default.copyItem(at: ghosttyDirectory, to: staging.appendingPathComponent("Ghostty"))
        try FileManager.default.copyItem(at: terminfoDirectory, to: staging.appendingPathComponent("terminfo"))
        try PersistentTerminalRuntime.configuration.write(to: temporary.configurationURL, atomically: true, encoding: .utf8)
        try temporary.validate()
        let manifest = Manifest(protocolVersion: 1, files: try await checksums(in: staging))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let manifestURL = staging.appendingPathComponent("manifest.json")
        try encoder.encode(manifest).write(to: manifestURL, options: .atomic)
        let digest = try await hashes([manifestURL])[0]
        let id = "tmux-" + digest.prefix(32)
        let target = directory.appendingPathComponent(id)
        if FileManager.default.fileExists(atPath: target.path) {
            return try await runtime(id: id)
        }
        // rename is atomic. Another installer may win with the same content;
        // in that case verify its copy rather than replacing it.
        do { try FileManager.default.moveItem(at: staging, to: target) }
        catch {
            guard FileManager.default.fileExists(atPath: target.path) else { throw error }
        }
        return try await runtime(id: id)
    }

    public func runtime(id: String) async throws -> PersistentTerminalRuntime {
        guard PersistentTerminalReference.isValidRuntimeID(id) else { throw PersistentTerminalError.invalidReference }
        try validateDirectory(directory)
        let runtime = PersistentTerminalRuntime(id: id, directory: directory.appendingPathComponent(id))
        try runtime.validate()
        let manifestURL = runtime.directory.appendingPathComponent("manifest.json")
        var info = stat()
        guard lstat(manifestURL.path, &info) == 0, info.st_uid == geteuid(),
              (info.st_mode & S_IFMT) == S_IFREG, info.st_size <= 1_048_576 else {
            throw PersistentTerminalError.incompatible("Повреждён манифест runtime \(id).")
        }
        let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: manifestURL))
        guard manifest.protocolVersion == 1, id == "tmux-" + (try await hashes([manifestURL])[0]).prefix(32),
              manifest.files == (try await checksums(in: runtime.directory)) else {
            throw PersistentTerminalError.incompatible("Runtime \(id) изменён или несовместим.")
        }
        return runtime
    }

    private struct Manifest: Codable { var protocolVersion: Int; var files: [String: String] }

    private func validateDirectory(_ url: URL) throws {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_uid == geteuid(),
              (info.st_mode & S_IFMT) == S_IFDIR, (info.st_mode & 0o077) == 0 else {
            throw PersistentTerminalError.unsafePath(url.path)
        }
    }

    private func files(in root: URL) throws -> [String] {
        var info = stat()
        guard lstat(root.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR,
              let enumerator = FileManager.default.enumerator(atPath: root.path) else {
            throw PersistentTerminalError.unsafePath(root.path)
        }
        var names: [String] = []
        var entries = 0
        var bytes: Int64 = 0
        for case let name as String in enumerator {
            entries += 1
            let path = root.appendingPathComponent(name).path
            guard entries <= 512, lstat(path, &info) == 0, (info.st_mode & 0o022) == 0 else {
                throw PersistentTerminalError.unsafePath(path)
            }
            switch info.st_mode & S_IFMT {
            case S_IFDIR: break
            case S_IFREG:
                bytes += info.st_size
                guard bytes <= 268_435_456 else { throw PersistentTerminalError.incompatible("Слишком большой runtime.") }
                if name != "manifest.json" { names.append(name) }
            default: throw PersistentTerminalError.unsafePath(path)
            }
        }
        return names.sorted()
    }

    private func checksums(in root: URL) async throws -> [String: String] {
        let names = try files(in: root)
        let digests = try await hashes(names.map { root.appendingPathComponent($0) })
        return Dictionary(uniqueKeysWithValues: zip(names, digests))
    }

    private func hashes(_ urls: [URL]) async throws -> [String] {
        var digests: [String] = []
        for offset in stride(from: 0, to: urls.count, by: 64) {
            let chunk = Array(urls[offset..<min(offset + 64, urls.count)])
            let result = try await TerminalControlCommand.run(executable: URL(fileURLWithPath: "/usr/bin/shasum"),
                arguments: ["-a", "256", "--"] + chunk.map(\.path), timeout: 15)
            let lines = result.stdout.split(separator: "\n")
            guard result.exitCode == 0, lines.count == chunk.count else {
                throw PersistentTerminalError.incompatible("Не удалось проверить содержимое runtime.")
            }
            for line in lines {
                let digest = String((line.hasPrefix("\\") ? line.dropFirst() : line[...]).prefix(64))
                guard digest.count == 64, digest.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
                    throw PersistentTerminalError.incompatible("Неверная контрольная сумма runtime.")
                }
                digests.append(digest)
            }
        }
        return digests
    }
}
