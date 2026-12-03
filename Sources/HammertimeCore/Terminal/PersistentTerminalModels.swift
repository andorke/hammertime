import Darwin
import Foundation

public struct PersistentTerminalReference: Codable, Equatable, Hashable, Sendable {
    public var formatVersion: Int
    public var namespaceID: UUID
    public var runtimeID: String
    public var leafID: UUID
    public var generationID: UUID

    public init(namespaceID: UUID, runtimeID: String, leafID: UUID,
                generationID: UUID = UUID(), formatVersion: Int = 1) {
        self.formatVersion = formatVersion
        self.namespaceID = namespaceID
        self.runtimeID = runtimeID
        self.leafID = leafID
        self.generationID = generationID
    }

    public var backendSessionName: String {
        "ht-\(leafID.uuidString.lowercased())-\(generationID.uuidString.lowercased())"
    }

    public var isValid: Bool {
        formatVersion == 1 && Self.isValidRuntimeID(runtimeID)
    }

    public static func isValidRuntimeID(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 80 && value != "." && value != ".."
            && value.utf8.allSatisfy {
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
                    || $0 == 45 || $0 == 46 || $0 == 95
            }
    }
}

public struct TerminalLeafSnapshot: Codable, Equatable, Sendable {
    public var workingDirectoryPath: String
    public var title: String?
    public var agentKind: RadarAgentKind?
    public var resumeSessionID: String?
    public var persistentReference: PersistentTerminalReference?

    public init(workingDirectoryPath: String, title: String? = nil, agentKind: RadarAgentKind? = nil,
                resumeSessionID: String? = nil, persistentReference: PersistentTerminalReference? = nil) {
        self.workingDirectoryPath = workingDirectoryPath
        self.title = title
        self.agentKind = agentKind
        self.resumeSessionID = resumeSessionID
        self.persistentReference = persistentReference
    }
}

public enum TerminalProcessStatus: Equatable, Sendable {
    case alive
    case gone
    case unknown
}

public struct TerminalProcessIdentity: Codable, Equatable, Hashable, Sendable {
    public var pid: Int32
    public var uid: UInt32
    public var startSeconds: UInt64
    public var startMicroseconds: UInt64

    public init(pid: Int32, uid: UInt32, startSeconds: UInt64, startMicroseconds: UInt64) {
        self.pid = pid
        self.uid = uid
        self.startSeconds = startSeconds
        self.startMicroseconds = startMicroseconds
    }

    public static func read(pid: Int32) -> Self? {
        guard let info = processInfo(pid), info.pbi_status != SZOMB else { return nil }
        return Self(pid: pid, uid: info.pbi_uid, startSeconds: info.pbi_start_tvsec,
                    startMicroseconds: info.pbi_start_tvusec)
    }

    public var status: TerminalProcessStatus {
        guard pid > 0 else { return .gone }
        if let info = Self.processInfo(pid) {
            return info.pbi_status != SZOMB && info.pbi_uid == uid
                && info.pbi_start_tvsec == startSeconds && info.pbi_start_tvusec == startMicroseconds
                ? .alive : .gone
        }
        // A failed inspection is not evidence that an owner has exited.
        return Darwin.kill(pid, 0) == -1 && errno == ESRCH ? .gone : .unknown
    }

    private static func processInfo(_ pid: Int32) -> proc_bsdinfo? {
        guard pid > 0 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return info
    }
}

public struct PersistentTerminalOwner: Codable, Equatable, Hashable, Sendable {
    public var instanceID: UUID
    public var process: TerminalProcessIdentity
    public var bundleID: String

    public init(instanceID: UUID, process: TerminalProcessIdentity, bundleID: String) {
        self.instanceID = instanceID
        self.process = process
        self.bundleID = bundleID
    }
}

public struct PersistentTerminalHandoff: Codable, Equatable, Sendable {
    public var transactionID: UUID
    public var token: UUID
    public var targetBuild: String

    public init(transactionID: UUID, token: UUID, targetBuild: String) {
        self.transactionID = transactionID
        self.token = token
        self.targetBuild = targetBuild
    }
}

public enum PersistentTerminalState: String, Codable, Sendable {
    case starting
    case running
    case exited
    case unknown
}

public struct PersistentTerminalRecord: Codable, Equatable, Sendable {
    public var reference: PersistentTerminalReference
    public var sessionID: UUID
    public var tabID: UUID
    public var workspaceID: UUID
    public var workingDirectoryPath: String
    public var title: String?
    public var state: PersistentTerminalState
    public var owner: PersistentTerminalOwner?
    public var client: TerminalProcessIdentity?
    public var shell: TerminalProcessIdentity?
    public var handoff: PersistentTerminalHandoff?
    public var ownershipRevision: UInt64
    public var createdAt: Date

    public init(reference: PersistentTerminalReference, sessionID: UUID, tabID: UUID, workspaceID: UUID,
                workingDirectoryPath: String, title: String? = nil, state: PersistentTerminalState = .starting,
                owner: PersistentTerminalOwner? = nil, client: TerminalProcessIdentity? = nil,
                shell: TerminalProcessIdentity? = nil, handoff: PersistentTerminalHandoff? = nil,
                ownershipRevision: UInt64 = 0, createdAt: Date = Date()) {
        self.reference = reference
        self.sessionID = sessionID
        self.tabID = tabID
        self.workspaceID = workspaceID
        self.workingDirectoryPath = workingDirectoryPath
        self.title = title
        self.state = state
        self.owner = owner
        self.client = client
        self.shell = shell
        self.handoff = handoff
        self.ownershipRevision = ownershipRevision
        self.createdAt = createdAt
    }
}

public enum PersistentTerminalAvailability: Equatable, Sendable {
    case available
    case missing
    case occupied(instanceID: UUID)
    case unknown(String)
    case incompatible(String)
}

public enum PersistentTerminalRestoreDecision: Equatable, Sendable {
    case reconnect
    case prompt
    case restoreLegacy
    case showOwner
    case unavailable

    public static func resolve(_ availability: PersistentTerminalAvailability, mode: SessionRestoreMode,
                               preservePlaceholder: Bool = false) -> Self {
        if preservePlaceholder { return .prompt }
        switch availability {
        case .available: return .reconnect
        case .missing: return mode == .auto ? .restoreLegacy : .prompt
        case .occupied: return .showOwner
        case .unknown, .incompatible: return .unavailable
        }
    }
}

public enum PersistentTerminalError: Error, Equatable, LocalizedError, Sendable {
    case invalidReference
    case wrongNamespace
    case unsafePath(String)
    case incompatible(String)
    case unavailable(String)
    case occupied(UUID)
    case ownershipChanged
    case lockBusy
    case io(String)

    public var errorDescription: String? {
        switch self {
        case .invalidReference: return "Повреждена ссылка на терминальную сессию."
        case .wrongNamespace: return "Сессия принадлежит другому хранилищу."
        case .unsafePath(let path): return "Недопустимый путь или права доступа: \(path)"
        case .incompatible(let reason), .unavailable(let reason), .io(let reason): return reason
        case .occupied: return "Терминал уже открыт в другом окне Hammertime."
        case .ownershipChanged: return "Владелец терминала изменился. Повторите подключение."
        case .lockBusy: return "Хранилище сессий занято. Повторите действие."
        }
    }
}
