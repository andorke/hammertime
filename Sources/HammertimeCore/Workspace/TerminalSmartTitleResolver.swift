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
    private enum InferredAgentCue {
        case working
        case attention
        case error
        case ready
    }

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

    private static let shellProcesses: Set<String> = [
        "zsh",
        "-zsh",
        "bash",
        "-bash",
        "fish",
        "-fish",
        "sh",
        "-sh",
        "login",
        "shell",
        "terminal",
    ]

    private static let agentKeywords: [String] = [
        "agy",
        "antigravity",
        "claude",
        "codex",
        "opencode",
        "aider",
    ]

    private static let spinnerCharacters: Set<Character> = Set("⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏⠐⠂⠄⠠⏳⟳")
    private static let readyCharacters: Set<Character> = Set("✓✔✅")
    private static let errorCharacters: Set<Character> = Set("✗✖✕❌")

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
                if let exitCode = session.lastExitCode, exitCode != 0 {
                    return .error
                }
                switch inferredAgentCue(for: session) {
                case .error:
                    return .error
                case .attention:
                    return .attention
                case .working:
                    return .working
                case .ready, .none:
                    return .idle
                }
            }
        }
    }

    /// Resolves the 3-layer terminal presentation:
    /// 1) manualTitle -> 2) formatted agent currentTask -> 3) formatted detectedSessionSummary (auto Russian title)
    /// -> 4) non-default branchName (when title is generic) -> 5) foregroundProcess / title.
    public static func resolve(
        session: TerminalSession,
        branchName: String? = nil,
        workspaceName: String? = nil
    ) -> TerminalDisplayPresentation {
        let sev = severity(for: session)

        // Layer 1: Primary title cascade
        let primaryTitle: String
        let isManual: Bool
        var hasSmartTaskTitle = false

        if let manual = sanitizeAndTruncate(session.manualTitle, maxLength: 64) {
            primaryTitle = manual
            isManual = true
        } else if let cleanedTask = SessionTitleFormatter.cleanPromptText(session.agentState.currentTask),
                  let task = sanitizeAndTruncate(cleanedTask, maxLength: 48) {
            primaryTitle = task
            isManual = false
            hasSmartTaskTitle = true
        } else if let summary = SessionTitleFormatter.format(session.detectedSessionSummary, maxLength: 48) {
            primaryTitle = summary
            isManual = false
            hasSmartTaskTitle = true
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

        // Layer 2: Short, clear Russian status description of what is happening right now
        let tickerText = resolveRussianStatus(session: session, isManual: isManual)

        // Layer 3: Compact context metadata (avoid repeating workspace name or noisy "[agy] <folder>" chrome)
        var metaParts: [String] = []
        if let agentTag = resolvedCompactAgentTag(for: session) {
            if hasSmartTaskTitle || isManual {
                metaParts.append(agentTag)
            }
        } else if let cleanTitle = sanitizeAndTruncate(session.title, maxLength: 28),
                  cleanTitle.lowercased() != primaryTitle.lowercased(),
                  !isGenericTitle(cleanTitle) {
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

    private static func resolvedCompactAgentTag(for session: TerminalSession) -> String? {
        if let kind = session.pendingRestore?.agentKind ?? session.detectedAgentKind, kind.supportsResume {
            return kind.shortTag
        }
        let lowerTitle = session.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for tag in ["agy", "codex", "claude", "opencode"] {
            if lowerTitle.hasPrefix("[\(tag)]") || lowerTitle == tag {
                return tag
            }
        }
        if let proc = session.foregroundProcess?.lowercased() {
            for tag in ["agy", "codex", "claude", "opencode"] where containsWord(tag, in: proc) {
                return tag
            }
        }
        return nil
    }

    private static func resolveRussianStatus(session: TerminalSession, isManual: Bool) -> String {
        if let restore = session.pendingRestore {
            if let agent = restore.agentKind, restore.resumeCommand != nil {
                return "Восстановить · \(agent.shortTag)"
            }
            if let agent = restore.agentKind, agent.supportsResume {
                return "Перезапуск · \(agent.shortTag)"
            }
            return "Восстановить shell"
        }

        let isAgent = isAgentSession(session)
        let activeProcess = nonShellProcess(session.foregroundProcess)

        switch session.agentState.status {
        case .error:
            if let reason = sanitizeAndTruncate(session.agentState.attentionReason, maxLength: 56),
               !isGenericErrorText(reason) {
                if reason.lowercased().hasPrefix("ошибка") {
                    return reason
                }
                return sanitizeAndTruncate("Ошибка: \(reason)", maxLength: 64) ?? "Ошибка выполнения"
            }
            return "Ошибка выполнения"

        case .needsInput:
            if let reason = sanitizeAndTruncate(session.agentState.attentionReason, maxLength: 52),
               !isGenericNeedsInputText(reason) {
                return sanitizeAndTruncate("Ждёт ответ: \(reason)", maxLength: 64) ?? "Ждёт ваш ответ"
            }
            return "Ждёт ваш ответ"

        case .working:
            if let activeSub = session.agentState.subagents.last(where: { $0.status == .working }) {
                return sanitizeAndTruncate("Субагент: \(activeSub.name)", maxLength: 64) ?? "Работает субагент…"
            }
            if isManual, let task = sanitizeAndTruncate(session.agentState.currentTask, maxLength: 52) {
                return sanitizeAndTruncate("Работает: \(task)", maxLength: 64) ?? "Выполняет задачу…"
            }
            if session.agentState.currentTask != nil {
                return "Выполняет задачу…"
            }
            if let proc = activeProcess, !isAgentName(proc) {
                return sanitizeAndTruncate("Выполняет \(proc)…", maxLength: 64) ?? "Выполняется команда…"
            }
            return "Агент работает…"

        case .done:
            if let duration = formatDuration(session.lastCommandDurationNanos) {
                return "Готово · \(duration)"
            }
            return "Задача выполнена"

        case .idle:
            if session.activity == .bell {
                return "Требует внимания"
            }
            if session.activity == .running {
                if isAgent {
                    return "Агент работает…"
                }
                if let proc = activeProcess {
                    return sanitizeAndTruncate("Выполняет \(proc)…", maxLength: 64) ?? "Выполняется команда…"
                }
                return "Выполняется команда…"
            }
            if let exitCode = session.lastExitCode, exitCode != 0 {
                if let duration = formatDuration(session.lastCommandDurationNanos) {
                    return "Ошибка (код \(exitCode)) · \(duration)"
                }
                return "Ошибка (код \(exitCode))"
            }
            if let cue = inferredAgentCue(for: session) {
                switch cue {
                case .working:
                    return "Агент работает…"
                case .attention:
                    return "Ждёт ваш ответ"
                case .error:
                    return "Ошибка агента"
                case .ready:
                    return "Готов, ждёт задачу"
                }
            }
            if let duration = formatDuration(session.lastCommandDurationNanos) {
                return "Готово · \(duration)"
            }
            if isAgent {
                return "Готов, ждёт задачу"
            }
            if let proc = activeProcess {
                return sanitizeAndTruncate("Открыт \(proc)", maxLength: 64) ?? "Терминал активен"
            }
            return "Ждёт команду"
        }
    }

    private static func isAgentSession(_ session: TerminalSession) -> Bool {
        if session.agentState.isActiveOrAnnotated {
            return true
        }
        let candidates = [
            session.title,
            session.foregroundProcess ?? "",
            session.initialCommand ?? "",
        ]
        for raw in candidates {
            if isAgentText(raw) {
                return true
            }
        }
        return false
    }

    private static func isAgentText(_ text: String) -> Bool {
        let lower = text.lowercased()
        if lower.isEmpty { return false }
        for keyword in agentKeywords {
            if containsWord(keyword, in: lower) {
                return true
            }
        }
        return false
    }

    private static func isAgentName(_ proc: String) -> Bool {
        isAgentText(proc)
    }

    private static func containsWord(_ word: String, in text: String) -> Bool {
        var searchStart = text.startIndex
        while let range = text.range(of: word, range: searchStart..<text.endIndex) {
            let leftOK = range.lowerBound == text.startIndex || !isWordChar(text[text.index(before: range.lowerBound)])
            let rightOK = range.upperBound == text.endIndex || !isWordChar(text[range.upperBound])
            if leftOK && rightOK {
                return true
            }
            searchStart = range.upperBound
        }
        return false
    }

    private static func isWordChar(_ ch: Character) -> Bool {
        ch.isLetter || ch.isNumber || ch == "_"
    }

    private static func inferredAgentCue(for session: TerminalSession) -> InferredAgentCue? {
        let title = session.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        let hasAgentContext = isAgentSession(session)

        if title.contains(where: { spinnerCharacters.contains($0) }) {
            return .working
        }
        guard hasAgentContext else { return nil }

        if title.contains(where: { errorCharacters.contains($0) }) {
            return .error
        }
        if title.hasSuffix("?") || title.contains("🔔") {
            return .attention
        }
        if title.contains(where: { readyCharacters.contains($0) }) {
            return .ready
        }
        return nil
    }

    private static func nonShellProcess(_ raw: String?) -> String? {
        guard let cleaned = sanitizeAndTruncate(raw, maxLength: 32) else { return nil }
        let base = URL(fileURLWithPath: cleaned).lastPathComponent.lowercased()
        if shellProcesses.contains(base) || shellProcesses.contains(cleaned.lowercased()) {
            return nil
        }
        return cleaned
    }

    private static func isGenericErrorText(_ text: String) -> Bool {
        let lower = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower == "error" || lower == "failed" || lower == "ошибка"
    }

    private static func isGenericNeedsInputText(_ text: String) -> Bool {
        let lower = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower == "waiting for input"
            || lower == "waiting for user input"
            || lower == "needs input"
            || lower == "ждёт ваш ответ"
            || lower == "ждёт ответ"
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
        // Recognize CLI agent OSC window titles like "[agy] hammertime ⚡", "[codex] repo ✓", "[claude] repo".
        for tag in ["[agy]", "[codex]", "[claude]", "[opencode]", "[antigravity]"] {
            if trimmed == tag || trimmed.hasPrefix(tag + " ") {
                return true
            }
        }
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
            return "\(seconds) с"
        }
        let minutes = seconds / 60
        let rem = seconds % 60
        if rem == 0 {
            return "\(minutes) мин"
        }
        return "\(minutes) мин \(rem) с"
    }
}
