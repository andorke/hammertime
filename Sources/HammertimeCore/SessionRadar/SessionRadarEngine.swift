import Foundation

public struct InternalTerminalResumeCandidate: Sendable, Equatable {
    public let tabID: UUID
    public let workingDirectory: URL
    public let initialCommand: String?
    public let inferredAgentKind: RadarAgentKind?
    public let existingResumeSessionID: String?

    public init(
        tabID: UUID,
        workingDirectory: URL,
        initialCommand: String? = nil,
        inferredAgentKind: RadarAgentKind? = nil,
        existingResumeSessionID: String? = nil
    ) {
        self.tabID = tabID
        self.workingDirectory = workingDirectory.standardizedFileURL
        self.initialCommand = initialCommand
        self.inferredAgentKind = inferredAgentKind
        self.existingResumeSessionID = existingResumeSessionID
    }
}

public struct ResolvedInternalTerminalMetadata: Sendable, Equatable {
    public let agentKind: RadarAgentKind?
    public let resumeSessionID: String?
    public let summary: String?

    public init(agentKind: RadarAgentKind?, resumeSessionID: String?, summary: String?) {
        self.agentKind = agentKind
        self.resumeSessionID = resumeSessionID
        self.summary = summary
    }
}

public struct SessionRadarScanOutput: Sendable, Equatable {
    public let snapshot: SessionRadarSnapshot
    public let resolvedTerminalMetadata: [UUID: ResolvedInternalTerminalMetadata]

    public init(
        snapshot: SessionRadarSnapshot,
        resolvedTerminalMetadata: [UUID: ResolvedInternalTerminalMetadata]
    ) {
        self.snapshot = snapshot
        self.resolvedTerminalMetadata = resolvedTerminalMetadata
    }
}

public enum SessionRadarEngine {
    /// Performs a full live scan off the main actor: inspects OS processes + local agent stores
    /// and merges them with Hammertime's own non-focused terminals against open workspaces.
    public static func scan(
        workspaces: [RadarWorkspaceTarget],
        internalTerminals: [RadarInternalTerminalSnapshot],
        storeLocations: AgentSessionStoreLocations = .default,
        excludedAncestorPID: Int32 = getpid(),
        now: Date = Date()
    ) -> SessionRadarSnapshot {
        scanDetailed(
            workspaces: workspaces,
            internalTerminals: internalTerminals,
            resumeCandidates: [],
            storeLocations: storeLocations,
            excludedAncestorPID: excludedAncestorPID,
            now: now
        ).snapshot
    }

    /// Extended scan that also resolves unique `(agentKind, resumeSessionID, summary)` for Hammertime's own terminals.
    public static func scanDetailed(
        workspaces: [RadarWorkspaceTarget],
        internalTerminals: [RadarInternalTerminalSnapshot],
        resumeCandidates: [InternalTerminalResumeCandidate],
        storeLocations: AgentSessionStoreLocations = .default,
        excludedAncestorPID: Int32 = getpid(),
        now: Date = Date()
    ) -> SessionRadarScanOutput {
        let liveProcesses = MacOSProcessScanner.scanLiveCLIProcesses(excludedAncestorPID: excludedAncestorPID)
        let ownProcesses = resumeCandidates.isEmpty
            ? []
            : MacOSProcessScanner.scanOwnDescendantCLIProcesses(ancestorPID: excludedAncestorPID)
        let workspaceRoots = workspaces.flatMap { [$0.rootURL] + $0.additionalRootURLs }
        let storedSessions = AgentSessionStoreScanner.scanRecentSessions(
            locations: storeLocations,
            workspaceRoots: workspaceRoots,
            now: now
        )
        let snapshot = aggregate(
            workspaces: workspaces,
            internalTerminals: internalTerminals,
            liveProcesses: liveProcesses,
            storedSessions: storedSessions,
            now: now
        )
        let resolved = matchInternalTerminalSessions(
            candidates: resumeCandidates,
            ownProcesses: ownProcesses,
            storedSessions: storedSessions
        )
        return SessionRadarScanOutput(snapshot: snapshot, resolvedTerminalMetadata: resolved)
    }

