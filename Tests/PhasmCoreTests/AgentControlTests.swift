import Darwin
import Foundation
import Testing
@testable import PhasmCore

@Suite("AgentControl")
struct AgentControlTests {
    @Test("PhasmConfig defaults enableAgentControl to false and parses TOML variants")
    func configFeatureFlagParsing() {
        let defaultConfig = PhasmConfig()
        #expect(!defaultConfig.enableAgentControl)

        let topLevel = PhasmConfigLoader.parse("enable_agent_control = true\n")
        #expect(topLevel.enableAgentControl)

        let featuresSection = PhasmConfigLoader.parse("""
        [features]
        agent_control = true
        """)
        #expect(featuresSection.enableAgentControl)

        let experimentalSection = PhasmConfigLoader.parse("""
        [experimental]
        agent_control = true
        """)
        #expect(experimentalSection.enableAgentControl)

        let disabled = PhasmConfigLoader.parse("""
        enable_agent_control = true
        [features]
        agent_control = false
        """)
        #expect(!disabled.enableAgentControl)
    }

    @Test("AgentSessionState transitions across full task and subagent lifecycle")
    func agentSessionStateLifecycle() {
        var state = AgentSessionState()
        #expect(state.status == .idle)
        #expect(!state.isActiveOrAnnotated)

        state.applyAgentEvent(ControlAgentEvent(
            event: .taskStart,
            title: "  Refactor\n   auth   middleware  "
        ))
        #expect(state.status == .working)
        #expect(state.currentTask == "Refactor auth middleware")
        #expect(state.attentionReason == nil)

        state.applyAgentEvent(ControlAgentEvent(
            event: .subagentStart,
            title: "Explore codebase",
            agentID: "sub-1"
        ))
        state.applyAgentEvent(ControlAgentEvent(
            event: .subagentStart,
            title: "Run tests",
            agentID: "sub-2"
        ))
        #expect(state.subagents.count == 2)
        #expect(state.subagents[0].status == .working)
        #expect(state.subagents[1].status == .working)

        state.applyAgentEvent(ControlAgentEvent(
            event: .subagentEnd,
            agentID: "sub-1"
        ))
        #expect(state.subagents[0].status == .done)
        #expect(state.subagents[1].status == .working)

        state.applyAgentEvent(ControlAgentEvent(
            event: .needsInput,
            reason: "Approve bash command"
        ))
        #expect(state.status == .needsInput)
        #expect(state.attentionReason == "Approve bash command")
        #expect(state.displaySubtitle == "Approve bash command")
        #expect(state.needsAttention)

        state.applyAgentEvent(ControlAgentEvent(event: .taskEnd))
        #expect(state.status == .done)
        #expect(state.attentionReason == nil)
        #expect(state.subagents.allSatisfy { $0.status == .done })

        state.applyAgentEvent(ControlAgentEvent(
            event: .error,
            reason: "Tool execution failed"
        ))
        #expect(state.status == .error)
        #expect(state.attentionReason == "Tool execution failed")

        state.applyAgentEvent(ControlAgentEvent(event: .idle))
        #expect(state.status == .idle)
        #expect(state.attentionReason == nil)

        // Starting a new task cleans up completed subagents
        state.applyAgentEvent(ControlAgentEvent(event: .taskStart, title: "Next task"))
        #expect(state.subagents.isEmpty)
        #expect(state.currentTask == "Next task")
    }

