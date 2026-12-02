import Foundation
import SQLite3
import Testing
@testable import HammertimeCore

@Suite("SessionRadar")
struct SessionRadarTests {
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
}
