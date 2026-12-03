import Darwin
import Foundation

public struct AppBundleUpdateIdentity: Equatable, Sendable {
    public var path: String
    public var identifier: String
    public var build: String
    public var updateProtocol: Int?
    public var teamIdentifier: String?
}

/// Local bundle installation. Never downloads, kills a GUI, or touches terminal runtimes.
public enum AppBundleUpdateService {
    public static func inspect(_ url: URL, requireUpdateProtocol: Bool = true) async throws -> AppBundleUpdateIdentity {
        let url = url.standardizedFileURL
        var info = stat()
        guard url.path.hasPrefix("/"), url.pathExtension == "app", lstat(url.path, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFDIR else { throw PersistentTerminalError.unsafePath(url.path) }
        let canonical = url.resolvingSymlinksInPath()
        let data = try Data(contentsOf: canonical.appendingPathComponent("Contents/Info.plist"))
        guard let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let identifier = plist["CFBundleIdentifier"] as? String,
              ["dev.hammertime.app", "dev.hammertime.app.dev"].contains(identifier),
              let build = plist["CFBundleVersion"] as? String, UInt64(build) != nil,
              plist["CFBundleExecutable"] as? String == "HammertimeApp",
              let minimumOS = plist["LSMinimumSystemVersion"] as? String,
              minimumOS.compare(Self.currentOS, options: .numeric) != .orderedDescending else {
            throw PersistentTerminalError.incompatible("Неподходящий бандл, номер сборки или версия macOS.")
        }
        let protocolVersion = plist["HammertimeUpdateProtocol"] as? Int
        guard !requireUpdateProtocol || (protocolVersion == 1 && plist["HammertimeCheckpointVersion"] as? Int == 1) else {
            throw PersistentTerminalError.incompatible("Сборка не поддерживает сохранение работы при обновлении.")
        }
        _ = try await checked("/usr/bin/codesign", ["--verify", "--deep", "--strict", canonical.path], timeout: 30)
        #if arch(arm64)
        let architecture = "arm64"
        #else
        let architecture = "x86_64"
        #endif
        _ = try await checked("/usr/bin/lipo", [canonical.appendingPathComponent("Contents/MacOS/HammertimeApp").path, "-verify_arch", architecture])
        let signature = try await checked("/usr/bin/codesign", ["-dv", "--verbose=4", canonical.path])
        let team = signature.split(separator: "\n").first { $0.hasPrefix("TeamIdentifier=") }
            .map { String($0.dropFirst("TeamIdentifier=".count)) }.flatMap { $0 == "not set" ? nil : $0 }
        return AppBundleUpdateIdentity(path: canonical.path, identifier: identifier, build: build,
                                       updateProtocol: protocolVersion, teamIdentifier: team)
    }

    public static func prepare(bundle: URL, target: URL, store: UpdateCheckpointStore,
                               registry: LiveInstanceSessionRegistry) async throws -> AppUpdateTransaction {
        let candidate = try await inspect(bundle)
        let fm = FileManager.default
        let target = target.standardizedFileURL
        let parent = target.deletingLastPathComponent().resolvingSymlinksInPath()
        guard target.pathExtension == "app", parent.path != "/", fm.isWritableFile(atPath: parent.path) else {
            throw PersistentTerminalError.unavailable("Нет прав на каталог установки: \(parent.path)")
        }
        let destination = parent.appendingPathComponent(target.lastPathComponent)
        let exists = fm.fileExists(atPath: destination.path)
        let previous = exists ? try await inspect(destination, requireUpdateProtocol: false) : nil
        guard previous?.path != candidate.path,
              previous == nil || previous?.identifier == candidate.identifier,
              previous == nil || UInt64(candidate.build)! > UInt64(previous!.build)!,
              previous?.teamIdentifier == nil || previous?.teamIdentifier == candidate.teamIdentifier else {
            throw PersistentTerminalError.incompatible("Канал, подпись или номер новой сборки не соответствует целевому приложению.")
        }
        let processes = try runningProcesses(in: destination)
        guard processes.count <= 1 else { throw PersistentTerminalError.unavailable("Из целевого бандла запущено несколько процессов. Обновление отложено.") }
        if let process = processes.first {
            let manifests = registry.readPeerManifests(pruneStale: false)
            guard previous?.updateProtocol == 1,
                  manifests.contains(where: { $0.processIdentity == process && $0.bundlePath == destination.path && $0.updateProtocol == 1 && $0.updateSocketPath != nil }) else {
                throw PersistentTerminalError.incompatible("Работает версия без протокола обновления. Завершите её работу и выполните обычный перезапуск; новая сборка сохранена отдельно.")
            }
        }
        let required = try allocatedSize(bundle) + (exists ? allocatedSize(destination) : 0) + 134_217_728
        let free = (try fm.attributesOfFileSystem(forPath: parent.path)[.systemFreeSize] as? NSNumber)?.int64Value ?? 0
        guard free > required else { throw PersistentTerminalError.unavailable("Недостаточно места для новой сборки, резервной копии и несохранённых документов.") }
        let id = UUID()
        let staged = parent.appendingPathComponent(".hammertime-update-\(id).app")
        let backup = parent.appendingPathComponent(".hammertime-backup-\(id).app")
        var transaction = AppUpdateTransaction(id: id, targetPath: destination.path, stagedPath: staged.path,
            backupPath: backup.path, sourceBuild: previous?.build ?? "0", targetBuild: candidate.build, sourceProcess: processes.first)
        try store.reserve(transaction)
        do {
            try fm.copyItem(at: bundle, to: staged)
            let copied = try await inspect(staged)
            guard copied.identifier == candidate.identifier, copied.build == candidate.build,
                  copied.teamIdentifier == candidate.teamIdentifier else { throw PersistentTerminalError.incompatible("Копия сборки изменилась во время подготовки.") }
            let helper = store.transactionDirectory(id).appendingPathComponent("hammer")
            try fm.copyItem(at: staged.appendingPathComponent("Contents/MacOS/hammer"), to: helper)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
            try transaction.advance(to: .verified)
            try store.saveTransaction(transaction)
            return transaction
        } catch {
            transaction.lastError = error.localizedDescription
            try? transaction.advance(to: .cancelled)
            try? store.saveTransaction(transaction)
            // Keep the prepared candidate and journal available for diagnosis.
            throw error
        }
    }

    public static func runningProcesses(in bundle: URL) throws -> [TerminalProcessIdentity] {
        let expected = bundle.resolvingSymlinksInPath().appendingPathComponent("Contents/MacOS/HammertimeApp").path
        let size = proc_listallpids(nil, 0)
        guard size > 0 else { throw PersistentTerminalError.unavailable("Не удалось проверить процессы целевого приложения.") }
        var pids = [Int32](repeating: 0, count: Int(size) + 128)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<Int32>.size))
        guard count > 0, count < pids.count else { throw PersistentTerminalError.unavailable("Список процессов изменился. Повторите обновление.") }
        var result: [TerminalProcessIdentity] = []
        for pid in pids.prefix(Int(count)) where pid > 0 {
            var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
            guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { continue }
            let value = path.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
            let actual = URL(fileURLWithPath: String(decoding: value, as: UTF8.self)).resolvingSymlinksInPath().path
            guard actual == expected else { continue }
            guard let process = TerminalProcessIdentity.read(pid: pid), process.uid == geteuid() else {
                throw PersistentTerminalError.unavailable("Неизвестный владелец целевого приложения.")
            }
            result.append(process)
        }
        return result
    }

    static func checked(_ executable: String, _ arguments: [String], timeout: TimeInterval = 10) async throws -> String {
        let result = try await TerminalControlCommand.run(executable: URL(fileURLWithPath: executable), arguments: arguments, timeout: timeout)
        guard result.exitCode == 0 else {
            let output = result.stderr.isEmpty ? result.stdout : result.stderr
            throw PersistentTerminalError.unavailable(output.isEmpty ? "\(executable): код завершения \(result.exitCode)." : output)
        }
        return result.stdout + result.stderr
    }

    private static var currentOS: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
    }

    private static func allocatedSize(_ url: URL) throws -> Int64 {
        let fm = FileManager.default
        guard let iterator = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey, .isSymbolicLinkKey]) else {
            throw PersistentTerminalError.unsafePath(url.path)
        }
        var result: Int64 = 0
        for case let file as URL in iterator {
            let values = try file.resourceValues(forKeys: [.fileSizeKey, .isSymbolicLinkKey])
            if values.isSymbolicLink == true {
                guard file.resolvingSymlinksInPath().path.hasPrefix(url.resolvingSymlinksInPath().path + "/") else {
                    throw PersistentTerminalError.unsafePath(file.path)
                }
            } else { result += Int64(values.fileSize ?? 0) }
        }
        return result
    }
}
