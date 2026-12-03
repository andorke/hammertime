import Foundation

public enum RadarAgentKind: String, Sendable, Equatable, Hashable, CaseIterable, Codable {
    case agy
    case codex
    case claude
    case opencode
    case genericCLI

    public var displayName: String {
        switch self {
        case .agy: return "Antigravity"
        case .codex: return "Codex"
        case .claude: return "Claude"
        case .opencode: return "OpenCode"
        case .genericCLI: return "CLI"
        }
    }

    public var shortTag: String {
        switch self {
        case .agy: return "agy"
        case .codex: return "codex"
        case .claude: return "claude"
        case .opencode: return "opencode"
        case .genericCLI: return "cli"
        }
    }

    public var supportsResume: Bool {
        self != .genericCLI
    }
}

public enum RadarSessionOrigin: Sendable, Equatable, Hashable {
    /// Background / non-focused terminal tab already alive inside Hammertime.
    case hammertimeBackground(workspaceID: UUID, tabID: UUID)
    /// Live CLI process running in another terminal / IDE on this Mac.
    case externalProcess(pid: Int32, tty: String?, parentAppName: String?, parentBundleID: String?)
    /// Recently updated session persisted in an agent's local store with no live process.
    case recentHistory(storeName: String)
    /// A shell retained by the terminal backend, including after its GUI exits.
    case persistentTerminal(reference: PersistentTerminalReference, owner: PersistentTerminalOwner?)

    public var isExternalOrHistory: Bool {
        switch self {
        case .hammertimeBackground:
            return false
        case .externalProcess, .recentHistory, .persistentTerminal:
            return true
        }
    }

    public var isLiveExternalProcess: Bool {
        if case .externalProcess = self { return true }
        return false
    }

    public var shortBadge: String {
        switch self {
        case .hammertimeBackground:
            return "Фон HT"
        case .externalProcess(_, _, let parentAppName, let parentBundleID):
            if let bundle = parentBundleID?.lowercased() {
                if bundle.hasSuffix(".dev") && bundle.contains("hammertime") { return "HT Dev" }
                if bundle.contains("hammertime") { return "HT" }
            }
            guard let name = parentAppName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
                return "Снаружи"
            }
            let lower = name.lowercased()
            if lower.contains("hammertime") {
                return lower.contains("dev") ? "HT Dev" : "HT"
            }
            if lower.contains("android studio") { return "AS" }
            if lower.contains("visual studio code") || lower == "code" || lower.contains("cursor") {
                return lower.contains("cursor") ? "Cursor" : "VSC"
            }
            if lower.contains("warp") { return "Warp" }
            if lower.contains("ghostty") { return "Ghostty" }
            if lower.contains("iterm") { return "iTerm" }
            if lower.contains("terminal") { return "Term" }
            if lower.contains("kitty") { return "Kitty" }
            if lower.contains("alacritty") { return "Alacritty" }
            if lower.contains("zed") { return "Zed" }
            if lower.contains("xcode") { return "Xcode" }
            return String(name.prefix(10))
        case .recentHistory:
            return "История"
        case .persistentTerminal(_, let owner):
            return owner == nil ? "Живой HT" : (owner!.bundleID.hasSuffix(".dev") ? "HT Dev" : "HT")
        }
    }

    public var fullSourceDescription: String {
        switch self {
        case .hammertimeBackground:
            return "Внутри Hammertime (не в фокусе)"
        case .externalProcess(let pid, let tty, let parentAppName, _):
            var parts: [String] = []
            if let parentAppName, !parentAppName.isEmpty {
                parts.append(parentAppName)
            } else {
                parts.append("Внешний терминал")
            }
            if let tty, !tty.isEmpty {
                parts.append(tty)
            }
            parts.append("PID \(pid)")
            return parts.joined(separator: " · ")
        case .recentHistory(let storeName):
            return "Недавняя сессия (\(storeName))"
        case .persistentTerminal(_, let owner):
            return owner == nil ? "Работающий терминал без открытого окна" : "Терминал другого экземпляра Hammertime"
        }
    }
}

