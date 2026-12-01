import Foundation

public enum TerminalBadgeSeverity: Int, Sendable, Equatable, Comparable {
    case idle = 0
    case done = 1
    case working = 2
    case attention = 3
    case error = 4

    public static func < (lhs: TerminalBadgeSeverity, rhs: TerminalBadgeSeverity) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

public struct TerminalDisplayPresentation: Sendable, Equatable {
    public let primaryTitle: String
    public let tickerText: String?
    public let contextMeta: String?
    public let severity: TerminalBadgeSeverity
    public let isManualTitle: Bool

    public init(
        primaryTitle: String,
        tickerText: String?,
        contextMeta: String?,
        severity: TerminalBadgeSeverity,
        isManualTitle: Bool
    ) {
        self.primaryTitle = primaryTitle
        self.tickerText = tickerText
        self.contextMeta = contextMeta
        self.severity = severity
        self.isManualTitle = isManualTitle
    }
}

public struct WorkspacePodStatusSummary: Sendable, Equatable {
    public let totalTerminals: Int
    public let errorCount: Int
    public let needsInputCount: Int
    public let workingCount: Int
    public let doneCount: Int
    public let highestPriorityTerminal: TerminalWorkItem?

    public init(
        totalTerminals: Int,
        errorCount: Int,
        needsInputCount: Int,
        workingCount: Int,
        doneCount: Int,
        highestPriorityTerminal: TerminalWorkItem?
    ) {
        self.totalTerminals = totalTerminals
        self.errorCount = errorCount
        self.needsInputCount = needsInputCount
        self.workingCount = workingCount
        self.doneCount = doneCount
        self.highestPriorityTerminal = highestPriorityTerminal
    }

    public var attentionCount: Int {
        errorCount + needsInputCount
    }
}

public enum TerminalSmartTitleResolver {
    private static let genericTitles: Set<String> = [
        "terminal",
        "zsh",
        "bash",
        "fish",
        "sh",
        "tmux",
        "claude",
        "claude code",
        "codex",
        "antigravity",
        "agy",
        "opencode",
        "aider",
        "shell",
    ]

    private static let defaultBranches: Set<String> = [
        "main",
        "master",
        "head",
    ]

    public static func severity(for session: TerminalSession) -> TerminalBadgeSeverity {
        switch session.agentState.status {
        case .error:
            return .error
        case .needsInput:
            return .attention
        case .working:
            return .working
        case .done:
            return .done
        case .idle:
            switch session.activity {
            case .bell:
                return .attention
            case .running:
                return .working
            case .idle:
                return .idle
            }
        }
    }

