import Foundation
import SQLite3
import Testing
@testable import HammertimeCore

@Suite("LiveInstanceSessionRegistry")
struct LiveInstanceSessionRegistryTests {
    @Test("Publishes manifest, filters own PID, ignores wrong UID, and prunes dead peer PIDs")
    func publishesReadsAndPrunesDeadPeers() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("HTLiveRegistry-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let registry = LiveInstanceSessionRegistry(baseDirectory: tempRoot)
        let now = Date(timeIntervalSince1970: 1_760_000_000)

        let own = LiveInstanceManifest(
            pid: 1001,
            uid: 501,
            appDisplayName: "Hammertime",
            bundleIdentifier: "dev.hammertime.app",
            isDevMode: false,
            updatedAt: now,
            terminals: []
        )
        let aliveDevPeer = LiveInstanceManifest(
            pid: 2002,
            uid: 501,
            appDisplayName: "Hammertime Dev",
            bundleIdentifier: "dev.hammertime.app.dev",
            isDevMode: true,
            updatedAt: now.addingTimeInterval(10),
            terminals: [
                LivePublishedTerminal(
                    tabID: UUID(),
                    workspaceID: UUID(),
                    workspaceName: "hammertime",
                    workspaceRootPath: "/tmp/hammertime",
                    title: "[agy] hammertime",
                    manualTitle: "исправления",
                    workingDirectoryPath: "/tmp/hammertime",
                    branchName: "main",
                    agentKind: .agy,
                    resumeSessionID: "9c8edeaf-1c23-42c7-a466-4403f8eda349",
                    summary: "Фикс радара",
                    status: .working,
                    lastActivityAt: now
                ),
            ]
        )
        let deadPeer = LiveInstanceManifest(
            pid: 3003,
            uid: 501,
            appDisplayName: "Hammertime Dev",
            bundleIdentifier: "dev.hammertime.app.dev",
            isDevMode: true,
            updatedAt: now,
            terminals: []
        )
        let otherUIDPeer = LiveInstanceManifest(
            pid: 4004,
            uid: 999,
            appDisplayName: "Hammertime",
            bundleIdentifier: "dev.hammertime.app",
            isDevMode: false,
            updatedAt: now,
            terminals: []
        )

        try registry.publish(own)
        try registry.publish(aliveDevPeer)
        try registry.publish(deadPeer)
        try registry.publish(otherUIDPeer)

        let peers = registry.readPeerManifests(
            excludingPID: 1001,
            currentUID: 501,
            isAlive: { $0 == 2002 || $0 == 4004 },
            pruneStale: true
        )
        #expect(peers.count == 1)
        #expect(peers.first?.pid == 2002)
        #expect(peers.first?.terminals.first?.effectiveDisplayTitle == "исправления")

        // Dead peer manifest was pruned automatically
        #expect(!FileManager.default.fileExists(atPath: registry.manifestURL(forPID: 3003).path))
        // Clean remove on exit
        registry.remove(pid: 1001)
        #expect(!FileManager.default.fileExists(atPath: registry.manifestURL(forPID: 1001).path))
    }
}