public enum RadarSessionStatus: Int, Codable, Sendable, Equatable, Hashable, Comparable {
    case needsInput = 0
    case error = 1
    case working = 2
    case idle = 3
    case recent = 4

    public static func < (lhs: RadarSessionStatus, rhs: RadarSessionStatus) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public var russianLabel: String {
        switch self {
        case .needsInput: return "Ждёт ответ"
        case .error: return "Ошибка"
        case .working: return "Дубасит сейчас"
        case .idle: return "Ждёт задачу"
        case .recent: return "Недавняя"
        }
    }
}

public struct RadarSessionItem: Identifiable, Sendable, Equatable {
    public let id: String
    public let agentKind: RadarAgentKind
    public let origin: RadarSessionOrigin
    public let status: RadarSessionStatus
    public let title: String
    public let statusDetail: String
    public let previewText: String?
    public let workingDirectory: URL
    public let matchedWorkspaceID: UUID?
    public let matchedWorkspaceName: String?
    public let branchName: String?
    public let sessionID: String?
    public let commandSummary: String?
    public let lastActivityAt: Date

    public init(
        id: String,
        agentKind: RadarAgentKind,
        origin: RadarSessionOrigin,
        status: RadarSessionStatus,
        title: String,
        statusDetail: String,
        previewText: String? = nil,
        workingDirectory: URL,
        matchedWorkspaceID: UUID? = nil,
        matchedWorkspaceName: String? = nil,
        branchName: String? = nil,
        sessionID: String? = nil,
        commandSummary: String? = nil,
        lastActivityAt: Date = Date()
    ) {
        self.id = id
        self.agentKind = agentKind
        self.origin = origin
        self.status = status
        self.title = title
        self.statusDetail = statusDetail
        self.previewText = previewText
        self.workingDirectory = workingDirectory.standardizedFileURL
        self.matchedWorkspaceID = matchedWorkspaceID
        self.matchedWorkspaceName = matchedWorkspaceName
        self.branchName = branchName
        self.sessionID = sessionID
        self.commandSummary = commandSummary
        self.lastActivityAt = lastActivityAt
    }

    public var resumeCommand: String? {
        if case .persistentTerminal = origin { return nil }
        return SessionRadarResumeCommandBuilder.buildCommand(agentKind: agentKind, sessionID: sessionID)
    }

    public var canContinueInHammertime: Bool {
        switch origin {
        case .hammertimeBackground:
            return true
        case .externalProcess, .recentHistory, .persistentTerminal:
            return true
        }
    }

    public var primaryActionTitle: String {
        switch origin {
        case .hammertimeBackground:
            return "Перейти"
        case .externalProcess:
            return resumeCommand != nil ? "Подхватить" : "Терминал"
        case .recentHistory:
            return "Продолжить"
        case .persistentTerminal(_, let owner):
            return owner == nil ? "Подключиться" : "Перейти"
        }
    }

    /// Title stripped of redundant leading `"agy · "` / `"codex · "` prefix when the agent tag
    /// is already rendered separately as a badge/subtitle in narrow sidebar rows.
    public var compactDisplayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = "\(agentKind.shortTag) · "
        if trimmed.lowercased().hasPrefix(prefix.lowercased()) {
            let stripped = String(trimmed.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !stripped.isEmpty {
                return stripped
            }
        }
        return trimmed
    }
}

public struct RadarWorkspaceTarget: Sendable, Equatable {
    public let id: UUID
    public let name: String
    public let rootURL: URL
    public let additionalRootURLs: [URL]

    public init(id: UUID, name: String, rootURL: URL, additionalRootURLs: [URL] = []) {
        self.id = id
        self.name = name
        self.rootURL = rootURL.standardizedFileURL
        self.additionalRootURLs = additionalRootURLs.map(\.standardizedFileURL)
    }
}

