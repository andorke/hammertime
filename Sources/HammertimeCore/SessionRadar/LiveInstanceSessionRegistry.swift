import Darwin
import Foundation

public struct LivePublishedTerminal: Codable, Equatable, Sendable {
    public let persistentReferences: [UUID: PersistentTerminalReference]?
    public let tabID: UUID
    public let workspaceID: UUID
    public let workspaceName: String
    public let workspaceRootPath: String
    public let title: String
    public let manualTitle: String?
    public let workingDirectoryPath: String
    public let branchName: String?
    public let isWorktree: Bool
    public let agentKind: RadarAgentKind
    public let resumeSessionID: String?
    public let summary: String?
    public let status: RadarSessionStatus
    public let lastActivityAt: Date
    public let isPendingRestore: Bool

    public init(
        tabID: UUID,
        workspaceID: UUID,
        workspaceName: String,
        workspaceRootPath: String,
        title: String,
        manualTitle: String? = nil,
        workingDirectoryPath: String,
        branchName: String? = nil,
        isWorktree: Bool = false,
        agentKind: RadarAgentKind,
        resumeSessionID: String? = nil,
        summary: String? = nil,
        status: RadarSessionStatus,
        lastActivityAt: Date,
        isPendingRestore: Bool = false,
        persistentReferences: [UUID: PersistentTerminalReference]? = nil
    ) {
        self.tabID = tabID
        self.workspaceID = workspaceID
        self.workspaceName = workspaceName
        self.workspaceRootPath = workspaceRootPath
        self.title = title
        self.manualTitle = manualTitle
        self.workingDirectoryPath = workingDirectoryPath
        self.branchName = branchName
        self.isWorktree = isWorktree
        self.agentKind = agentKind
        self.resumeSessionID = resumeSessionID
        self.summary = summary
        self.status = status
        self.lastActivityAt = lastActivityAt
        self.isPendingRestore = isPendingRestore
        self.persistentReferences = persistentReferences
    }

    public var effectiveDisplayTitle: String {
        if let manual = manualTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !manual.isEmpty {
            return manual
        }
        if let formatted = SessionTitleFormatter.format(summary, maxLength: 46) {
            return formatted
        }
        return title
    }
}

public struct LiveInstanceManifest: Codable, Equatable, Sendable {
    public let pid: Int32
    public let uid: UInt32
    public let appDisplayName: String
    public let bundleIdentifier: String?
    public let isDevMode: Bool
    public let updatedAt: Date
    public let terminals: [LivePublishedTerminal]
    public let instanceID: UUID?
    public let processIdentity: TerminalProcessIdentity?
    public let persistentTerminalProtocol: Int?
    public let bundlePath: String?
    public let updateSocketPath: String?
    public let updateProtocol: Int?

    public init(
        pid: Int32,
        uid: UInt32 = UInt32(geteuid()),
        appDisplayName: String,
        bundleIdentifier: String?,
        isDevMode: Bool,
        updatedAt: Date = Date(),
        terminals: [LivePublishedTerminal],
        instanceID: UUID? = nil,
        processIdentity: TerminalProcessIdentity? = nil,
        persistentTerminalProtocol: Int? = nil,
        bundlePath: String? = nil, updateSocketPath: String? = nil, updateProtocol: Int? = nil
    ) {
        self.pid = pid
        self.uid = uid
        self.appDisplayName = appDisplayName
        self.bundleIdentifier = bundleIdentifier
        self.isDevMode = isDevMode
        self.updatedAt = updatedAt
        self.terminals = terminals
        self.instanceID = instanceID
        self.processIdentity = processIdentity
        self.persistentTerminalProtocol = persistentTerminalProtocol
        self.bundlePath = bundlePath
        self.updateSocketPath = updateSocketPath
        self.updateProtocol = updateProtocol
    }
}

/// Publishes and reads lightweight atomic per-PID manifests under
/// `~/Library/Application Support/Hammertime/live-instances/pid-<pid>.json` so parallel
/// Hammertime Dev and Release instances see each other's custom terminal names, worktree branches,
/// and agent `resumeSessionID`s cleanly.
public final class LiveInstanceSessionRegistry: Sendable {
    public let baseDirectory: URL

    public var liveInstancesDirectory: URL {
        baseDirectory.appendingPathComponent("live-instances", isDirectory: true)
    }

