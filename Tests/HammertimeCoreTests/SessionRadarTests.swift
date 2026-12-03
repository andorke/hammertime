import Foundation
import SQLite3
import Testing
@testable import HammertimeCore

@Suite("SessionRadar")
struct SessionRadarTests {
    @Test("Persistent leaves deduplicate child processes and peer manifests; reconnect never resumes")
    func persistentLeaves() {
        let reference = PersistentTerminalReference(namespaceID: UUID(), runtimeID: "test", leafID: UUID())
        let owner = PersistentTerminalOwner(instanceID: UUID(), process: .init(pid: 700, uid: 501, startSeconds: 1, startMicroseconds: 0), bundleID: "dev.hammertime.app.dev")
        let record = PersistentTerminalRecord(reference: reference, sessionID: reference.leafID,
            tabID: UUID(), workspaceID: UUID(), workingDirectoryPath: "/repo", state: .running, owner: owner)
        let process = LiveCLIProcessRecord(pid: 710, ppid: 709, uid: 501, tty: "ttys001",
            executablePath: "/bin/codex", arguments: ["codex", "resume", "session-one"],
            workingDirectory: URL(fileURLWithPath: "/repo"), parentAppName: nil, parentAppPID: nil,
            agentKind: .codex, extractedSessionID: "session-one", isRunningActively: true, startedAt: nil,
            persistentReference: reference)
        let peer = LiveInstanceManifest(pid: 700, appDisplayName: "Hammertime Dev", bundleIdentifier: owner.bundleID,
            isDevMode: true, terminals: [LivePublishedTerminal(tabID: record.tabID, workspaceID: record.workspaceID,
                workspaceName: "repo", workspaceRootPath: "/repo", title: "work", workingDirectoryPath: "/repo",
                agentKind: .codex, resumeSessionID: "session-one", status: .working, lastActivityAt: Date(),
                persistentReferences: [reference.leafID: reference])])
        let snapshot = SessionRadarEngine.aggregate(workspaces: [], internalTerminals: [],
            liveProcesses: [process, process], storedSessions: [], peerInstances: [peer], persistentRecords: [record])
        #expect(snapshot.items.count == 1)
        #expect(snapshot.items.first?.origin == .persistentTerminal(reference: reference, owner: owner))
        #expect(snapshot.items.first?.resumeCommand == nil)
        #expect(snapshot.items.first?.primaryActionTitle == "Перейти")
        var orphan = record
        orphan.owner = nil
        let detached = SessionRadarEngine.aggregate(workspaces: [], internalTerminals: [], liveProcesses: [process],
            storedSessions: [], persistentRecords: [orphan])
        #expect(detached.items.first?.primaryActionTitle == "Подключиться")
        #expect(detached.items.first?.resumeCommand == nil)
        #expect(detached.items.first?.origin.isLiveExternalProcess == false)
    }

    @Test("Two persistent agents in the same directory retain their leaf identity")
    func persistentMetadataUsesIdentity() {
        let first = PersistentTerminalReference(namespaceID: UUID(), runtimeID: "test", leafID: UUID())
        let second = PersistentTerminalReference(namespaceID: first.namespaceID, runtimeID: "test", leafID: UUID())
        let cwd = URL(fileURLWithPath: "/repo")
        let processes = [first, second].enumerated().map { index, reference in
            LiveCLIProcessRecord(pid: Int32(800 + index), ppid: 790, uid: 501, tty: "ttys001",
                executablePath: "/bin/codex", arguments: ["codex"], workingDirectory: cwd,
                parentAppName: nil, parentAppPID: nil, agentKind: .codex, extractedSessionID: "session-\(index)",
                isRunningActively: true, startedAt: nil, persistentReference: reference)
        }
        let candidates = [second, first].map { reference in
            InternalTerminalResumeCandidate(tabID: reference.leafID, workingDirectory: cwd, inferredAgentKind: .codex,
                                            persistentReference: reference)
        }
        let resolved = SessionRadarEngine.matchInternalTerminalSessions(candidates: candidates, ownProcesses: processes, storedSessions: [])
        #expect(resolved[first.leafID]?.resumeSessionID == "session-0")
        #expect(resolved[second.leafID]?.resumeSessionID == "session-1")
    }