@Suite("SessionTitleFormatter & Smart Titles")
struct SessionTitleFormatterTests {
    @Test("Cleans XML wrappers, slash commands, numbering, leading URLs, and skips low-signal replies")
    func cleansPromptsAndSkipsLowSignal() {
        let rawAgy = """
        <USER_REQUEST>
        /openspec 1. не переименовывается строчка как называется сессия
        </USER_REQUEST>
        <ADDITIONAL_METADATA>time: 15:30</ADDITIONAL_METADATA>
        """
        #expect(SessionTitleFormatter.format(rawAgy, maxLength: 48) == "Не переименовывается строчка как называется…")

        let urlPrompt = "https://github.com/tinode/chat/ давай android отредизайним, мне нужны 10 концептов"
        let formattedURL = SessionTitleFormatter.format(urlPrompt, maxLength: 44)
        #expect(formattedURL?.hasPrefix("Давай android отредизайним") == true)

        #expect(SessionTitleFormatter.isLowSignalPrompt("ок") == true)
        #expect(SessionTitleFormatter.isLowSignalPrompt("го apply") == true)
        #expect(SessionTitleFormatter.isLowSignalPrompt("подвтерждаю") == true)
        #expect(SessionTitleFormatter.isLowSignalPrompt("накати") == true)
        #expect(SessionTitleFormatter.isLowSignalPrompt("всем привет") == false)

        // Selects meaningful Cyrillic candidate over low-signal latest prompt & English fallback
        let picked = SessionTitleFormatter.selectBestTitle(
            candidates: ["го apply", "подтверждаю", "глянь треды че там спрашивают в непрочитанных"],
            fallbackTitle: "Analysing Unread Tech Lead Threads",
            maxLength: 46
        )
        #expect(picked?.hasPrefix("Глянь треды че там спрашивают") == true)
    }

    @Test("TerminalSmartTitleResolver uses detectedSessionSummary without hooks and respects manualTitle priority")
    func resolverUsesDetectedSummaryAndRespectsManualTitle() {
        let repoURL = URL(fileURLWithPath: "/tmp/personal_fedotov_page")
        let autoSession = TerminalSession(
            title: "[agy] personal_fedotov_page ⚡",
            workingDirectory: repoURL,
            foregroundProcess: "agy",
            detectedAgentKind: .agy,
            detectedResumeSessionID: "1b8bb784-4b1d-4bd5-a153-fac12b92c544",
            detectedSessionSummary: "всё таки я хочу сделать свечение на карточке"
        )
        let autoPresentation = TerminalSmartTitleResolver.resolve(
            session: autoSession,
            branchName: "main",
            workspaceName: "personal_fedotov_page"
        )
        #expect(autoPresentation.isManualTitle == false)
        #expect(autoPresentation.primaryTitle.hasPrefix("Всё таки я хочу сделать"))
        #expect(autoPresentation.contextMeta == "agy · main")

        // Manual title always overrides detectedSessionSummary & hook task
        var manualSession = autoSession
        manualSession.manualTitle = "исправления"
        manualSession.agentState.currentTask = "другая задача из хука"
        let manualPresentation = TerminalSmartTitleResolver.resolve(
            session: manualSession,
            branchName: "main",
            workspaceName: "personal_fedotov_page"
        )
        #expect(manualPresentation.isManualTitle == true)
        #expect(manualPresentation.primaryTitle == "исправления")

        // Bracketed "[agy] folder" falls back to non-default branch when no task/summary exists
        let bareAgentSession = TerminalSession(
            title: "[agy] aide-compare-demo ⚡",
            workingDirectory: URL(fileURLWithPath: "/tmp/aide-compare-demo"),
            foregroundProcess: "agy"
        )
        let branchPresentation = TerminalSmartTitleResolver.resolve(
            session: bareAgentSession,
            branchName: "feat/session-radar",
            workspaceName: "aide-compare-demo"
        )
        #expect(branchPresentation.primaryTitle == "feat/session-radar")
    }
}

@Suite("AgentSessionStoreScanner Extended")
struct AgentSessionStoreScannerExtendedTests {
    @Test("Agy scanner reads >40 sessions without starvation and extracts Russian USER_INPUT from transcript.jsonl")
    func agyReadsOver40AndUsesRussianTranscript() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("HTAgyTranscript-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)

        let dbURL = tempRoot.appendingPathComponent("conversation_summaries.db")
        let brainDir = tempRoot.appendingPathComponent("brain", isDirectory: true)
        let now = Date()
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]