    /// Deterministically assigns unique `(agentKind, resumeSessionID, summary)` to Hammertime's own terminal tabs.
    /// Cascade: explicit initialCommand / existing ID → live child CLI process in same cwd → unique newest store record in same cwd.
    public static func matchInternalTerminalSessions(
        candidates: [InternalTerminalResumeCandidate],
        ownProcesses: [LiveCLIProcessRecord],
        storedSessions: [StoredAgentSessionRecord]
    ) -> [UUID: ResolvedInternalTerminalMetadata] {
        guard !candidates.isEmpty else { return [:] }

        let normalize: (URL) -> String = { url in
            let resolved = FileTreeOperations.resolvedPathForContainment(url)
            return (resolved.count > 1 && resolved.hasSuffix("/")) ? String(resolved.dropLast()) : resolved
        }

        let sortedStores = storedSessions.sorted { $0.lastModifiedAt > $1.lastModifiedAt }
        var storeByKey: [String: StoredAgentSessionRecord] = [:]
        for record in sortedStores {
            storeByKey["\(record.agentKind.rawValue)::\(record.sessionID)"] = record
        }

        var claimedPIDs: Set<Int32> = []
        var claimedSessionKeys: Set<String> = []
        var result: [UUID: ResolvedInternalTerminalMetadata] = [:]

        // Pass 1: explicit initialCommand or already-known session IDs take first claim (prevents stealing)
        var pendingCandidates: [(candidate: InternalTerminalResumeCandidate, cwdPath: String, agentKind: RadarAgentKind?)] = []
        for candidate in candidates {
            let cwdPath = normalize(candidate.workingDirectory)
            let cmdClassification = candidate.initialCommand.flatMap { parseCommandClassification($0) }
            let explicitKind = cmdClassification?.agentKind ?? candidate.inferredAgentKind
            let explicitID = cmdClassification?.sessionID ?? candidate.existingResumeSessionID

            if let kind = explicitKind, kind.supportsResume,
               let sid = explicitID, SessionRadarResumeCommandBuilder.isValidSessionID(sid) {
                let key = "\(kind.rawValue)::\(sid)"
                claimedSessionKeys.insert(key)
                let store = storeByKey[key]
                result[candidate.tabID] = ResolvedInternalTerminalMetadata(
                    agentKind: kind,
                    resumeSessionID: sid,
                    summary: store?.title ?? store?.preview
                )
            } else {
                pendingCandidates.append((candidate, cwdPath, explicitKind))
            }
        }

        // Pass 2: match own descendant processes by cwd
        var unmatchedAfterProc: [(candidate: InternalTerminalResumeCandidate, cwdPath: String, agentKind: RadarAgentKind?)] = []
        for entry in pendingCandidates {
            if let proc = ownProcesses.first(where: { proc in
                guard !claimedPIDs.contains(proc.pid), proc.agentKind.supportsResume else { return false }
                let procCwd = normalize(proc.workingDirectory)
                guard procCwd == entry.cwdPath else { return false }
                if let expectedKind = entry.agentKind, expectedKind.supportsResume, expectedKind != proc.agentKind {
                    return false
                }
                return true
            }) {
                claimedPIDs.insert(proc.pid)
                if let sid = proc.extractedSessionID, SessionRadarResumeCommandBuilder.isValidSessionID(sid) {
                    let key = "\(proc.agentKind.rawValue)::\(sid)"
                    claimedSessionKeys.insert(key)
                    let store = storeByKey[key]
                    result[entry.candidate.tabID] = ResolvedInternalTerminalMetadata(
                        agentKind: proc.agentKind,
                        resumeSessionID: sid,
                        summary: store?.title ?? store?.preview
                    )
                } else {
                    unmatchedAfterProc.append((entry.candidate, entry.cwdPath, proc.agentKind))
                }
            } else {
                unmatchedAfterProc.append(entry)
            }
        }

        // Pass 3: pair remaining agent terminals uniquely with newest unclaimed store record in the exact cwd
        for entry in unmatchedAfterProc {
            guard let kind = entry.agentKind, kind.supportsResume else { continue }
            if let store = sortedStores.first(where: { record in
                record.agentKind == kind
                    && normalize(record.workingDirectory) == entry.cwdPath
                    && !claimedSessionKeys.contains("\(record.agentKind.rawValue)::\(record.sessionID)")
            }) {
                claimedSessionKeys.insert("\(store.agentKind.rawValue)::\(store.sessionID)")
                result[entry.candidate.tabID] = ResolvedInternalTerminalMetadata(
                    agentKind: kind,
                    resumeSessionID: store.sessionID,
                    summary: store.title.isEmpty ? store.preview : store.title
                )
            } else {
                result[entry.candidate.tabID] = ResolvedInternalTerminalMetadata(
                    agentKind: kind,
                    resumeSessionID: nil,
                    summary: nil
                )
            }
        }

        return result
    }

