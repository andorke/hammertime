import Darwin
import Foundation

public struct LivePublishedTerminal: Codable, Equatable, Sendable {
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
        isPendingRestore: Bool = false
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

    public init(
        pid: Int32,
        uid: UInt32 = UInt32(geteuid()),
        appDisplayName: String,
        bundleIdentifier: String?,
        isDevMode: Bool,
        updatedAt: Date = Date(),
        terminals: [LivePublishedTerminal]
    ) {
        self.pid = pid
        self.uid = uid
        self.appDisplayName = appDisplayName
        self.bundleIdentifier = bundleIdentifier
        self.isDevMode = isDevMode
        self.updatedAt = updatedAt
        self.terminals = terminals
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
                if pruneStale {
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
