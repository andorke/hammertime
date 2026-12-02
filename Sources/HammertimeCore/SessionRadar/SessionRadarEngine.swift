import Foundation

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
        let liveProcesses = MacOSProcessScanner.scanLiveCLIProcesses(excludedAncestorPID: excludedAncestorPID)
        let workspaceRoots = workspaces.flatMap { [$0.rootURL] + $0.additionalRootURLs }
        let storedSessions = AgentSessionStoreScanner.scanRecentSessions(
            locations: storeLocations,
            workspaceRoots: workspaceRoots,
            now: now
        )
        return aggregate(
            workspaces: workspaces,
            internalTerminals: internalTerminals,
            liveProcesses: liveProcesses,
            storedSessions: storedSessions,
            now: now
        )
    }

    /// Pure deterministic aggregator (unit-testable without touching live OS processes or disk).
    public static func aggregate(
        workspaces: [RadarWorkspaceTarget],
        internalTerminals: [RadarInternalTerminalSnapshot],
        liveProcesses: [LiveCLIProcessRecord],
        storedSessions: [StoredAgentSessionRecord],
        now: Date = Date(),
        maxRecentPerWorkspace: Int = 6
    ) -> SessionRadarSnapshot {
        let matcher = WorkspacePathMatcher(workspaces: workspaces)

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
                    lastActivityAt: matchedStore?.lastModifiedAt ?? proc.startedAt ?? now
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
            if lhs.status != rhs.status {
                return lhs.status < rhs.status
            }
            if lhs.origin.isLiveExternalProcess != rhs.origin.isLiveExternalProcess {
                return lhs.origin.isLiveExternalProcess
            }
            return lhs.lastActivityAt > rhs.lastActivityAt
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
        return "\(hours) ч назад"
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
    }

    private let entries: [Entry]
    private var resolveCache: [String: String] = [:]

    init(workspaces: [RadarWorkspaceTarget]) {
        var built: [Entry] = []
        for ws in workspaces {
            let allRoots = [ws.rootURL] + ws.additionalRootURLs
            for root in allRoots {
                let resolved = Self.normalize(root)
                built.append(Entry(workspace: ws, resolvedPrefix: resolved))
            }
            // Also match Hammertime-managed worktrees under ~/.hammertime/wt/<repo-slug>/
            let slug = WorktreeSlugGenerator.slug(from: ws.rootURL.lastPathComponent, fallback: "repo")
            let managedBase = GitWorktreeService.defaultManagedRootURL.appendingPathComponent(slug)
            built.append(Entry(workspace: ws, resolvedPrefix: Self.normalize(managedBase)))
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