    /// Resolves the 3-layer terminal presentation:
    /// 1) manualTitle -> 2) normalized agent currentTask (<= 48 chars) -> 3) non-default branchName (when title is generic) -> 4) foregroundProcess / title.
    public static func resolve(
        session: TerminalSession,
        branchName: String? = nil,
        workspaceName: String? = nil
    ) -> TerminalDisplayPresentation {
        let sev = severity(for: session)

        // Layer 1: Primary title cascade
        let primaryTitle: String
        let isManual: Bool

        if let manual = sanitizeAndTruncate(session.manualTitle, maxLength: 64) {
            primaryTitle = manual
            isManual = true
        } else if let task = sanitizeAndTruncate(session.agentState.currentTask, maxLength: 48) {
            primaryTitle = task
            isManual = false
        } else if let branch = sanitizeAndTruncate(branchName, maxLength: 40),
                  !defaultBranches.contains(branch.lowercased()),
                  isGenericTitle(session.title) {
            primaryTitle = branch
            isManual = false
        } else if let proc = sanitizeAndTruncate(session.foregroundProcess, maxLength: 40),
                  isGenericTitle(session.title) {
            primaryTitle = proc
            isManual = false
        } else {
            primaryTitle = sanitizeAndTruncate(session.title, maxLength: 48) ?? "Terminal"
            isManual = false
        }

        // Layer 2: Live ticker
        let tickerText: String?
        switch session.agentState.status {
        case .error:
            tickerText = sanitizeAndTruncate(session.agentState.attentionReason, maxLength: 64) ?? "Error"
        case .needsInput:
            tickerText = sanitizeAndTruncate(session.agentState.attentionReason, maxLength: 64) ?? "Needs input"
        case .working:
            if let activeSub = session.agentState.subagents.last(where: { $0.status == .working }) {
                tickerText = sanitizeAndTruncate("Subagent: \(activeSub.name)", maxLength: 64)
            } else if isManual, let task = sanitizeAndTruncate(session.agentState.currentTask, maxLength: 64) {
                tickerText = task
            } else if let proc = sanitizeAndTruncate(session.foregroundProcess, maxLength: 32) {
                tickerText = "Running \(proc)…"
            } else {
                tickerText = "Working…"
            }
        case .done:
            if let duration = formatDuration(session.lastCommandDurationNanos) {
                tickerText = "Done · \(duration)"
            } else {
                tickerText = "Done"
            }
        case .idle:
            if session.activity == .running {
                if let proc = sanitizeAndTruncate(session.foregroundProcess, maxLength: 32) {
                    tickerText = "Running \(proc)…"
                } else {
                    tickerText = "Running…"
                }
            } else if session.activity == .bell {
                tickerText = "Needs attention"
            } else if let exitCode = session.lastExitCode, exitCode != 0 {
                tickerText = "Exit \(exitCode)"
            } else if let duration = formatDuration(session.lastCommandDurationNanos) {
                tickerText = "Last \(duration)"
            } else {
                tickerText = nil
            }
        }

        // Layer 3: Compact context metadata (avoid repeating workspace name when cwd == workspace root)
        var metaParts: [String] = []
        let cleanTitle = sanitizeAndTruncate(session.title, maxLength: 28)
        if let cleanTitle, cleanTitle.lowercased() != primaryTitle.lowercased() {
            metaParts.append(cleanTitle)
        }
        let folder = session.workingDirectory.lastPathComponent
        if !folder.isEmpty,
           folder.lowercased() != workspaceName?.lowercased(),
           folder.lowercased() != primaryTitle.lowercased() {
            metaParts.append(folder)
        }
        if let branch = sanitizeAndTruncate(branchName, maxLength: 24),
           branch.lowercased() != primaryTitle.lowercased() {
            metaParts.append(branch)
        }
        let contextMeta = metaParts.isEmpty ? nil : metaParts.joined(separator: " · ")

        return TerminalDisplayPresentation(
            primaryTitle: primaryTitle,
            tickerText: tickerText,
            contextMeta: contextMeta,
            severity: sev,
            isManualTitle: isManual
        )
    }

    /// Aggregates terminal statuses inside a single workspace pod for collapsed pod chips and priority jump.
    public static func summarizePod(works: [TerminalWorkItem]) -> WorkspacePodStatusSummary {
        var errorCount = 0
        var needsInputCount = 0
        var workingCount = 0
        var doneCount = 0
        var best: (item: TerminalWorkItem, severity: TerminalBadgeSeverity)?

        for item in works {
            let sev = severity(for: item.session)
            switch sev {
            case .error: errorCount += 1
            case .attention: needsInputCount += 1
            case .working: workingCount += 1
            case .done: doneCount += 1
            case .idle: break
            }
            if let existing = best {
                if sev > existing.severity {
                    best = (item, sev)
                }
            } else {
                best = (item, sev)
            }
        }

        return WorkspacePodStatusSummary(
            totalTerminals: works.count,
            errorCount: errorCount,
            needsInputCount: needsInputCount,
            workingCount: workingCount,
            doneCount: doneCount,
            highestPriorityTerminal: best?.item
        )
    }

    private static func isGenericTitle(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed.isEmpty { return true }
        if genericTitles.contains(trimmed) { return true }
        // Match numbered defaults like "zsh 1", "Terminal 2", "Claude Code 2"
        for base in genericTitles {
            if trimmed.hasPrefix(base + " ") {
                let suffix = trimmed.dropFirst(base.count + 1)
                if suffix.allSatisfy(\.isNumber) {
                    return true
                }
            }
        }
        return false
    }

    private static func sanitizeAndTruncate(_ text: String?, maxLength: Int) -> String? {
        guard let text else { return nil }
        let collapsed = text
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !collapsed.isEmpty else { return nil }
        if collapsed.count <= maxLength {
            return collapsed
        }
        return String(collapsed.prefix(max(1, maxLength - 1))) + "…"
    }

    private static func formatDuration(_ nanos: UInt64?) -> String? {
        guard let nanos, nanos >= 1_000_000_000 else { return nil }
        let seconds = Int(nanos / 1_000_000_000)
        if seconds < 60 {
            return "\(seconds)s"
        }
        let minutes = seconds / 60
        let rem = seconds % 60
        return "\(minutes)m \(rem)s"
    }
}