public struct RadarInternalTerminalSnapshot: Sendable, Equatable {
    public let persistentReference: PersistentTerminalReference?
    public let workspaceID: UUID
    public let workspaceName: String
    public let tabID: UUID
    public let title: String
    public let statusText: String
    public let severity: TerminalBadgeSeverity
    public let workingDirectory: URL
    public let branchName: String?
    public let isFocused: Bool
    public let agentKind: RadarAgentKind
    public let resumeSessionID: String?
    public let lastActivityAt: Date

    public init(
        workspaceID: UUID,
        workspaceName: String,
        tabID: UUID,
        title: String,
        statusText: String,
        severity: TerminalBadgeSeverity,
        workingDirectory: URL,
        branchName: String?,
        isFocused: Bool,
        agentKind: RadarAgentKind,
        resumeSessionID: String? = nil,
        lastActivityAt: Date,
        persistentReference: PersistentTerminalReference? = nil
    ) {
        self.workspaceID = workspaceID
        self.workspaceName = workspaceName
        self.tabID = tabID
        self.title = title
        self.statusText = statusText
        self.severity = severity
        self.workingDirectory = workingDirectory.standardizedFileURL
        self.branchName = branchName
        self.isFocused = isFocused
        self.agentKind = agentKind
        self.resumeSessionID = resumeSessionID
        self.lastActivityAt = lastActivityAt
        self.persistentReference = persistentReference
    }
}

public struct SessionRadarSnapshot: Sendable, Equatable {
    public let scannedAt: Date
    public let items: [RadarSessionItem]
    public let diagnostic: String?

    public init(scannedAt: Date = Date(), items: [RadarSessionItem] = [], diagnostic: String? = nil) {
        self.scannedAt = scannedAt
        self.items = items
        self.diagnostic = diagnostic
    }

    public var externalAndRecentItems: [RadarSessionItem] {
        items.filter { $0.origin.isExternalOrHistory }
    }

    public var unmatchedExternalAndRecentItems: [RadarSessionItem] {
        items.filter { $0.origin.isExternalOrHistory && $0.matchedWorkspaceID == nil }
    }

    public var liveWorkingCount: Int {
        items.filter { $0.status == .working }.count
    }

    public var attentionCount: Int {
        items.filter { $0.status == .needsInput || $0.status == .error }.count
    }

    public var liveExternalCount: Int {
        items.filter { $0.origin.isLiveExternalProcess }.count
    }

    public func externalItems(forWorkspaceID workspaceID: UUID) -> [RadarSessionItem] {
        items.filter { $0.origin.isExternalOrHistory && $0.matchedWorkspaceID == workspaceID }
    }
}

public enum SessionRadarResumeCommandBuilder {
    /// Validates an agent session ID to prevent shell/control injection.
    public static func isValidSessionID(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 128 else { return false }
        return trimmed.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            // Printable ASCII without whitespace, quotes, or shell metacharacters
            return (v >= 0x30 && v <= 0x39) // 0-9
                || (v >= 0x41 && v <= 0x5A) // A-Z
                || (v >= 0x61 && v <= 0x7A) // a-z
                || v == 0x2D // -
                || v == 0x5F // _
                || v == 0x2E // .
                || v == 0x3A // :
        }
    }

    /// Builds a safely quoted shell command to resume a CLI agent session inside Hammertime.
    public static func buildCommand(agentKind: RadarAgentKind, sessionID: String?) -> String? {
        guard agentKind.supportsResume else { return nil }
        guard let raw = sessionID?.trimmingCharacters(in: .whitespacesAndNewlines),
              isValidSessionID(raw) else {
            return nil
        }
        let quoted = PluginActionService.shellQuote(raw)
        switch agentKind {
        case .agy:
            return "agy --conversation \(quoted)"
        case .codex:
            return "codex resume \(quoted)"
        case .claude:
            return "claude --resume \(quoted)"
        case .opencode:
            return "opencode -s \(quoted)"
        case .genericCLI:
            return nil
        }
    }
}