    private static func parseCommandClassification(_ command: String) -> MacOSProcessScanner.ProcessClassification? {
        let tokens = command
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isWhitespace)
            .map { token in
                var s = String(token)
                if (s.hasPrefix("'") && s.hasSuffix("'")) || (s.hasPrefix("\"") && s.hasSuffix("\"")), s.count >= 2 {
                    s = String(s.dropFirst().dropLast())
                }
                return s
            }
        guard let first = tokens.first, !first.isEmpty else { return nil }
        return MacOSProcessScanner.classifyProcess(executablePath: first, arguments: tokens, hasTTY: true)
    }

    /// Pure deterministic aggregator (unit-testable without touching live OS processes or disk).
    public static func aggregate(
        workspaces: [RadarWorkspaceTarget],
        internalTerminals: [RadarInternalTerminalSnapshot],
        liveProcesses: [LiveCLIProcessRecord],
        storedSessions: [StoredAgentSessionRecord],
        now: Date = Date(),
        maxRecentPerWorkspace: Int = 6,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> SessionRadarSnapshot {
        let matcher = WorkspacePathMatcher(workspaces: workspaces, homeDirectory: homeDirectory)

        // Index stored sessions by (agentKind, sessionID) and by (agentKind, resolvedCwd)
        var storeByKey: [String: StoredAgentSessionRecord] = [:]
        var storeByCwd: [String: [StoredAgentSessionRecord]] = [:]
        for record in storedSessions {
            storeByKey["\(record.agentKind.rawValue)::\(record.sessionID)"] = record
            let resolvedPath = matcher.resolvePath(record.workingDirectory)
            storeByCwd["\(record.agentKind.rawValue)::\(resolvedPath)", default: []].append(record)
        }
        for key in storeByCwd.keys {
            storeByCwd[key]?.sort { $0.lastModifiedAt > $1.lastModifiedAt }
        }

        var items: [RadarSessionItem] = []
        var claimedStoreKeys: Set<String> = []

        // 1. Non-focused background Hammertime terminals
        for term in internalTerminals where !term.isFocused {
            let status: RadarSessionStatus
            switch term.severity {
            case .attention: status = .needsInput
            case .error: status = .error
            case .working: status = .working
            case .done, .idle: status = .idle
            }
            items.append(
                RadarSessionItem(
                    id: "ht::\(term.tabID.uuidString)",
                    agentKind: term.agentKind,
                    origin: .hammertimeBackground(workspaceID: term.workspaceID, tabID: term.tabID),
                    status: status,
                    title: term.title,
                    statusDetail: term.statusText,
                    previewText: nil,
                    workingDirectory: term.workingDirectory,
                    matchedWorkspaceID: term.workspaceID,
                    matchedWorkspaceName: term.workspaceName,
                    branchName: term.branchName,
                    sessionID: nil,
                    commandSummary: nil,
                    lastActivityAt: term.lastActivityAt
                )
            )
        }

        // 2. Live external CLI processes
        for proc in liveProcesses {
            let resolvedCwd = matcher.resolvePath(proc.workingDirectory)
            let matched = matcher.match(path: resolvedCwd)

            var matchedStore: StoredAgentSessionRecord?
            if let sid = proc.extractedSessionID {
                let key = "\(proc.agentKind.rawValue)::\(sid)"
                if let exact = storeByKey[key] {
                    matchedStore = exact
                    claimedStoreKeys.insert(key)
                }
            }
            if matchedStore == nil, proc.agentKind.supportsResume {
                if let candidates = storeByCwd["\(proc.agentKind.rawValue)::\(resolvedCwd)"] {
                    if let unclaimed = candidates.first(where: { !claimedStoreKeys.contains("\(proc.agentKind.rawValue)::\($0.sessionID)") }) {
                        matchedStore = unclaimed
                        claimedStoreKeys.insert("\(proc.agentKind.rawValue)::\(unclaimed.sessionID)")
                    }
                }
            }

            let sessionID = proc.extractedSessionID ?? matchedStore?.sessionID
            let status: RadarSessionStatus
            if let storeStatus = matchedStore?.status, storeStatus == .needsInput || storeStatus == .error {
                status = storeStatus
            } else if proc.isRunningActively
                        || (matchedStore.map { now.timeIntervalSince($0.lastModifiedAt) < 15 } ?? false) {
                status = .working
            } else {
                status = .idle
            }

            let title: String
            if let storeTitle = matchedStore?.title, !storeTitle.isEmpty {
                title = "\(proc.agentKind.shortTag) · \(storeTitle)"
            } else if proc.agentKind.supportsResume {
                let suffix = sessionID.map { String($0.prefix(8)) } ?? proc.workingDirectory.lastPathComponent
                title = "\(proc.agentKind.shortTag) · \(suffix)"
            } else {
                title = proc.commandLineSummary
            }

            let statusDetail = buildLiveProcessDetail(
                proc: proc,
                status: status,
                now: now
            )

            let baseActivityAt = matchedStore?.lastModifiedAt ?? proc.startedAt ?? now
            let activityAt = proc.isRunningActively ? max(baseActivityAt, now) : baseActivityAt

            items.append(
                RadarSessionItem(
                    id: "proc::\(proc.pid)",
                    agentKind: proc.agentKind,
                    origin: .externalProcess(
                        pid: proc.pid,
                        tty: proc.tty,
                        parentAppName: proc.parentAppName,
                        parentBundleID: nil
                    ),
                    status: status,
                    title: title,
                    statusDetail: statusDetail,
                    previewText: matchedStore?.preview,
                    workingDirectory: proc.workingDirectory,
                    matchedWorkspaceID: matched?.id,
                    matchedWorkspaceName: matched?.name,
                    branchName: matchedStore?.branchName,
                    sessionID: sessionID,
                    commandSummary: proc.commandLineSummary,
                    lastActivityAt: activityAt
                )
            )
        }

        // 3. Recent stored sessions not already paired with a live external process
        // (Also skip sessions whose exact cwd + agent is currently focused inside Hammertime only if
        // they were updated < 15s ago and there's a focused terminal in that workspace of the same agent.)
        let focusedAgentKeys: Set<String> = Set(
            internalTerminals
                .filter { $0.isFocused && $0.agentKind.supportsResume }
                .map { "\($0.agentKind.rawValue)::\(matcher.resolvePath($0.workingDirectory))" }
        )

        var recentCountsByWorkspace: [UUID: Int] = [:]
        var unmatchedRecentCount = 0
        let sortedStored = storedSessions.sorted { $0.lastModifiedAt > $1.lastModifiedAt }

        for record in sortedStored {
            let key = "\(record.agentKind.rawValue)::\(record.sessionID)"
            guard !claimedStoreKeys.contains(key) else { continue }

            let resolvedCwd = matcher.resolvePath(record.workingDirectory)
            // Avoid echoing the exact currently focused Hammertime agent session back as "External/Recent"
            if focusedAgentKeys.contains("\(record.agentKind.rawValue)::\(resolvedCwd)"),
               now.timeIntervalSince(record.lastModifiedAt) < 120 {
                continue
            }

            let matched = matcher.match(path: resolvedCwd)
            if let wsID = matched?.id {
                let count = recentCountsByWorkspace[wsID] ?? 0
                guard count < maxRecentPerWorkspace else { continue }
                recentCountsByWorkspace[wsID] = count + 1
            } else {
                guard unmatchedRecentCount < 6 else { continue }
                unmatchedRecentCount += 1
            }

            let ageText = formatRussianAge(now.timeIntervalSince(record.lastModifiedAt))
            let detail: String
            switch record.status {
            case .needsInput:
                detail = "Ждёт ответ · \(ageText)"
            case .error:
                detail = "Ошибка · \(ageText)"
            case .working:
                detail = "Активна \(ageText)"
            case .idle, .recent:
                detail = "Закрыта \(ageText)"
            }

            items.append(
                RadarSessionItem(
                    id: "store::\(key)",
                    agentKind: record.agentKind,
                    origin: .recentHistory(storeName: record.storeName),
                    status: record.status,
                    title: "\(record.agentKind.shortTag) · \(record.title)",
                    statusDetail: detail,
                    previewText: record.preview,
                    workingDirectory: record.workingDirectory,
                    matchedWorkspaceID: matched?.id,
                    matchedWorkspaceName: matched?.name,
                    branchName: record.branchName,
                    sessionID: record.sessionID,
                    commandSummary: nil,
                    lastActivityAt: record.lastModifiedAt
                )
            )
        }

        items.sort { lhs, rhs in
            if lhs.lastActivityAt != rhs.lastActivityAt {
                return lhs.lastActivityAt > rhs.lastActivityAt
            }
            if lhs.origin.isLiveExternalProcess != rhs.origin.isLiveExternalProcess {
                return lhs.origin.isLiveExternalProcess
            }
            if lhs.status != rhs.status {
                return lhs.status < rhs.status
            }
            return lhs.id < rhs.id
        }

        return SessionRadarSnapshot(scannedAt: now, items: items)
    }

    private static func buildLiveProcessDetail(
        proc: LiveCLIProcessRecord,
        status: RadarSessionStatus,
        now: Date
    ) -> String {
        var parts: [String] = [status.russianLabel]
        if let app = proc.parentAppName, !app.isEmpty {
            parts.append(app)
        }
        if let tty = proc.tty, !tty.isEmpty {
            parts.append(tty)
        }
        if let started = proc.startedAt {
            let elapsed = max(0, now.timeIntervalSince(started))
            if elapsed >= 60 {
                parts.append(formatRussianDurationShort(elapsed))
            }
        }
        return parts.joined(separator: " · ")
    }

    static func formatRussianAge(_ seconds: TimeInterval) -> String {
        let clamped = max(0, Int(seconds))
        if clamped < 10 { return "только что" }
        if clamped < 60 { return "\(clamped) с назад" }
        let mins = clamped / 60
        if mins < 60 { return "\(mins) мин назад" }
        let hours = mins / 60
        if hours < 24 { return "\(hours) ч назад" }
        let days = hours / 24
        return "\(days) д назад"
    }

    static func formatRussianDurationShort(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let hours = total / 3600
        let mins = (total % 3600) / 60
        if hours > 0 { return "\(hours)ч \(mins)м" }
        return "\(mins)м"
    }
}