    @Test("AppWorkspaceState nextAttentionTerminal prioritizes urgent over done and focus clears done")
    func attentionQueueAndFocusClearing() {
        let root = URL(fileURLWithPath: "/tmp/ws")
        var ws = WorkspaceContext(rootURL: root)

        let sessionIdle = TerminalSession(title: "Idle", workingDirectory: root)
        let sessionDone = TerminalSession(title: "Done", workingDirectory: root)
        let sessionNeedsInput = TerminalSession(title: "NeedsInput", workingDirectory: root)
        let sessionError = TerminalSession(title: "Error", workingDirectory: root)

        let tabIdle = ws.openTerminal(sessionIdle)
        let tabDone = ws.openTerminal(sessionDone)
        let tabNeedsInput = ws.openTerminal(sessionNeedsInput)
        let tabError = ws.openTerminal(sessionError)

        var appState = AppWorkspaceState(workspaces: [ws], activeWorkspaceID: ws.id)

        _ = appState.applyAgentEvent(ControlAgentEvent(event: .taskEnd), matchingSessionID: sessionDone.id)
        _ = appState.applyAgentEvent(ControlAgentEvent(event: .needsInput, reason: "Confirm"), matchingSessionID: sessionNeedsInput.id)
        _ = appState.applyAgentEvent(ControlAgentEvent(event: .error, reason: "Crash"), matchingSessionID: sessionError.id)

        // Priority order: needsInput -> error -> done
        let first = appState.nextAttentionTerminal(after: tabIdle.id)
        #expect(first?.tabID == tabNeedsInput.id)

        let second = appState.nextAttentionTerminal(after: tabNeedsInput.id)
        #expect(second?.tabID == tabError.id)

        let third = appState.nextAttentionTerminal(after: tabError.id)
        #expect(third?.tabID == tabDone.id)

        let wrapped = appState.nextAttentionTerminal(after: tabDone.id)
        #expect(wrapped?.tabID == tabNeedsInput.id)

        // Focusing done terminal clears .done -> .idle
        appState.focusTerminal(tabID: tabDone.id, in: ws.id)
        let doneAfterFocus = appState.allTerminalWorks().first { $0.tabID == tabDone.id }
        #expect(doneAfterFocus?.session.agentState.status == .idle)
    }

    @Test("ControlRequest round-trips all NDJSON commands")
    func controlProtocolCodable() throws {
        let sessionID = UUID()
        let requests: [ControlRequest] = [
            .event(ControlAgentEvent(
                sessionID: sessionID,
                event: .subagentStart,
                title: "Search",
                agentID: "a1",
                parentAgentID: "p1",
                tool: "Grep",
                reason: nil
            )),
            .open(path: "/tmp/file.swift", line: 42, column: 7, sessionID: sessionID),
            .diff(path: "/tmp/file.swift", sessionID: sessionID),
            .notify(sessionID: sessionID, title: "Build done", body: "0 errors"),
        ]

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        for request in requests {
            let data = try encoder.encode(request)
            let decoded = try decoder.decode(ControlRequest.self, from: data)
            switch (request, decoded) {
            case (.event(let lhs), .event(let rhs)):
                #expect(lhs.sessionID == rhs.sessionID)
                #expect(lhs.event == rhs.event)
                #expect(lhs.title == rhs.title)
                #expect(lhs.agentID == rhs.agentID)
                #expect(lhs.parentAgentID == rhs.parentAgentID)
                #expect(lhs.tool == rhs.tool)
            default:
                #expect(request == decoded)
            }
        }
    }

    @Test("ControlSocketServer and ControlSocketClient round-trip over Unix socket")
    func controlSocketRoundTrip() throws {
        let dir = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("phasm-sock-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let sockURL = dir.appendingPathComponent("c.sock")
        let linkURL = dir.appendingPathComponent("control.sock")
        defer { try? FileManager.default.removeItem(at: dir) }

        let received = LockedBox<[ControlRequest]>([])
        let server = ControlSocketServer(socketURL: sockURL, symlinkURL: linkURL) { request in
            received.withLock { $0.append(request) }
            return .success
        }

        try server.start()
        #expect(FileManager.default.fileExists(atPath: sockURL.path))
        #expect(FileManager.default.fileExists(atPath: linkURL.path))

        let sessionID = UUID()
        let req = ControlRequest.open(path: "/tmp/test.swift", line: 10, column: 2, sessionID: sessionID)
        let response = try ControlSocketClient.send(req, socketPath: linkURL.path, timeoutSeconds: 1.0)
        #expect(response == .success)

        let captured = received.withLock { $0 }
        #expect(captured == [req])

        server.stop()
        #expect(!FileManager.default.fileExists(atPath: sockURL.path))
        #expect(!FileManager.default.fileExists(atPath: linkURL.path))
    }

    @Test("ControlSocketServer waits for delayed client payload instead of failing with EAGAIN")
    func controlSocketDelayedPayload() throws {
        let dir = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("phasm-sock-delay-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let sockURL = dir.appendingPathComponent("c.sock")
        defer { try? FileManager.default.removeItem(at: dir) }

        let server = ControlSocketServer(socketURL: sockURL, symlinkURL: nil) { _ in
            .success
        }
        try server.start()
        defer { server.stop() }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        #expect(fd >= 0)
        defer { Darwin.close(fd) }

        ControlSocketServer.setSocketTimeout(fd, seconds: 2.0)

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(sockURL.path.utf8)
        let maxPathLen = MemoryLayout.size(ofValue: addr.sun_path)
        withUnsafeMutablePointer(to: &addr.sun_path) { sunPathPtr in
            sunPathPtr.withMemoryRebound(to: CChar.self, capacity: maxPathLen) { cStr in
                for (index, byte) in pathBytes.enumerated() {
                    cStr[index] = CChar(bitPattern: byte)
                }
                cStr[pathBytes.count] = 0
            }
        }
        let addrLen = socklen_t(MemoryLayout.offset(of: \sockaddr_un.sun_path)! + pathBytes.count + 1)
        let connectResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, addrLen)
            }
        }
        #expect(connectResult == 0)