        var db: OpaquePointer?
        #expect(sqlite3_open(dbURL.path, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        let createSQL = """
        CREATE TABLE conversation_summaries (
            conversation_id TEXT, title TEXT, preview TEXT, workspace_uris TEXT,
            status TEXT, not_fully_idle INTEGER, last_modified_time TEXT,
            last_user_input_time TEXT, killed INTEGER DEFAULT 0, nesting_depth INTEGER DEFAULT 0
        );
        """
        #expect(sqlite3_exec(db, createSQL, nil, nil, nil) == SQLITE_OK)

        // Insert 55 sessions across repos (would starve under old LIMIT 40!)
        for i in 0..<55 {
            let cid = String(format: "conv-%04d", i)
            let ts = iso.string(from: now.addingTimeInterval(-Double(i * 60)))
            let repoPath = (i == 50) ? "/tmp/target-repo" : "/tmp/other-repo-\(i % 5)"
            let title = (i == 50) ? "Russian Greeting" : "Session \(i)"
            let insertSQL = """
            INSERT INTO conversation_summaries VALUES (
                '\(cid)', '\(title)', '\(title)', '["file://\(repoPath)"]',
                '', 0, '\(ts)', '\(ts)', 0, 0
            );
            """
            #expect(sqlite3_exec(db, insertSQL, nil, nil, nil) == SQLITE_OK)
        }

        // Write transcript.jsonl for conv-0050 with Russian prompt + trailing low-signal ack "го apply"
        let logsDir = brainDir
            .appendingPathComponent("conv-0050/.system_generated/logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)
        let transcript = """
        {"step_index":0,"type":"USER_INPUT","content":"<USER_REQUEST>\\nПочини автопереименование вкладок в сайдбаре\\n</USER_REQUEST>"}
        {"step_index":1,"type":"PLANNER_RESPONSE","content":"ok"}
        {"step_index":2,"type":"USER_INPUT","content":"<USER_REQUEST>\\nго apply\\n</USER_REQUEST>"}
        """
        try transcript.write(to: logsDir.appendingPathComponent("transcript.jsonl"), atomically: true, encoding: .utf8)

        let records = AgentSessionStoreScanner.scanAgyDatabase(at: dbURL, brainDirectory: brainDir, now: now)
        #expect(records.count == 55)
        let target = try #require(records.first { $0.sessionID == "conv-0050" })
        #expect(target.title == "Почини автопереименование вкладок в сайдбаре")
        #expect(target.workingDirectory.path == "/tmp/target-repo")
    }

    @Test("Agy WAL snapshot fallback reads uncheckpointed WAL frames when -shm is absent")
    func agyWALSnapshotReadsUncheckpointedFramesWithoutSHM() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("HTAgyWALSnap-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)

        let dbURL = tempRoot.appendingPathComponent("conversation_summaries.db")
        let now = Date()
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        let ts = iso.string(from: now)

        // Create WAL DB, write row, disable auto-checkpoint so row stays ONLY in -wal, then copy raw .db + -wal without -shm!
        let srcDir = tempRoot.appendingPathComponent("src", isDirectory: true)
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        let srcDB = srcDir.appendingPathComponent("conversation_summaries.db")

        var db: OpaquePointer?
        #expect(sqlite3_open(srcDB.path, &db) == SQLITE_OK)
        #expect(sqlite3_exec(db, "PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0;", nil, nil, nil) == SQLITE_OK)
        let createSQL = """
        CREATE TABLE conversation_summaries (
            conversation_id TEXT, title TEXT, preview TEXT, workspace_uris TEXT,
            status TEXT, not_fully_idle INTEGER, last_modified_time TEXT,
            last_user_input_time TEXT, killed INTEGER DEFAULT 0, nesting_depth INTEGER DEFAULT 0
        );
        """
        #expect(sqlite3_exec(db, createSQL, nil, nil, nil) == SQLITE_OK)
        #expect(sqlite3_exec(db, "PRAGMA wal_checkpoint(FULL);", nil, nil, nil) == SQLITE_OK)
        let insertSQL = """
        INSERT INTO conversation_summaries VALUES (
            'wal-only-conv-1', 'WAL Session', 'Свежая сессия из WAL', '["file:///tmp/wal-repo"]',
            'CASCADE_RUN_STATUS_RUNNING', 1, '\(ts)', '\(ts)', 0, 0
        );
        """
        #expect(sqlite3_exec(db, insertSQL, nil, nil, nil) == SQLITE_OK)

        // Copy .db + -wal while open (BEFORE closing, so checkpoint hasn't flushed -wal into .db, and omit -shm!)
        let fm = FileManager.default
        try fm.copyItem(at: srcDB, to: dbURL)
        let srcWAL = URL(fileURLWithPath: srcDB.path + "-wal")
        let dstWAL = URL(fileURLWithPath: dbURL.path + "-wal")
        #expect(fm.fileExists(atPath: srcWAL.path))
        try fm.copyItem(at: srcWAL, to: dstWAL)
        sqlite3_close(db)

        // Make dbURL read-only directory/file so standard SQLITE_OPEN_READONLY cannot create -shm -> forces WAL snapshot path!
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: tempRoot.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tempRoot.path) }

        let records = AgentSessionStoreScanner.scanAgyDatabase(at: dbURL, now: now)
        let walRec = try #require(records.first { $0.sessionID == "wal-only-conv-1" })
        #expect(walRec.title == "Свежая сессия из WAL")
    }
}

@Suite("SessionRadarEngine Universal & Matching")
struct SessionRadarUniversalMatchingTests {
    @Test("Matches bare live process in subdirectory/worktree, enriches peer HT Dev manifest, and preserves sibling recent sessions when focused")
    func subdirMatchingPeerEnrichmentAndTargetedSuppression() throws {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let home = URL(fileURLWithPath: "/Users/tester")
        let wsGiga = RadarWorkspaceTarget(
            id: UUID(),
            name: "gigadude-sdk",
            rootURL: URL(fileURLWithPath: "/Users/tester/sber_projects/gigadude-sdk")
        )

        // Bare agy running in a SUBDIRECTORY of gigadude-sdk (no --conversation flag!)
        let subProc = LiveCLIProcessRecord(
            pid: 5001,
            ppid: 4000,
            uid: 501,
            tty: "ttys015",
            executablePath: "/Users/tester/.local/bin/agy",
            arguments: ["/Users/tester/.local/bin/agy"],
            workingDirectory: URL(fileURLWithPath: "/Users/tester/sber_projects/gigadude-sdk/core/ui"),
            parentAppName: "Android Studio",
            parentAppPID: 4000,
            agentKind: .agy,
            extractedSessionID: nil,
            isRunningActively: true,
            startedAt: now.addingTimeInterval(-300)
        )

        // Bare agy running inside peer Hammertime Dev in an UNOPENED workspace (/Users/tester/pet_projects/hammertime)
        let peerDevPID: Int32 = 92545
        let peerProc = LiveCLIProcessRecord(
            pid: 5002,
            ppid: peerDevPID,
            uid: 501,
            tty: "ttys066",
            executablePath: "/Users/tester/.local/bin/agy",
            arguments: ["/Users/tester/.local/bin/agy"],
            workingDirectory: URL(fileURLWithPath: "/Users/tester/pet_projects/hammertime"),
            parentAppName: "Hammertime-Dev",
            parentAppPID: peerDevPID,
            agentKind: .agy,
            extractedSessionID: nil,
            isRunningActively: true,
            startedAt: now.addingTimeInterval(-120)
        )

        let peerManifest = LiveInstanceManifest(
            pid: peerDevPID,
            uid: 501,
            appDisplayName: "Hammertime Dev",
            bundleIdentifier: "dev.hammertime.app.dev",
            isDevMode: true,
            updatedAt: now,
            terminals: [
                LivePublishedTerminal(
                    tabID: UUID(),
                    workspaceID: UUID(),
                    workspaceName: "hammertime",
                    workspaceRootPath: "/Users/tester/pet_projects/hammertime",
                    title: "[agy] hammertime",
                    manualTitle: "исправления",
                    workingDirectoryPath: "/Users/tester/pet_projects/hammertime",
                    branchName: "main",
                    agentKind: .agy,
                    resumeSessionID: "9c8edeaf-1c23-42c7-a466-4403f8eda349",
                    summary: "Синхронизация Dev и Release",
                    status: .working,
                    lastActivityAt: now
                ),
            ]
        )

        // Focused Hammertime tab in gigadude-sdk with a KNOWN resumeSessionID ("focused-sid")
        let focusedTab = RadarInternalTerminalSnapshot(
            workspaceID: wsGiga.id,
            workspaceName: wsGiga.name,
            tabID: UUID(),
            title: "Текущая задача",
            statusText: "Агент работает…",
            severity: .working,
            workingDirectory: wsGiga.rootURL,
            branchName: "main",
            isFocused: true,
            agentKind: .agy,
            resumeSessionID: "focused-sid",
            lastActivityAt: now
        )

        let stored: [StoredAgentSessionRecord] = [
            // Active store for subProc (stored at repo root, NOT subdir!)
            StoredAgentSessionRecord(
                agentKind: .agy,
                sessionID: "subproc-sid",
                workingDirectory: wsGiga.rootURL,
                title: "Анализ тредов в гигадюде",
                status: .working,
                lastModifiedAt: now.addingTimeInterval(-10),
                storeName: "agy DB"
            ),
            // Store for focused tab -> MUST be suppressed
            StoredAgentSessionRecord(
                agentKind: .agy,
                sessionID: "focused-sid",
                workingDirectory: wsGiga.rootURL,
                title: "Текущая задача",
                status: .working,
                lastModifiedAt: now.addingTimeInterval(-5),
                storeName: "agy DB"
            ),
            // Sibling recent session updated 30s ago in same repo -> MUST NOT be suppressed!
            StoredAgentSessionRecord(
                agentKind: .agy,
                sessionID: "sibling-sid",
                workingDirectory: wsGiga.rootURL,
                title: "Продавливание заявки TPDZO",
                status: .recent,
                lastModifiedAt: now.addingTimeInterval(-30),
                storeName: "agy DB"
            ),
        ]

        let snapshot = SessionRadarEngine.aggregate(
            workspaces: [wsGiga],
            internalTerminals: [focusedTab],
            liveProcesses: [subProc, peerProc],
            storedSessions: stored,
            peerInstances: [peerManifest],
            now: now,
            homeDirectory: home
        )

        // 1. Subdir process matched repo-root store -> got sessionID and "Подхватить"!
        let subItem = try #require(snapshot.items.first { $0.id == "proc::5001" })
        #expect(subItem.sessionID == "subproc-sid")
        #expect(subItem.primaryActionTitle == "Подхватить")
        #expect(subItem.compactDisplayTitle == "Анализ тредов в гигадюде")

        // 2. Peer Hammertime Dev process appeared in unmatchedExternalAndRecentItems with custom name & "HT Dev" badge!
        let peerItem = try #require(snapshot.unmatchedExternalAndRecentItems.first { $0.id == "proc::5002" })
        #expect(peerItem.sessionID == "9c8edeaf-1c23-42c7-a466-4403f8eda349")
        #expect(peerItem.origin.shortBadge == "HT Dev")
        #expect(peerItem.compactDisplayTitle == "исправления")
        #expect(peerItem.branchName == "main")

        // 3. Focused session suppressed, sibling recent session preserved!
        #expect(!snapshot.items.contains { $0.sessionID == "focused-sid" })
        #expect(snapshot.externalItems(forWorkspaceID: wsGiga.id).contains { $0.sessionID == "sibling-sid" })
    }
}
