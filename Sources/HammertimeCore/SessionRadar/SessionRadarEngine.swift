import Foundation

public struct InternalTerminalResumeCandidate: Sendable, Equatable {
    public let persistentReference: PersistentTerminalReference?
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
        existingResumeSessionID: String? = nil,
        persistentReference: PersistentTerminalReference? = nil
    ) {
        self.tabID = tabID
        self.workingDirectory = workingDirectory.standardizedFileURL
        self.initialCommand = initialCommand
        self.inferredAgentKind = inferredAgentKind
        self.existingResumeSessionID = existingResumeSessionID
        self.persistentReference = persistentReference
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
    /// Performs a full live scan off the main actor: inspects OS processes + peer Hammertime manifests +
    /// local agent stores and merges them with Hammertime's own non-focused terminals against open workspaces.
    public static func scan(
        workspaces: [RadarWorkspaceTarget],
        internalTerminals: [RadarInternalTerminalSnapshot],
        storeLocations: AgentSessionStoreLocations = .default,
        liveRegistry: LiveInstanceSessionRegistry? = nil,
        excludedAncestorPID: Int32 = getpid(),
        now: Date = Date()
    ) -> SessionRadarSnapshot {
        scanDetailed(
            workspaces: workspaces,
            internalTerminals: internalTerminals,
            resumeCandidates: [],
            storeLocations: storeLocations,
            liveRegistry: liveRegistry,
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
        liveRegistry: LiveInstanceSessionRegistry? = nil,
        excludedAncestorPID: Int32 = getpid(),
        now: Date = Date()
    ) -> SessionRadarScanOutput {
        let records: [PersistentTerminalRecord]
        do {
            records = try liveRegistry.map { try PersistentTerminalStore(baseDirectory: $0.baseDirectory).allRecords() } ?? []
        } catch {
            return SessionRadarScanOutput(snapshot: SessionRadarSnapshot(scannedAt: now,
                diagnostic: "Не удалось прочитать состояние терминалов. Повторите обновление радара."), resolvedTerminalMetadata: [:])
        }
        let persistentRecords = records.filter { $0.state != .exited && $0.shell?.status == .alive }.map { record in
            var value = record
            if value.owner?.process.status == .gone { value.owner = nil }
            return value
        }
        let liveProcesses = MacOSProcessScanner.scanLiveCLIProcesses(excludedAncestorPID: excludedAncestorPID,
                                                                   persistentRecords: persistentRecords)
        let ownReferences = Set(resumeCandidates.compactMap(\.persistentReference))
        let ownProcesses = (resumeCandidates.isEmpty
            ? []
            : MacOSProcessScanner.scanOwnDescendantCLIProcesses(ancestorPID: excludedAncestorPID))
            + liveProcesses.filter { $0.persistentReference.map { ownReferences.contains($0) } ?? false }
        let peerInstances = liveRegistry?.readPeerManifests(excludingPID: excludedAncestorPID) ?? []
        let workspaceRoots = workspaces.flatMap { [$0.rootURL] + $0.additionalRootURLs }
        let storedSessions = AgentSessionStoreScanner.scanRecentSessions(
            locations: storeLocations,
            workspaceRoots: workspaceRoots,
            now: now
        )
        let snapshot = aggregate(
            workspaces: workspaces,
            internalTerminals: internalTerminals.filter { terminal in
                guard let reference = terminal.persistentReference,
                      let owner = persistentRecords.first(where: { $0.reference == reference })?.owner else { return true }
                return owner.process.pid == excludedAncestorPID
            },
            liveProcesses: liveProcesses,
            storedSessions: storedSessions,
            peerInstances: peerInstances,
            persistentRecords: persistentRecords,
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
    /// Cascade: explicit initialCommand / existing ID → live child CLI process (exact cwd -> subdirectory) →
    /// unique newest store record (exact cwd -> subdirectory, excluding broad roots ~ and /).
    public static func matchInternalTerminalSessions(
        candidates: [InternalTerminalResumeCandidate],
        ownProcesses: [LiveCLIProcessRecord],
        storedSessions: [StoredAgentSessionRecord],
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [UUID: ResolvedInternalTerminalMetadata] {
        guard !candidates.isEmpty else { return [:] }

        let normalizedHome = normalizePath(homeDirectory)
        let sortedStores = storedSessions.sorted {
            if $0.lastModifiedAt != $1.lastModifiedAt { return $0.lastModifiedAt > $1.lastModifiedAt }
            return $0.sessionID < $1.sessionID
        }
        let sortedOwnProcesses = ownProcesses.sorted { lhs, rhs in
            if lhs.isRunningActively != rhs.isRunningActively { return lhs.isRunningActively }
            let lhsStart = lhs.startedAt ?? .distantPast
            let rhsStart = rhs.startedAt ?? .distantPast
            if lhsStart != rhsStart { return lhsStart > rhsStart }
            return lhs.pid < rhs.pid
        }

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
            let cwdPath = normalizePath(candidate.workingDirectory)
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
                    summary: resolvedSummary(from: store)
                )
            } else {
                pendingCandidates.append((candidate, cwdPath, explicitKind))
            }
        }

        // Pass 2: match own descendant processes (exact cwd first, then subdirectory containment)
        var unmatchedAfterProc: [(candidate: InternalTerminalResumeCandidate, cwdPath: String, agentKind: RadarAgentKind?)] = []
        for entry in pendingCandidates {
            let matchProc: (Bool) -> LiveCLIProcessRecord? = { allowContainment in
                sortedOwnProcesses.first(where: { proc in
                    guard !claimedPIDs.contains(proc.pid), proc.agentKind.supportsResume else { return false }
                    if let reference = entry.candidate.persistentReference {
                        return proc.persistentReference == reference
                    }
                    guard proc.persistentReference == nil else { return false }
                    if let expectedKind = entry.agentKind, expectedKind.supportsResume, expectedKind != proc.agentKind {
                        return false
                    }
                    let procCwd = normalizePath(proc.workingDirectory)
                    if procCwd == entry.cwdPath { return true }
                    guard allowContainment else { return false }
                    return pathsShareRepositoryScope(procCwd, entry.cwdPath, homePath: normalizedHome)
                })
            }

            if let proc = matchProc(false) ?? matchProc(true) {
                claimedPIDs.insert(proc.pid)
                if let sid = proc.extractedSessionID, SessionRadarResumeCommandBuilder.isValidSessionID(sid) {
                    let key = "\(proc.agentKind.rawValue)::\(sid)"
                    claimedSessionKeys.insert(key)
                    let store = storeByKey[key]
                    result[entry.candidate.tabID] = ResolvedInternalTerminalMetadata(
                        agentKind: proc.agentKind,
                        resumeSessionID: sid,
                        summary: resolvedSummary(from: store)
                    )
                } else {
                    unmatchedAfterProc.append((entry.candidate, normalizePath(proc.workingDirectory), proc.agentKind))
                }
            } else {
                unmatchedAfterProc.append(entry)
            }
        }

        // Pass 3: pair remaining agent terminals uniquely with newest unclaimed store record
        // (exact cwd first, then subdirectory containment; preferring active/working records).
        for entry in unmatchedAfterProc {
            guard let kind = entry.agentKind, kind.supportsResume else { continue }
            let findStore: (Bool) -> StoredAgentSessionRecord? = { allowContainment in
                let eligible = sortedStores.filter { record in
                    guard record.agentKind == kind,
                          !claimedSessionKeys.contains("\(record.agentKind.rawValue)::\(record.sessionID)") else {
                        return false
                    }
                    let recordPaths = ([record.workingDirectory] + record.additionalWorkingDirectories).map(normalizePath)
                    if recordPaths.contains(entry.cwdPath) { return true }
                    guard allowContainment else { return false }
                    return recordPaths.contains { pathsShareRepositoryScope($0, entry.cwdPath, homePath: normalizedHome) }
                }
                return eligible.first(where: { $0.status == .working }) ?? eligible.first
            }

            if let store = findStore(false) ?? findStore(true) {
                claimedSessionKeys.insert("\(store.agentKind.rawValue)::\(store.sessionID)")
                result[entry.candidate.tabID] = ResolvedInternalTerminalMetadata(
                    agentKind: kind,
                    resumeSessionID: store.sessionID,
                    summary: resolvedSummary(from: store)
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

    private static func resolvedSummary(from store: StoredAgentSessionRecord?) -> String? {
        guard let store else { return nil }
        if !store.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return store.title
        }
        return store.preview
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
        peerInstances: [LiveInstanceManifest] = [],
        persistentRecords: [PersistentTerminalRecord] = [],
        now: Date = Date(),
        maxRecentPerWorkspace: Int = 6,
        maxUnmatchedRecent: Int = 20,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> SessionRadarSnapshot {
        let matcher = WorkspacePathMatcher(workspaces: workspaces, homeDirectory: homeDirectory)
        let normalizedHome = normalizePath(homeDirectory)

        // Precompute canonical paths and sort stored sessions deterministically (newest first).
        let sortedStored = storedSessions.sorted {
            if $0.lastModifiedAt != $1.lastModifiedAt {
                return $0.lastModifiedAt > $1.lastModifiedAt
            }
            return $0.sessionID < $1.sessionID
        }

        struct IndexedStore {
            let record: StoredAgentSessionRecord
            let resolvedPaths: [String]
            let matchedWorkspace: RadarWorkspaceTarget?
            let key: String
        }

        var storeByKey: [String: IndexedStore] = [:]
        var storeByCwd: [String: [IndexedStore]] = [:]
        var storesByAgent: [RadarAgentKind: [IndexedStore]] = [:]
        var indexedStores: [IndexedStore] = []
        indexedStores.reserveCapacity(sortedStored.count)

        for record in sortedStored {
            let paths = ([record.workingDirectory] + record.additionalWorkingDirectories).map { matcher.resolvePath($0) }
            let matchedWS = paths.compactMap { matcher.match(path: $0) }.first
            let key = "\(record.agentKind.rawValue)::\(record.sessionID)"
            let indexed = IndexedStore(record: record, resolvedPaths: paths, matchedWorkspace: matchedWS, key: key)
            indexedStores.append(indexed)
            storeByKey[key] = indexed
            storesByAgent[record.agentKind, default: []].append(indexed)
            for path in paths {
                storeByCwd["\(record.agentKind.rawValue)::\(path)", default: []].append(indexed)
            }
        }

        // Index peer Hammertime manifests by PID for enrichment.
        let peersByPID: [Int32: LiveInstanceManifest] = Dictionary(
            uniqueKeysWithValues: peerInstances.map { ($0.pid, $0) }
        )
        var claimedPeerTerminalIDs: Set<UUID> = []

        var items: [RadarSessionItem] = []
        var claimedStoreKeys: Set<String> = []

        // Reserve session IDs already owned by Hammertime's own open terminals (focused or background)
        // so bare external CLI processes in the same repo cannot steal our own session IDs.
        for term in internalTerminals where term.agentKind.supportsResume {
            if let sid = term.resumeSessionID, !sid.isEmpty {
                claimedStoreKeys.insert("\(term.agentKind.rawValue)::\(sid)")
            }
        }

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
                    id: "ht::\(term.persistentReference?.leafID.uuidString ?? term.tabID.uuidString)",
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
                    sessionID: term.resumeSessionID,
                    commandSummary: nil,
                    lastActivityAt: term.lastActivityAt
                )
            )
        }

        // Backend ancestry is authoritative even when the GUI has exited.
        // One entry per leaf, independent of how many child CLI processes it has.
        let internalReferences = Set(internalTerminals.compactMap(\.persistentReference))
        let persistentReferences = Set(persistentRecords.map(\.reference))
        for record in persistentRecords where !internalReferences.contains(record.reference) {
            let processes = liveProcesses.filter { $0.persistentReference == record.reference }
                .sorted { lhs, rhs in
                    if lhs.agentKind.supportsResume != rhs.agentKind.supportsResume { return lhs.agentKind.supportsResume }
                    return lhs.pid < rhs.pid
                }
            let process = processes.first
            let peerTerminal = peerInstances.flatMap(\.terminals).first {
                $0.persistentReferences?.values.contains(record.reference) == true
            }
            let kind = process?.agentKind ?? peerTerminal?.agentKind ?? .genericCLI
            let sessionID = process?.extractedSessionID ?? peerTerminal?.resumeSessionID
            if let sessionID { claimedStoreKeys.insert("\(kind.rawValue)::\(sessionID)") }
            let cwd = process?.workingDirectory ?? URL(fileURLWithPath: record.workingDirectoryPath)
            let matched = matcher.match(path: matcher.resolvePath(cwd))
            let origin = RadarSessionOrigin.persistentTerminal(reference: record.reference, owner: record.owner)
            items.append(RadarSessionItem(
                id: "persistent::\(record.reference.leafID)::\(record.reference.generationID)",
                agentKind: kind, origin: origin,
                status: peerTerminal?.status ?? (process?.isRunningActively == true ? .working : .idle),
                title: peerTerminal?.effectiveDisplayTitle ?? record.title ?? kind.displayName,
                statusDetail: origin.fullSourceDescription, workingDirectory: cwd,
                matchedWorkspaceID: matched?.id, matchedWorkspaceName: matched?.name,
                sessionID: sessionID, lastActivityAt: peerTerminal?.lastActivityAt ?? record.createdAt))
        }

        // 2. Live external CLI processes — deterministic 2-pass matching!
        // Pass 2A: Processes with explicit extractedSessionID claim their store record first.
        // Pass 2B: Remaining processes sorted deterministically by (isRunningActively DESC, startedAt DESC, pid ASC).
        let explicitIDProcs = liveProcesses
            .filter { $0.extractedSessionID != nil }
            .sorted { $0.pid < $1.pid }
        let implicitProcs = liveProcesses
            .filter { $0.extractedSessionID == nil }
            .sorted { lhs, rhs in
                if lhs.isRunningActively != rhs.isRunningActively {
                    return lhs.isRunningActively
                }
                let lhsStart = lhs.startedAt ?? .distantPast
                let rhsStart = rhs.startedAt ?? .distantPast
                if lhsStart != rhsStart {
                    return lhsStart > rhsStart
                }
                return lhs.pid < rhs.pid
            }

        for proc in explicitIDProcs + implicitProcs {
            guard proc.persistentReference == nil else { continue }
            let resolvedCwd = matcher.resolvePath(proc.workingDirectory)
            let matched = matcher.match(path: resolvedCwd)

            // Enrich if this process runs inside a live peer Hammertime instance (Dev <-> Release).
            let peerManifest = proc.parentAppPID.flatMap { peersByPID[$0] }
            var matchedPeerTerminal: LivePublishedTerminal?
            if let peerManifest {
                matchedPeerTerminal = matchPeerTerminal(
                    for: proc,
                    resolvedCwd: resolvedCwd,
                    peer: peerManifest,
                    claimedPeerTerminalIDs: claimedPeerTerminalIDs,
                    homePath: normalizedHome
                )
                if let term = matchedPeerTerminal {
                    claimedPeerTerminalIDs.insert(term.tabID)
                }
            }

            let explicitSID = proc.extractedSessionID ?? matchedPeerTerminal?.resumeSessionID

            var matchedStore: StoredAgentSessionRecord?
            if let sid = explicitSID {
                let key = "\(proc.agentKind.rawValue)::\(sid)"
                if let exact = storeByKey[key] {
                    matchedStore = exact.record
                    claimedStoreKeys.insert(key)
                }
            }

            if matchedStore == nil, proc.agentKind.supportsResume {
                // Tier 1: exact canonical cwd match (preferring .working status, then freshest lastModifiedAt)
                if let exactCandidates = storeByCwd["\(proc.agentKind.rawValue)::\(resolvedCwd)"] {
                    let unclaimed = exactCandidates.filter { !claimedStoreKeys.contains($0.key) }
                    if let picked = unclaimed.first(where: { $0.record.status == .working }) ?? unclaimed.first {
                        matchedStore = picked.record
                        claimedStoreKeys.insert(picked.key)
                    }
                }
            }

            if matchedStore == nil, proc.agentKind.supportsResume {
                // Tier 2: subdirectory / worktree containment (excluding broad roots ~ and /)
                if let agentPool = storesByAgent[proc.agentKind] {
                    let containmentCandidates = agentPool.filter { candidate in
                        guard !claimedStoreKeys.contains(candidate.key) else { return false }
                        if let matchedWS = matched, candidate.matchedWorkspace?.id == matchedWS.id {
                            return true
                        }
                        return candidate.resolvedPaths.contains {
                            pathsShareRepositoryScope(resolvedCwd, $0, homePath: normalizedHome)
                        }
                    }
                    if let picked = containmentCandidates.first(where: { $0.record.status == .working }) ?? containmentCandidates.first {
                        matchedStore = picked.record
                        claimedStoreKeys.insert(picked.key)
                    }
                }
            }

            let sessionID = explicitSID ?? matchedStore?.sessionID
            if let sid = sessionID {
                claimedStoreKeys.insert("\(proc.agentKind.rawValue)::\(sid)")
            }

            let status: RadarSessionStatus
            if let peerStatus = matchedPeerTerminal?.status, peerStatus == .needsInput || peerStatus == .error {
                status = peerStatus
            } else if let storeStatus = matchedStore?.status, storeStatus == .needsInput || storeStatus == .error {
                status = storeStatus
            } else if proc.isRunningActively
                        || (matchedStore.map { now.timeIntervalSince($0.lastModifiedAt) < 15 } ?? false) {
                status = .working
            } else {
                status = .idle
            }

            let title: String
            if let peerManual = matchedPeerTerminal?.manualTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
               !peerManual.isEmpty {
                title = "\(proc.agentKind.shortTag) · \(peerManual)"
            } else if let storeTitle = matchedStore?.title, !storeTitle.isEmpty {
                title = "\(proc.agentKind.shortTag) · \(storeTitle)"
            } else if let peerSummary = matchedPeerTerminal?.summary.flatMap({ SessionTitleFormatter.format($0, maxLength: 48) }) {
                title = "\(proc.agentKind.shortTag) · \(peerSummary)"
            } else if proc.agentKind.supportsResume {
                let suffix = sessionID.map { String($0.prefix(8)) } ?? proc.workingDirectory.lastPathComponent
                title = "\(proc.agentKind.shortTag) · \(suffix)"
            } else {
                title = proc.commandLineSummary
            }

            let effectiveParentName = peerManifest?.appDisplayName ?? proc.parentAppName
            let effectiveParentBundle = peerManifest?.bundleIdentifier
            let statusDetail = buildLiveProcessDetail(
                parentAppName: effectiveParentName,
                tty: proc.tty,
                startedAt: proc.startedAt,
                status: status,
                now: now
            )

            let baseActivityAt = max(
                matchedStore?.lastModifiedAt ?? .distantPast,
                matchedPeerTerminal?.lastActivityAt ?? .distantPast
            )
            let fallbackActivity = baseActivityAt == .distantPast ? (proc.startedAt ?? now) : baseActivityAt
            let activityAt = proc.isRunningActively ? max(fallbackActivity, now) : fallbackActivity

            items.append(
                RadarSessionItem(
                    id: "proc::\(proc.pid)",
                    agentKind: proc.agentKind,
                    origin: .externalProcess(
                        pid: proc.pid,
                        tty: proc.tty,
                        parentAppName: effectiveParentName,
                        parentBundleID: effectiveParentBundle
                    ),
                    status: status,
                    title: title,
                    statusDetail: statusDetail,
                    previewText: matchedStore?.preview ?? matchedPeerTerminal?.summary,
                    workingDirectory: proc.workingDirectory,
                    matchedWorkspaceID: matched?.id,
                    matchedWorkspaceName: matched?.name,
                    branchName: matchedPeerTerminal?.branchName ?? matchedStore?.branchName,
                    sessionID: sessionID,
                    commandSummary: proc.commandLineSummary,
                    lastActivityAt: activityAt
                )
            )
        }

        // 2C. Live peer Hammertime agent terminals not paired with an OS process (e.g. newly started or pending transition)
        for peer in peerInstances {
            for term in peer.terminals where !term.isPendingRestore && !claimedPeerTerminalIDs.contains(term.tabID) {
                if term.persistentReferences?.values.contains(where: { persistentReferences.contains($0) }) == true { continue }
                guard term.agentKind.supportsResume else { continue }
                if let sid = term.resumeSessionID {
                    let key = "\(term.agentKind.rawValue)::\(sid)"
                    if claimedStoreKeys.contains(key) { continue }
                    claimedStoreKeys.insert(key)
                }
                let cwdURL = URL(fileURLWithPath: term.workingDirectoryPath).standardizedFileURL
                let resolvedCwd = matcher.resolvePath(cwdURL)
                let matched = matcher.match(path: resolvedCwd)
                let displayTitle = "\(term.agentKind.shortTag) · \(term.effectiveDisplayTitle)"
                let detail = buildLiveProcessDetail(
                    parentAppName: peer.appDisplayName,
                    tty: nil,
                    startedAt: nil,
                    status: term.status,
                    now: now
                )
                items.append(
                    RadarSessionItem(
                        id: "peer::\(peer.pid)::\(term.tabID.uuidString)",
                        agentKind: term.agentKind,
                        origin: .externalProcess(
                            pid: peer.pid,
                            tty: nil,
                            parentAppName: peer.appDisplayName,
                            parentBundleID: peer.bundleIdentifier
                        ),
                        status: term.status,
                        title: displayTitle,
                        statusDetail: detail,
                        previewText: term.summary,
                        workingDirectory: cwdURL,
                        matchedWorkspaceID: matched?.id,
                        matchedWorkspaceName: matched?.name,
                        branchName: term.branchName,
                        sessionID: term.resumeSessionID,
                        commandSummary: nil,
                        lastActivityAt: term.lastActivityAt
                    )
                )
            }
        }

        // 3. Recent stored sessions not already paired with a live external process.
        // Targeted focused-terminal suppression:
        // - Hide exact `resumeSessionID` of focused Hammertime tabs;
        // - For a focused tab without a resolved `resumeSessionID`, hide at most 1 freshest matching record (<120s),
        //   never suppressing sibling sessions of the same agent in the same workspace!
        var focusedSessionKeys: Set<String> = []
        var unidentifiedFocusedBudget: [String: Int] = [:]
        for term in internalTerminals where term.isFocused && term.agentKind.supportsResume {
            if let sid = term.resumeSessionID, !sid.isEmpty {
                focusedSessionKeys.insert("\(term.agentKind.rawValue)::\(sid)")
            } else {
                let cwdKey = "\(term.agentKind.rawValue)::\(matcher.resolvePath(term.workingDirectory))"
                unidentifiedFocusedBudget[cwdKey, default: 0] += 1
            }
        }

        var recentCountsByWorkspace: [UUID: Int] = [:]
        var unmatchedRecentCount = 0

        for indexed in indexedStores {
            let record = indexed.record
            guard !claimedStoreKeys.contains(indexed.key) else { continue }
            guard !focusedSessionKeys.contains(indexed.key) else { continue }

            // Check at-most-1 suppression for focused tabs lacking a known resumeSessionID
            if now.timeIntervalSince(record.lastModifiedAt) < 120 {
                var suppressed = false
                for path in indexed.resolvedPaths {
                    let cwdKey = "\(record.agentKind.rawValue)::\(path)"
                    if let remaining = unidentifiedFocusedBudget[cwdKey], remaining > 0 {
                        unidentifiedFocusedBudget[cwdKey] = remaining - 1
                        suppressed = true
                        break
                    }
                }
                if suppressed { continue }
            }

            let matched = indexed.matchedWorkspace
            if let wsID = matched?.id {
                let count = recentCountsByWorkspace[wsID] ?? 0
                guard count < maxRecentPerWorkspace else { continue }
                recentCountsByWorkspace[wsID] = count + 1
            } else {
                guard unmatchedRecentCount < maxUnmatchedRecent else { continue }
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
                    id: "store::\(indexed.key)",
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

    private static func matchPeerTerminal(
        for proc: LiveCLIProcessRecord,
        resolvedCwd: String,
        peer: LiveInstanceManifest,
        claimedPeerTerminalIDs: Set<UUID>,
        homePath: String
    ) -> LivePublishedTerminal? {
        let candidates = peer.terminals.filter { term in
            !term.isPendingRestore && !claimedPeerTerminalIDs.contains(term.tabID)
        }
        // 1. Exact resumeSessionID match
        if let sid = proc.extractedSessionID {
            if let exact = candidates.first(where: { $0.agentKind == proc.agentKind && $0.resumeSessionID == sid }) {
                return exact
            }
        }
        // 2. Exact cwd + matching agentKind
        if let exactCwd = candidates.first(where: {
            $0.agentKind == proc.agentKind
                && normalizePath(URL(fileURLWithPath: $0.workingDirectoryPath)) == resolvedCwd
        }) {
            return exactCwd
        }
        // 3. Exact cwd (even if peer tab didn't classify agentKind yet)
        if let anyExactCwd = candidates.first(where: {
            normalizePath(URL(fileURLWithPath: $0.workingDirectoryPath)) == resolvedCwd
        }) {
            return anyExactCwd
        }
        // 4. Subdirectory / worktree containment with same agentKind
        return candidates.first(where: {
            $0.agentKind == proc.agentKind
                && pathsShareRepositoryScope(
                    resolvedCwd,
                    normalizePath(URL(fileURLWithPath: $0.workingDirectoryPath)),
                    homePath: homePath
                )
        })
    }

    private static func pathsShareRepositoryScope(_ lhs: String, _ rhs: String, homePath: String) -> Bool {
        if lhs == rhs { return true }
        // Never allow ~ or / to swallow child repositories via prefix containment.
        if lhs == homePath || rhs == homePath || lhs == "/" || rhs == "/" {
            return false
        }
        let lhsPrefix = lhs.hasSuffix("/") ? lhs : lhs + "/"
        let rhsPrefix = rhs.hasSuffix("/") ? rhs : rhs + "/"
        return lhs.hasPrefix(rhsPrefix) || rhs.hasPrefix(lhsPrefix)
    }

    private static func normalizePath(_ url: URL) -> String {
        let resolved = FileTreeOperations.resolvedPathForContainment(url)
        if resolved.count > 1 && resolved.hasSuffix("/") {
            return String(resolved.dropLast())
        }
        return resolved
    }

    private static func buildLiveProcessDetail(
        parentAppName: String?,
        tty: String?,
        startedAt: Date?,
        status: RadarSessionStatus,
        now: Date
    ) -> String {
        var parts: [String] = [status.russianLabel]
        if let app = parentAppName, !app.isEmpty {
            parts.append(app)
        }
        if let tty, !tty.isEmpty {
            parts.append(tty)
        }
        if let started = startedAt {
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