        Thread.sleep(forTimeInterval: 0.05)

        let req = ControlRequest.open(path: "/tmp/delayed.swift", line: 1, column: 1, sessionID: UUID())
        var payload = try JSONEncoder().encode(req)
        payload.append(UInt8(ascii: "\n"))
        let written = payload.withUnsafeBytes { rawBuffer -> Int in
            guard let base = rawBuffer.baseAddress else { return -1 }
            return Darwin.write(fd, base, payload.count)
        }
        #expect(written == payload.count)

        var responseData = Data()
        var chunk = [UInt8](repeating: 0, count: 1024)
        while true {
            let n = Darwin.read(fd, &chunk, chunk.count)
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { break }
            if let newlineIdx = chunk[0..<n].firstIndex(of: UInt8(ascii: "\n")) {
                responseData.append(contentsOf: chunk[0..<newlineIdx])
                break
            }
            responseData.append(contentsOf: chunk[0..<n])
        }

        #expect(String(data: responseData, encoding: .utf8) == #"{"ok":true}"#)
    }

    @Test("ClaudeHookMapper maps Claude Code hook payloads")
    func claudeHookMapping() {
        let sessionID = UUID()

        let promptData = Data(#"{"hook_event_name":"UserPromptSubmit","prompt":"Fix login bug"}"#.utf8)
        let promptEvent = ClaudeHookMapper.mapHookPayload(promptData, sessionID: sessionID)
        #expect(promptEvent?.event == .taskStart)
        #expect(promptEvent?.title == "Fix login bug")
        #expect(promptEvent?.sessionID == sessionID)

        let subStartData = Data(#"{"hook_event_name":"SubagentStart","agent_id":"s1","agent_type":"Explore"}"#.utf8)
        let subStartEvent = ClaudeHookMapper.mapHookPayload(subStartData, sessionID: sessionID)
        #expect(subStartEvent?.event == .subagentStart)
        #expect(subStartEvent?.agentID == "s1")
        #expect(subStartEvent?.title == "Explore")

        let subStopData = Data(#"{"hook_event_name":"SubagentStop","agent_id":"s1"}"#.utf8)
        let subStopEvent = ClaudeHookMapper.mapHookPayload(subStopData, sessionID: sessionID)
        #expect(subStopEvent?.event == .subagentEnd)
        #expect(subStopEvent?.agentID == "s1")

        let notifData = Data(#"{"hook_event_name":"Notification","message":"Permission needed"}"#.utf8)
        let notifEvent = ClaudeHookMapper.mapHookPayload(notifData, sessionID: sessionID)
        #expect(notifEvent?.event == .needsInput)
        #expect(notifEvent?.reason == "Permission needed")

        let stopData = Data(#"{"hook_event_name":"Stop"}"#.utf8)
        let stopEvent = ClaudeHookMapper.mapHookPayload(stopData, sessionID: sessionID)
        #expect(stopEvent?.event == .taskEnd)

        let unknownData = Data(#"{"hook_event_name":"UnknownEvent"}"#.utf8)
        #expect(ClaudeHookMapper.mapHookPayload(unknownData, sessionID: sessionID) == nil)
        #expect(ClaudeHookMapper.mapHookPayload(Data("not json".utf8), sessionID: sessionID) == nil)
    }

    @Test("ClaudeHooksConfig and ClaudeHooksInstaller merge and uninstall idempotently")
    func claudeHooksInstallAndUninstall() throws {
        #expect(ClaudeHooksConfig.isClaudePreset(id: "claude-code", command: "claude"))
        #expect(ClaudeHooksConfig.isClaudePreset(id: "custom", command: "/opt/homebrew/bin/claude --model opus"))
        #expect(!ClaudeHooksConfig.isClaudePreset(id: "codex", command: "codex"))

        let withSettings = ClaudeHooksConfig.commandWithSettings("claude", settingsFilePath: "/tmp/hooks.json")
        #expect(withSettings == "claude --settings /tmp/hooks.json")
        let withQuotedSettings = ClaudeHooksConfig.commandWithSettings("claude", settingsFilePath: "/tmp/my hooks.json")
        #expect(withQuotedSettings == "claude --settings '/tmp/my hooks.json'")
        let alreadyHasSettings = ClaudeHooksConfig.commandWithSettings("claude --settings /user.json", settingsFilePath: "/tmp/hooks.json")
        #expect(alreadyHasSettings == "claude --settings /user.json")

        let sessionID = UUID()
        let explicitHookCmd = ClaudeHooksConfig.hookCommand(
            phasmExecutablePath: "/Applications/Phasm.app/Contents/MacOS/phasm",
            sessionID: sessionID,
            socketPath: "/tmp/phasm control.sock"
        )
        #expect(explicitHookCmd == "/Applications/Phasm.app/Contents/MacOS/phasm hook claude --session \(sessionID.uuidString) --socket '/tmp/phasm control.sock'")

        let generatedData = try ClaudeHooksConfig.settingsJSONData(
            phasmExecutablePath: "/usr/local/bin/phasm",
            sessionID: sessionID,
            socketPath: "/tmp/phasm.sock"
        )
        let generatedRoot = try JSONSerialization.jsonObject(with: generatedData) as? [String: Any]
        let generatedHooks = generatedRoot?["hooks"] as? [String: Any]
        for event in ClaudeHooksConfig.supportedEvents {
            let entries = generatedHooks?[event] as? [[String: Any]]
            #expect(entries?.count == 1)
            #expect(entries?.first?["matcher"] as? String == "")
            let innerHooks = entries?.first?["hooks"] as? [[String: Any]]
            #expect(innerHooks?.first?["type"] as? String == "command")
            #expect(innerHooks?.first?["command"] as? String == "/usr/local/bin/phasm hook claude --session \(sessionID.uuidString) --socket /tmp/phasm.sock")
        }

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("phasm-claude-hooks-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let settingsURL = dir.appendingPathComponent("settings.json")
        defer { try? FileManager.default.removeItem(at: dir) }

        #expect(!ClaudeHooksInstaller.isInstalled(settingsURL: settingsURL))

        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let existingJSON = """
        {
          "theme": "dark",
          "hooks": {
            "Stop": [
              {
                "hooks": [
                  { "type": "command", "command": "/usr/local/bin/my-user-hook" }
                ]
              }
            ]
          }
        }
        """
        try Data(existingJSON.utf8).write(to: settingsURL)
        #expect(!ClaudeHooksInstaller.isInstalled(settingsURL: settingsURL))

        try ClaudeHooksInstaller.install(settingsURL: settingsURL, phasmExecutablePath: "/Applications/Phasm.app/Contents/MacOS/phasm")
        // Install twice to verify idempotency
        try ClaudeHooksInstaller.install(settingsURL: settingsURL, phasmExecutablePath: "/Applications/Phasm.app/Contents/MacOS/phasm")
        #expect(ClaudeHooksInstaller.isInstalled(settingsURL: settingsURL))

        let installedRoot = try JSONSerialization.jsonObject(with: Data(contentsOf: settingsURL)) as? [String: Any]
        #expect(installedRoot?["theme"] as? String == "dark")
        let hooks = installedRoot?["hooks"] as? [String: Any]
        let stopEntries = hooks?["Stop"] as? [[String: Any]]
        #expect(stopEntries?.count == 2)
        #expect(stopEntries?.last?["matcher"] as? String == "")
        for event in ClaudeHooksConfig.supportedEvents where event != "Stop" {
            let entries = hooks?[event] as? [[String: Any]]
            #expect(entries?.count == 1)
            #expect(entries?.first?["matcher"] as? String == "")
        }

        try ClaudeHooksInstaller.uninstall(settingsURL: settingsURL)
        #expect(!ClaudeHooksInstaller.isInstalled(settingsURL: settingsURL))
        let uninstalledRoot = try JSONSerialization.jsonObject(with: Data(contentsOf: settingsURL)) as? [String: Any]
        #expect(uninstalledRoot?["theme"] as? String == "dark")
        let remainingHooks = uninstalledRoot?["hooks"] as? [String: Any]
        let remainingStop = remainingHooks?["Stop"] as? [[String: Any]]
        #expect(remainingStop?.count == 1)
        #expect(remainingHooks?["UserPromptSubmit"] == nil)
    }

    @Test("PhasmCLIParser parses all subcommands and path locations")
    func cliParserTests() throws {
        let sessionID = UUID()
        let env = ["PHASM_SESSION_ID": sessionID.uuidString]

        let openCmd = try PhasmCLIParser.parse(
            arguments: ["open", "Sources/App.swift:42:5"],
            environment: env,
            currentDirectory: "/repo"
        )
        #expect(openCmd == .open(path: "/repo/Sources/App.swift", line: 42, column: 5, sessionID: sessionID))

        let diffCmd = try PhasmCLIParser.parse(
            arguments: ["diff", "README.md"],
            environment: env,
            currentDirectory: "/repo"
        )
        #expect(diffCmd == .diff(path: "/repo/README.md", sessionID: sessionID))

        let notifyCmd = try PhasmCLIParser.parse(
            arguments: ["notify", "Done", "All", "tests", "passed"],
            environment: env,
            currentDirectory: "/repo"
        )
        #expect(notifyCmd == .notify(sessionID: sessionID, title: "Done", body: "All tests passed"))

        let hookCmd = try PhasmCLIParser.parse(
            arguments: ["hook", "claude"],
            environment: env,
            currentDirectory: "/repo"
        )
        #expect(hookCmd == .hookClaude(sessionID: sessionID, socketPath: nil))

        let hookEnvSocketCmd = try PhasmCLIParser.parse(
            arguments: ["hook", "claude"],
            environment: [
                "PHASM_SESSION_ID": sessionID.uuidString,
                "PHASM_SOCKET": "/tmp/env.sock",
            ],
            currentDirectory: "/repo"
        )
        #expect(hookEnvSocketCmd == .hookClaude(sessionID: sessionID, socketPath: "/tmp/env.sock"))

        let explicitSessionID = UUID()
        let hookExplicitCmd = try PhasmCLIParser.parse(
            arguments: ["hook", "claude", "--session", explicitSessionID.uuidString, "--socket", "/tmp/explicit.sock"],
            environment: [
                "PHASM_SESSION_ID": sessionID.uuidString,
                "PHASM_SOCKET": "/tmp/env.sock",
            ],
            currentDirectory: "/repo"
        )
        #expect(hookExplicitCmd == .hookClaude(sessionID: explicitSessionID, socketPath: "/tmp/explicit.sock"))

        let installCmd = try PhasmCLIParser.parse(
            arguments: ["install-hooks", "claude", "--uninstall"],
            environment: env,
            currentDirectory: "/repo"
        )
        #expect(installCmd == .installHooksClaude(uninstall: true))

        let eventCmd = try PhasmCLIParser.parse(
            arguments: ["event", "needs_input", "--reason", "Approve edit"],
            environment: env,
            currentDirectory: "/repo"
        )
        if case .event(let ev) = eventCmd {
            #expect(ev.sessionID == sessionID)
            #expect(ev.event == .needsInput)
            #expect(ev.reason == "Approve edit")
        } else {
            Issue.record("Expected .event command")
        }
    }
}

private final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T

    init(_ value: T) {
        self.value = value
    }

    func withLock<R>(_ body: (inout T) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}