    @Test("Builds safely quoted resume commands and rejects invalid session IDs")
    func buildsSafeResumeCommands() {
        #expect(
            SessionRadarResumeCommandBuilder.buildCommand(
                agentKind: .agy,
                sessionID: "9c8edeaf-1c23-42c7-a466-4403f8eda349"
            ) == "agy --conversation 9c8edeaf-1c23-42c7-a466-4403f8eda349"
        )
        #expect(
            SessionRadarResumeCommandBuilder.buildCommand(
                agentKind: .codex,
                sessionID: "01a1f40f-1917-78c3-8c89-8eb2dc632a7c"
            ) == "codex resume 01a1f40f-1917-78c3-8c89-8eb2dc632a7c"
        )
        #expect(
            SessionRadarResumeCommandBuilder.buildCommand(
                agentKind: .claude,
                sessionID: "bab232db-3d27-4c3b-b4da-256c18c30707"
            ) == "claude --resume bab232db-3d27-4c3b-b4da-256c18c30707"
        )
        #expect(
            SessionRadarResumeCommandBuilder.buildCommand(
                agentKind: .opencode,
                sessionID: "oc_9f4b21"
            ) == "opencode -s oc_9f4b21"
        )
        #expect(SessionRadarResumeCommandBuilder.buildCommand(agentKind: .genericCLI, sessionID: "123") == nil)
        #expect(SessionRadarResumeCommandBuilder.buildCommand(agentKind: .codex, sessionID: nil) == nil)
        #expect(SessionRadarResumeCommandBuilder.buildCommand(agentKind: .codex, sessionID: "bad; rm -rf /") == nil)
        #expect(SessionRadarResumeCommandBuilder.buildCommand(agentKind: .agy, sessionID: "abc\nxyz") == nil)
        #expect(KeybindingAction.openSessionRadar.defaultShortcut == KeybindingShortcut(key: "a", modifiers: [.command, .shift]))
    }

    @Test("Classifies CLI agent processes, extracts session UUIDs, and ignores daemons/MCP helpers")
    func classifiesProcessesAndExtractsUUIDs() {
        let codex = MacOSProcessScanner.classifyProcess(
            executablePath: "/Users/me/.nvm/bin/codex",
            arguments: ["codex", "--no-daemon", "resume", "01a1f40f-1917-78c3-8c89-8eb2dc632a7c"],
            hasTTY: true
        )
        #expect(codex == .init(agentKind: .codex, sessionID: "01a1f40f-1917-78c3-8c89-8eb2dc632a7c"))

        let agy = MacOSProcessScanner.classifyProcess(
            executablePath: "/Users/me/.local/bin/agy",
            arguments: ["agy", "--conversation", "9c8edeaf-1c23-42c7-a466-4403f8eda349"],
            hasTTY: true
        )
        #expect(agy == .init(agentKind: .agy, sessionID: "9c8edeaf-1c23-42c7-a466-4403f8eda349"))

        let claude = MacOSProcessScanner.classifyProcess(
            executablePath: "/Users/me/.local/bin/claude",
            arguments: ["claude", "--resume=bab232db-3d27-4c3b-b4da-256c18c30707"],
            hasTTY: true
        )
        #expect(claude == .init(agentKind: .claude, sessionID: "bab232db-3d27-4c3b-b4da-256c18c30707"))

        // Daemons & MCP servers must be excluded
        #expect(
            MacOSProcessScanner.classifyProcess(
                executablePath: "/Users/me/bin/codex",
                arguments: ["codex", "app-server", "--remote-control"],
                hasTTY: false
            ) == nil
        )
        #expect(
            MacOSProcessScanner.classifyProcess(
                executablePath: "/Users/me/.local/bin/agy",
                arguments: ["agy", "remote-control", "serve"],
                hasTTY: false
            ) == nil
        )
        #expect(
            MacOSProcessScanner.classifyProcess(
                executablePath: "/Users/me/.local/bin/claude",
                arguments: ["claude", "--chrome-native-host"],
                hasTTY: false
            ) == nil
        )

        // Dev servers are classified as genericCLI
        let nextDev = MacOSProcessScanner.classifyProcess(
            executablePath: "/usr/local/bin/node",
            arguments: ["node", "/repo/node_modules/.bin/next", "dev", "--port", "28446"],
            hasTTY: false
        )
        #expect(nextDev == .init(agentKind: .genericCLI, sessionID: nil))

        // Parent .app bundle name extraction
        #expect(
            MacOSProcessScanner.extractAppBundleName(
                fromExecutablePath: "/Applications/Android Studio.app/Contents/MacOS/studio"
            ) == "Android Studio"
        )
        #expect(
            MacOSProcessScanner.extractAppBundleName(
                fromExecutablePath: "/Applications/Visual Studio Code.app/Contents/MacOS/Electron"
            ) == "Visual Studio Code"
        )
    }

    @Test("Scans temporary agy SQLite, Codex JSONL, and Claude JSONL fixtures read-only")
    func scansLocalAgentStores() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("hammertime-radar-stores-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let repoURL = tmp.appendingPathComponent("demo-repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repoURL, withIntermediateDirectories: true)
        let now = Date()

        // 1. agy SQLite fixture
        let agyDB = tmp.appendingPathComponent("conversation_summaries.db")
        var db: OpaquePointer?
        #expect(sqlite3_open(agyDB.path, &db) == SQLITE_OK)
        let createSQL = """
        CREATE TABLE conversation_summaries (
            conversation_id TEXT PRIMARY KEY,
            title TEXT NOT NULL DEFAULT '',
            preview TEXT NOT NULL DEFAULT '',
            workspace_uris TEXT NOT NULL DEFAULT '',
            status TEXT NOT NULL DEFAULT '',
            not_fully_idle INTEGER NOT NULL DEFAULT 0,
            killed INTEGER NOT NULL DEFAULT 0,
            last_modified_time TEXT NOT NULL DEFAULT ''
        );
        """
        #expect(sqlite3_exec(db, createSQL, nil, nil, nil) == SQLITE_OK)
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        let ts = iso.string(from: now.addingTimeInterval(-30)).replacingOccurrences(of: "T", with: " ")
        let urisJSON = "[\"file://\(repoURL.path)\"]"
        let insertSQL = """
        INSERT INTO conversation_summaries
        (conversation_id, title, preview, workspace_uris, status, not_fully_idle, killed, last_modified_time)
        VALUES ('9c8edeaf-1c23-42c7-a466-4403f8eda349', 'Фикс Diff', 'Добавили подсветку Kotlin', '\(urisJSON)', 'CASCADE_RUN_STATUS_RUNNING', 1, 0, '\(ts)');
        """
        #expect(sqlite3_exec(db, insertSQL, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(db)

        // 2. Codex JSONL fixture
        let codexDir = tmp.appendingPathComponent("codex-sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: codexDir, withIntermediateDirectories: true)
        let codexFile = codexDir.appendingPathComponent("rollout-2026-12-02-01a1f40f-1917-78c3-8c89-8eb2dc632a7c.jsonl")
        let codexLines = """
        {"type":"session_meta","payload":{"id":"01a1f40f-1917-78c3-8c89-8eb2dc632a7c","cwd":"\(repoURL.path)","git":{"branch":"FSDK-617"}}}
        {"type":"event_msg","payload":{"type":"user_message","message":"Поправь retry в DeviceControl.kt"}}
        {"type":"event_msg","payload":{"type":"agent_message","message":"18/18 тестов зелёные"}}
        """
        try codexLines.write(to: codexFile, atomically: true, encoding: .utf8)

        // 3. Claude JSONL fixture
        let claudeDir = tmp.appendingPathComponent("claude-projects", isDirectory: true)
        let encodedDir = claudeDir.appendingPathComponent(
            AgentSessionStoreScanner.encodeClaudeProjectDirName(for: repoURL),
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: encodedDir, withIntermediateDirectories: true)
        let claudeFile = encodedDir.appendingPathComponent("bab232db-3d27-4c3b-b4da-256c18c30707.jsonl")
        let claudeLines = """
        {"type":"custom-title","sessionId":"bab232db-3d27-4c3b-b4da-256c18c30707","customTitle":"Рефакторинг Stage"}
        {"type":"last-prompt","sessionId":"bab232db-3d27-4c3b-b4da-256c18c30707","lastPrompt":"Сделай drag and drop"}
        """
        try claudeLines.write(to: claudeFile, atomically: true, encoding: .utf8)

        let locations = AgentSessionStoreLocations(
            agyDatabaseURL: agyDB,
            codexSessionsDirectory: codexDir,
            claudeProjectsDirectory: claudeDir
        )
        let records = AgentSessionStoreScanner.scanRecentSessions(
            locations: locations,
            workspaceRoots: [repoURL],
            now: now
        )

        #expect(records.count == 3)
        let agyRec = records.first { $0.agentKind == .agy }
        #expect(agyRec?.sessionID == "9c8edeaf-1c23-42c7-a466-4403f8eda349")
        #expect(agyRec?.title == "Фикс Diff")
        #expect(agyRec?.status == .working)

        let codexRec = records.first { $0.agentKind == .codex }
        #expect(codexRec?.sessionID == "01a1f40f-1917-78c3-8c89-8eb2dc632a7c")
        #expect(codexRec?.branchName == "FSDK-617")
        #expect(codexRec?.preview == "18/18 тестов зелёные")

        let claudeRec = records.first { $0.agentKind == .claude }
        #expect(claudeRec?.sessionID == "bab232db-3d27-4c3b-b4da-256c18c30707")
        #expect(claudeRec?.title == "Рефакторинг Stage")
        #expect(claudeRec?.preview == "Сделай drag and drop")
    }

    @Test("Aggregates background tabs, live external processes, and recent history matched to workspaces and worktrees")
    func aggregatesAndMatchesWorkspaces() {
        let wsID = UUID()
        let rootURL = URL(fileURLWithPath: "/tmp/hammertime-radar-ws")
        let wtURL = URL(fileURLWithPath: "/tmp/hammertime-radar-ws/.worktrees/wt-feature")
        let workspace = RadarWorkspaceTarget(
            id: wsID,
            name: "hammertime",
            rootURL: rootURL,
            additionalRootURLs: [wtURL]
        )

        let now = Date()
        let focusedTabID = UUID()
        let bgTabID = UUID()

        let internals = [
            RadarInternalTerminalSnapshot(
                workspaceID: wsID,
                workspaceName: "hammertime",
                tabID: focusedTabID,
                title: "agy main",
                statusText: "Агент работает…",
                severity: .working,
                workingDirectory: rootURL,
                branchName: "main",
                isFocused: true,
                agentKind: .agy,
                lastActivityAt: now
            ),
            RadarInternalTerminalSnapshot(
                workspaceID: wsID,
                workspaceName: "hammertime",
                tabID: bgTabID,
                title: "codex tests",
                statusText: "Ждёт ваш ответ",
                severity: .attention,
                workingDirectory: wtURL,
                branchName: "wt/feature",
                isFocused: false,
                agentKind: .codex,
                lastActivityAt: now.addingTimeInterval(-12)
            ),
        ]

        let liveProc = LiveCLIProcessRecord(
            pid: 4242,
            ppid: 100,
            uid: 501,
            tty: "ttys002",
            executablePath: "/usr/local/bin/codex",
            arguments: ["codex", "--no-daemon", "resume", "01a1f40f-1917-78c3-8c89-8eb2dc632a7c"],
            workingDirectory: wtURL.appendingPathComponent("Sources"),
            parentAppName: "Android Studio",
            parentAppPID: 99,
            agentKind: .codex,
            extractedSessionID: "01a1f40f-1917-78c3-8c89-8eb2dc632a7c",
            isRunningActively: false,
            startedAt: now.addingTimeInterval(-180)
        )

        let stored = [
            // Matched with liveProc -> should merge, not duplicate!
            StoredAgentSessionRecord(
                agentKind: .codex,
                sessionID: "01a1f40f-1917-78c3-8c89-8eb2dc632a7c",
                workingDirectory: wtURL,
                title: "Фикс worktree",
                preview: "Ждёт подтверждения",
                branchName: "wt/feature",
                status: .needsInput,
                lastModifiedAt: now.addingTimeInterval(-40),
                storeName: "Codex JSONL"
            ),
            // Standalone recent claude session -> appears as recentHistory
            StoredAgentSessionRecord(
                agentKind: .claude,
                sessionID: "bab232db-3d27-4c3b-b4da-256c18c30707",
                workingDirectory: rootURL,
                title: "Ревью PR",
                preview: "Готово",
                branchName: "main",
                status: .recent,
                lastModifiedAt: now.addingTimeInterval(-600),
                storeName: "Claude JSONL"
            ),
        ]

        let snapshot = SessionRadarEngine.aggregate(
            workspaces: [workspace],
            internalTerminals: internals,
            liveProcesses: [liveProc],
            storedSessions: stored,
            now: now
        )

        // Expect 3 items: bgTab (not focused), liveProc (merged with codex store), recent claude store.
        #expect(snapshot.items.count == 3)
        #expect(snapshot.items.allSatisfy { $0.matchedWorkspaceID == wsID })
        #expect(snapshot.externalItems(forWorkspaceID: wsID).count == 2)
        #expect(snapshot.liveExternalCount == 1)

        let procItem = snapshot.items.first { $0.id == "proc::4242" }
        #expect(procItem?.origin.shortBadge == "AS")
        #expect(procItem?.status == .needsInput)
        #expect(procItem?.previewText == "Ждёт подтверждения")
        #expect(procItem?.resumeCommand == "codex resume 01a1f40f-1917-78c3-8c89-8eb2dc632a7c")

        let bgItem = snapshot.items.first { $0.id == "ht::\(bgTabID.uuidString)" }
        #expect(bgItem?.primaryActionTitle == "Перейти")

        let recentItem = snapshot.items.first { $0.agentKind == .claude }
        #expect(recentItem?.primaryActionTitle == "Продолжить")
        #expect(recentItem?.resumeCommand == "claude --resume bab232db-3d27-4c3b-b4da-256c18c30707")
    }

    @Test("Reads WAL-mode agy DB without -shm via immutable URI fallback, filters subagents, and scans old Codex folders by mtime")
    func scansWalAgyFallbackAndRecursiveCodex() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("hammertime-radar-wal-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let repoURL = tmp.appendingPathComponent("wal-repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repoURL, withIntermediateDirectories: true)
        let now = Date()

        // 1. WAL-mode SQLite DB in a read-only directory (no -shm can be created -> triggers immutable fallback!)
        let roDir = tmp.appendingPathComponent("ro-db-dir", isDirectory: true)
        try FileManager.default.createDirectory(at: roDir, withIntermediateDirectories: true)
        let agyDB = roDir.appendingPathComponent("conversation_summaries.db")
        var db: OpaquePointer?
        #expect(sqlite3_open(agyDB.path, &db) == SQLITE_OK)
        #expect(sqlite3_exec(db, "PRAGMA journal_mode=WAL;", nil, nil, nil) == SQLITE_OK)
        let createSQL = """
        CREATE TABLE conversation_summaries (
            conversation_id TEXT PRIMARY KEY,
            title TEXT NOT NULL DEFAULT '',
            preview TEXT NOT NULL DEFAULT '',
            workspace_uris TEXT NOT NULL DEFAULT '',
            status TEXT NOT NULL DEFAULT '',
            not_fully_idle INTEGER NOT NULL DEFAULT 0,
            killed INTEGER NOT NULL DEFAULT 0,
            nesting_depth INTEGER NOT NULL DEFAULT 0,
            last_modified_time TEXT NOT NULL DEFAULT '',
            last_user_input_time TEXT NOT NULL DEFAULT ''
        );
        """
        #expect(sqlite3_exec(db, createSQL, nil, nil, nil) == SQLITE_OK)
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        let oldModified = iso.string(from: now.addingTimeInterval(-3600)).replacingOccurrences(of: "T", with: " ")
        let newerInput = iso.string(from: now.addingTimeInterval(-120)).replacingOccurrences(of: "T", with: " ")
        let urisJSON = "[\"file://\(repoURL.path)\"]"
        let insertMain = """
        INSERT INTO conversation_summaries
        (conversation_id, title, preview, workspace_uris, status, not_fully_idle, killed, nesting_depth, last_modified_time, last_user_input_time)
        VALUES ('11111111-1111-4111-8111-111111111111', 'Main Task', 'Updated recently', '\(urisJSON)', 'CASCADE_RUN_STATUS_IDLE', 0, 0, 0, '\(oldModified)', '\(newerInput)');
        """
        let insertSubagent = """
        INSERT INTO conversation_summaries
        (conversation_id, title, preview, workspace_uris, status, not_fully_idle, killed, nesting_depth, last_modified_time, last_user_input_time)
        VALUES ('22222222-2222-4222-8222-222222222222', '', 'Internal subagent', '\(urisJSON)', 'CASCADE_RUN_STATUS_IDLE', 0, 0, 1, '\(newerInput)', '0001-01-01 00:00:00+00:00');
        """
        #expect(sqlite3_exec(db, insertMain, nil, nil, nil) == SQLITE_OK)
        #expect(sqlite3_exec(db, insertSubagent, nil, nil, nil) == SQLITE_OK)
        #expect(sqlite3_exec(db, "PRAGMA wal_checkpoint(TRUNCATE);", nil, nil, nil) == SQLITE_OK)
        sqlite3_close(db)
        // Remove -wal/-shm and lock directory read-only so standard read-only WAL prepare returns SQLITE_CANTOPEN
        try? FileManager.default.removeItem(atPath: agyDB.path + "-shm")
        try? FileManager.default.removeItem(atPath: agyDB.path + "-wal")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: roDir.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: roDir.path) }

        let agyRecords = AgentSessionStoreScanner.scanAgyDatabase(at: agyDB, now: now)
        #expect(agyRecords.count == 1)
        #expect(agyRecords[0].sessionID == "11111111-1111-4111-8111-111111111111")
        #expect(agyRecords[0].title == "Main Task")
        // Activity date picks newer last_user_input_time (~2m ago) rather than older last_modified_time (~1h ago)
        #expect(abs(now.timeIntervalSince(agyRecords[0].lastModifiedAt) - 120) < 5)

        // 2. Codex file inside a folder from 15 days ago but freshly modified today
        let codexDir = tmp.appendingPathComponent("codex-sessions", isDirectory: true)
        let oldFolder = codexDir.appendingPathComponent("2025/01/15", isDirectory: true)
        try FileManager.default.createDirectory(at: oldFolder, withIntermediateDirectories: true)
        let codexFile = oldFolder.appendingPathComponent("rollout-2025-01-15-33333333-3333-4333-8333-333333333333.jsonl")
        let codexLines = """
        {"type":"session_meta","payload":{"id":"33333333-3333-4333-8333-333333333333","cwd":"\(repoURL.path)","git":{"branch":"feat/resumed"}}}
        {"type":"event_msg","payload":{"type":"user_message","message":"Продолжаем старую ветку"}}
        """
        try codexLines.write(to: codexFile, atomically: true, encoding: .utf8)

        let codexRecords = AgentSessionStoreScanner.scanCodexSessions(in: codexDir, now: now)
        #expect(codexRecords.count == 1)
        #expect(codexRecords[0].sessionID == "33333333-3333-4333-8333-333333333333")
        #expect(codexRecords[0].branchName == "feat/resumed")
    }

    @Test("Sorts radar items strictly by last-used time and prevents home workspace from swallowing nested repos")
    func sortsByLastUsedAndIsolatesHomeWorkspace() {
        let now = Date()
        let fakeHome = URL(fileURLWithPath: "/tmp/fake-home-user")
        let homeWS = RadarWorkspaceTarget(id: UUID(), name: "fake-home-user", rootURL: fakeHome)
        let nestedRepo = fakeHome.appendingPathComponent("other-unopened-repo")

        let stored = [
            // Older session in ~ directly (created later? irrelevant — lastModifiedAt = -600s)
            StoredAgentSessionRecord(
                agentKind: .codex,
                sessionID: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
                workingDirectory: fakeHome,
                title: "Older Home Session",
                status: .needsInput,
                lastModifiedAt: now.addingTimeInterval(-600),
                storeName: "Codex JSONL"
            ),
            // Newer session in ~ directly (lastModifiedAt = -30s -> MUST come first despite status .recent!)
            StoredAgentSessionRecord(
                agentKind: .agy,
                sessionID: "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb",
                workingDirectory: fakeHome,
                title: "Newest Home Session",
                status: .recent,
                lastModifiedAt: now.addingTimeInterval(-30),
                storeName: "agy DB"
            ),
            // Session in nested ~/other-unopened-repo -> must NOT match homeWS!
            StoredAgentSessionRecord(
                agentKind: .agy,
                sessionID: "cccccccc-cccc-4ccc-8ccc-cccccccccccc",
                workingDirectory: nestedRepo,
                title: "Nested Repo Session",
                status: .recent,
                lastModifiedAt: now.addingTimeInterval(-10),
                storeName: "agy DB"
            ),
        ]

        let snapshot = SessionRadarEngine.aggregate(
            workspaces: [homeWS],
            internalTerminals: [],
            liveProcesses: [],
            storedSessions: stored,
            now: now,
            homeDirectory: fakeHome
        )

        // Overall sort is strictly by lastActivityAt desc: nested (-10s), newest home (-30s), older home (-600s)
        #expect(snapshot.items.map(\.sessionID) == [
            "cccccccc-cccc-4ccc-8ccc-cccccccccccc",
            "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb",
            "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
        ])

        // Only the two exact home sessions belong to homeWS; ~/other-unopened-repo stays unmatched
        let homeItems = snapshot.externalItems(forWorkspaceID: homeWS.id)
        #expect(homeItems.map(\.sessionID) == [
            "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb",
            "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
        ])
        let nestedItem = snapshot.items.first { $0.sessionID == "cccccccc-cccc-4ccc-8ccc-cccccccccccc" }
        #expect(nestedItem?.matchedWorkspaceID == nil)

        // Russian age helper formats multi-day ages cleanly
        #expect(SessionRadarEngine.formatRussianAge(3 * 24 * 3600) == "3 д назад")
    }

    @Test("Assigns unique resumeSessionIDs across multiple open tabs of the same agent in the same directory")
    func assignsUniqueResumeSessionIDsPerTab() {
        let now = Date()
        let repo = URL(fileURLWithPath: "/tmp/shared-agent-repo")
        let tab1 = UUID()
        let tab2 = UUID()

        let candidates = [
            InternalTerminalResumeCandidate(tabID: tab1, workingDirectory: repo, inferredAgentKind: .agy),
            InternalTerminalResumeCandidate(tabID: tab2, workingDirectory: repo, inferredAgentKind: .agy),
        ]
        let stores = [
            StoredAgentSessionRecord(
                agentKind: .agy,
                sessionID: "11111111-1111-4111-8111-111111111111",
                workingDirectory: repo,
                title: "исправления",
                status: .working,
                lastModifiedAt: now.addingTimeInterval(-10),
                storeName: "agy DB"
            ),
            StoredAgentSessionRecord(
                agentKind: .agy,
                sessionID: "22222222-2222-4222-8222-222222222222",
                workingDirectory: repo,
                title: "фичи",
                status: .working,
                lastModifiedAt: now.addingTimeInterval(-40),
                storeName: "agy DB"
            ),
        ]

        let resolved = SessionRadarEngine.matchInternalTerminalSessions(
            candidates: candidates,
            ownProcesses: [],
            storedSessions: stores
        )
        #expect(resolved[tab1]?.resumeSessionID == "11111111-1111-4111-8111-111111111111")
        #expect(resolved[tab2]?.resumeSessionID == "22222222-2222-4222-8222-222222222222")
        #expect(resolved[tab1]?.resumeSessionID != resolved[tab2]?.resumeSessionID)
    }
}