    public convenience init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        self.init(baseDirectory: appSupport.appendingPathComponent("Hammertime", isDirectory: true))
    }

    public init(baseDirectory: URL) {
        self.baseDirectory = baseDirectory.standardizedFileURL
    }

    public func manifestURL(forPID pid: Int32) -> URL {
        liveInstancesDirectory.appendingPathComponent("pid-\(pid).json", isDirectory: false)
    }

    public func publish(_ manifest: LiveInstanceManifest) throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: liveInstancesDirectory.path) {
            try fm.createDirectory(
                at: liveInstancesDirectory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        }
        let data = try Self.makeEncoder().encode(manifest)
        try data.write(to: manifestURL(forPID: manifest.pid), options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: manifestURL(forPID: manifest.pid).path)
    }

    public func remove(pid: Int32) {
        let url = manifestURL(forPID: pid)
        try? FileManager.default.removeItem(at: url)
    }

    public func readPeerManifests(
        excludingPID: Int32 = getpid(),
        currentUID: uid_t = geteuid(),
        isAlive: (Int32) -> Bool = MacOSProcessScanner.isProcessAlive,
        pruneStale: Bool = true
    ) -> [LiveInstanceManifest] {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: liveInstancesDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let decoder = Self.makeDecoder()
        var peers: [LiveInstanceManifest] = []
        for url in urls where url.pathExtension == "json" && url.lastPathComponent.hasPrefix("pid-") {
            guard let data = try? Data(contentsOf: url),
                  let manifest = try? decoder.decode(LiveInstanceManifest.self, from: data) else {
                let pid = Int32(url.deletingPathExtension().lastPathComponent.dropFirst(4))
                if pruneStale, pid == nil || !isAlive(pid!) {
                    try? fm.removeItem(at: url)
                }
                continue
            }
            guard manifest.pid != excludingPID else { continue }
            guard manifest.uid == UInt32(currentUID) else { continue }
            guard isAlive(manifest.pid) else {
                if pruneStale {
                    try? fm.removeItem(at: url)
                }
                continue
            }
            peers.append(manifest)
        }

        return peers.sorted {
            if $0.updatedAt != $1.updatedAt {
                return $0.updatedAt > $1.updatedAt
            }
            return $0.pid < $1.pid
        }
    }

    /// A separate fail-closed check: display-oriented peer discovery may skip bad
    /// files, but enabling a new persistence protocol must not ignore a live writer.
    public func requirePersistentTerminalWriters(excludingPID: Int32 = getpid(), additionalWriterPIDs: [Int32] = []) throws {
        for pid in additionalWriterPIDs where pid > 0 && pid != excludingPID {
            if Darwin.kill(pid, 0) == -1 && errno == ESRCH { continue }
            guard FileManager.default.fileExists(atPath: manifestURL(forPID: pid).path) else {
                throw PersistentTerminalError.incompatible("Открыт экземпляр Hammertime без сведений о формате сессий (PID \(pid)).")
            }
        }
        guard FileManager.default.fileExists(atPath: liveInstancesDirectory.path) else { return }
        let urls = try FileManager.default.contentsOfDirectory(at: liveInstancesDirectory, includingPropertiesForKeys: nil)
        guard urls.count <= 4096 else { throw PersistentTerminalError.unavailable("Не удалось проверить экземпляры Hammertime.") }
        for url in urls where url.pathExtension == "json" && url.lastPathComponent.hasPrefix("pid-") {
            let rawPID = url.deletingPathExtension().lastPathComponent.dropFirst(4)
            guard let pid = Int32(rawPID), pid != excludingPID, pid > 0 else { continue }
            if Darwin.kill(pid, 0) == -1 && errno == ESRCH { continue }
            var info = stat()
            guard lstat(url.path, &info) == 0, info.st_uid == geteuid(), (info.st_mode & S_IFMT) == S_IFREG,
                  info.st_size <= 1_048_576,
                  let manifest = try? Self.makeDecoder().decode(LiveInstanceManifest.self, from: Data(contentsOf: url)),
                  manifest.pid == pid, manifest.uid == geteuid(), manifest.instanceID != nil,
                  let identity = manifest.processIdentity, identity.pid == pid, identity.uid == geteuid() else {
                throw PersistentTerminalError.incompatible("Открыт экземпляр Hammertime с неизвестным форматом сессий (PID \(pid)).")
            }
            if identity.status == .gone { continue }
            guard identity.status == .alive, manifest.persistentTerminalProtocol == 1 else {
                throw PersistentTerminalError.incompatible("Открытый экземпляр Hammertime не поддерживает устойчивые сессии (PID \(pid)).")
            }
        }
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