private struct WorkspacePathMatcher {
    private struct Entry {
        let workspace: RadarWorkspaceTarget
        let resolvedPrefix: String
        let exactMatchOnly: Bool
    }

    private let entries: [Entry]

    init(workspaces: [RadarWorkspaceTarget], homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) {
        let normalizedHome = Self.normalize(homeDirectory)
        var built: [Entry] = []
        for ws in workspaces {
            let allRoots = [ws.rootURL] + ws.additionalRootURLs
            for root in allRoots {
                let resolved = Self.normalize(root)
                let isBroadRoot = (resolved == normalizedHome || resolved == "/")
                built.append(Entry(workspace: ws, resolvedPrefix: resolved, exactMatchOnly: isBroadRoot))
            }
            // Also match Hammertime-managed worktrees under ~/.hammertime/wt/<repo-slug>/
            let resolvedPrimary = Self.normalize(ws.rootURL)
            if resolvedPrimary != normalizedHome && resolvedPrimary != "/" {
                let slug = WorktreeSlugGenerator.slug(from: ws.rootURL.lastPathComponent, fallback: "repo")
                let managedBase = GitWorktreeService.defaultManagedRootURL.appendingPathComponent(slug)
                built.append(Entry(workspace: ws, resolvedPrefix: Self.normalize(managedBase), exactMatchOnly: false))
            }
        }
        // Longest prefix wins so nested worktrees/subprojects match the most specific workspace
        self.entries = built.sorted { $0.resolvedPrefix.count > $1.resolvedPrefix.count }
    }

    func resolvePath(_ url: URL) -> String {
        Self.normalize(url)
    }

    func match(path resolvedPath: String) -> RadarWorkspaceTarget? {
        for entry in entries {
            if resolvedPath == entry.resolvedPrefix {
                return entry.workspace
            }
            guard !entry.exactMatchOnly else { continue }
            let prefixWithSlash = entry.resolvedPrefix.hasSuffix("/")
                ? entry.resolvedPrefix
                : entry.resolvedPrefix + "/"
            if resolvedPath.hasPrefix(prefixWithSlash) {
                return entry.workspace
            }
        }
        return nil
    }

    private static func normalize(_ url: URL) -> String {
        let resolved = FileTreeOperations.resolvedPathForContainment(url)
        if resolved.count > 1 && resolved.hasSuffix("/") {
            return String(resolved.dropLast())
        }
        return resolved
    }
}
