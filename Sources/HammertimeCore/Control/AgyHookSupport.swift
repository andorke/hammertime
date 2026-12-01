import Foundation

public enum AgyHookMapper {
    public static func mapHookPayload(_ data: Data, sessionID: UUID?) -> ControlAgentEvent? {
        guard !data.isEmpty,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let eventName = json["hookEventName"] as? String else {
            return nil
        }

        let toolCall = json["toolCall"] as? [String: Any]
        let toolName = stringValue(toolCall?["name"]) ?? stringValue(json["toolName"])

        switch eventName {
        case "PreInvocation":
            let prompt = stringValue(json["lastUserInput"])
            return ControlAgentEvent(
                sessionID: sessionID,
                event: .taskStart,
                title: prompt
            )

        case "PreToolUse":
            guard let toolName else { return nil }
            let args = toolCall?["args"] as? [String: Any]
            switch toolName {
            case "ask_question":
                let question = firstQuestionText(from: args)
                return ControlAgentEvent(
                    sessionID: sessionID,
                    event: .needsInput,
                    tool: toolName,
                    reason: question
                )

            case "invoke_subagent":
                let agentID = stringValue(toolCall?["id"])
                let role = stringValue(args?["Role"])
                    ?? stringValue(args?["role"])
                    ?? stringValue(args?["AgentName"])
                    ?? stringValue(args?["agentName"])
                return ControlAgentEvent(
                    sessionID: sessionID,
                    event: .subagentStart,
                    title: role,
                    agentID: agentID,
                    tool: toolName
                )

            default:
                return nil
            }

        case "PostToolUse":
            guard toolName == "ask_question" else { return nil }
            return ControlAgentEvent(
                sessionID: sessionID,
                event: .taskStart,
                tool: toolName
            )

        case "Stop":
            let terminationReason = stringValue(json["terminationReason"])
            if terminationReason == "ERROR" {
                let reason = stringValue(json["error"]) ?? stringValue(json["errorMessage"]) ?? terminationReason
                return ControlAgentEvent(
                    sessionID: sessionID,
                    event: .error,
                    reason: reason
                )
            }
            if terminationReason == "TERMINAL_STEP_TYPE" {
                return nil
            }
            if (json["fullyIdle"] as? Bool) != false {
                return ControlAgentEvent(
                    sessionID: sessionID,
                    event: .taskEnd
                )
            }
            return nil

        default:
            return nil
        }
    }

    public static func stdoutResponse(for data: Data) -> String {
        guard !data.isEmpty,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let eventName = json["hookEventName"] as? String else {
            return "{}"
        }
        return eventName == "PreToolUse" ? #"{"decision":"allow"}"# : "{}"
    }

    private static func firstQuestionText(from args: [String: Any]?) -> String? {
        guard let args else { return nil }
        if let questions = args["questions"] as? [[String: Any]] {
            for item in questions {
                if let text = stringValue(item["question"])
                    ?? stringValue(item["text"])
                    ?? stringValue(item["header"]) {
                    return text
                }
            }
        }
        if let questions = args["questions"] as? [String] {
            for item in questions {
                if let text = stringValue(item) {
                    return text
                }
            }
        }
        return stringValue(args["question"])
    }

    private static func stringValue(_ raw: Any?) -> String? {
        guard let str = raw as? String else { return nil }
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

public enum AgyHooksConfig {
    public static let entryKey = "hammertime"
    public static let toolMatcher = "ask_question|invoke_subagent"
    public static let defaultTimeoutSeconds = 5
    public static let flatEvents: [String] = [
        "PreInvocation",
        "Stop",
    ]
    public static let groupedEvents: [String] = [
        "PreToolUse",
        "PostToolUse",
    ]
    public static let supportedEvents: [String] = [
        "PreInvocation",
        "PreToolUse",
        "PostToolUse",
        "Stop",
    ]

    public static func hookCommand(
        hammerExecutablePath: String,
        sessionID: UUID? = nil,
        socketPath: String? = nil
    ) -> String {
        var parts = [shellQuoteIfNeeded(hammerExecutablePath), "hook", "agy"]
        if let sessionID {
            parts.append("--session")
            parts.append(sessionID.uuidString)
        }
        if let socketPath, !socketPath.isEmpty {
            parts.append("--socket")
            parts.append(shellQuoteIfNeeded(socketPath))
        }
        return parts.joined(separator: " ")
    }

    public static func hammertimeEntry(
        hammerExecutablePath: String,
        sessionID: UUID? = nil,
        socketPath: String? = nil
    ) -> [String: Any] {
        let command = hookCommand(
            hammerExecutablePath: hammerExecutablePath,
            sessionID: sessionID,
            socketPath: socketPath
        )
        return [
            "PreInvocation": [hookHandlerEntry(command: command)],
            "PreToolUse": [hookGroupEntry(command: command, matcher: toolMatcher)],
            "PostToolUse": [hookGroupEntry(command: command, matcher: toolMatcher)],
            "Stop": [hookHandlerEntry(command: command)],
        ]
    }

    static func hookHandlerEntry(command: String) -> [String: Any] {
        [
            "type": "command",
            "command": command,
            "timeout": defaultTimeoutSeconds,
        ]
    }

    static func hookGroupEntry(command: String, matcher: String) -> [String: Any] {
        [
            "matcher": matcher,
            "hooks": [hookHandlerEntry(command: command)],
        ]
    }

    private static func shellQuoteIfNeeded(_ value: String) -> String {
        let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "/._-"))
        if !value.isEmpty && value.unicodeScalars.allSatisfy({ safe.contains($0) }) {
            return value
        }
        return shellQuoteSingle(value)
    }

    private static func shellQuoteSingle(_ value: String) -> String {
        "'\(value.replacingOccurrences(of: "'", with: "'\\''"))'"
    }
}

public enum AgyHooksInstaller {
    public static var defaultHooksURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini/config/hooks.json", isDirectory: false)
    }

    public static func isInstalled(
        hooksURL: URL = defaultHooksURL,
        expectedExecutablePath: String? = nil,
        isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) -> Bool {
        guard let root = try? readHooksObject(at: hooksURL),
              let hammertimeEntry = root[AgyHooksConfig.entryKey] as? [String: Any] else {
            return false
        }
        return AgyHooksConfig.supportedEvents.allSatisfy { event in
            guard let entries = hammertimeEntry[event] as? [[String: Any]] else {
                return false
            }
            if AgyHooksConfig.groupedEvents.contains(event) {
                return entries.contains { entry in
                    let matcher = entry["matcher"] as? String
                    return matcher == AgyHooksConfig.toolMatcher
                        && isHammertimeHookGroup(
                            entry,
                            expectedExecutablePath: expectedExecutablePath,
                            isExecutable: isExecutable
                        )
                }
            }
            return entries.contains { entry in
                isHammertimeHookHandler(
                    entry,
                    expectedExecutablePath: expectedExecutablePath,
                    isExecutable: isExecutable
                )
            }
        }
    }

    public static func hasHammertimeHooks(hooksURL: URL = defaultHooksURL) -> Bool {
        guard let root = try? readHooksObject(at: hooksURL),
              let hammertimeEntry = root[AgyHooksConfig.entryKey] as? [String: Any] else {
            return false
        }
        return hammertimeEntry.values.contains { value in
            guard let entries = value as? [[String: Any]] else {
                return false
            }
            return entries.contains { entry in
                isHammertimeHookHandler(entry) || isHammertimeHookGroup(entry)
            }
        }
    }

    @discardableResult
    public static func refreshIfInstalled(
        hooksURL: URL = defaultHooksURL,
        hammerExecutablePath: String,
        isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) throws -> Bool {
        guard hasHammertimeHooks(hooksURL: hooksURL) else {
            return false
        }
        guard !isInstalled(
            hooksURL: hooksURL,
            expectedExecutablePath: hammerExecutablePath,
            isExecutable: isExecutable
        ) else {
            return false
        }
        try install(hooksURL: hooksURL, hammerExecutablePath: hammerExecutablePath)
        return true
    }

    public static func install(hooksURL: URL = defaultHooksURL, hammerExecutablePath: String) throws {
        var root = try readHooksObject(at: hooksURL)
        root[AgyHooksConfig.entryKey] = AgyHooksConfig.hammertimeEntry(hammerExecutablePath: hammerExecutablePath)
        try writeHooksObject(root, to: hooksURL)
    }

    public static func uninstall(hooksURL: URL = defaultHooksURL) throws {
        guard FileManager.default.fileExists(atPath: hooksURL.path) else {
            return
        }
        var root = try readHooksObject(at: hooksURL)
        guard root.removeValue(forKey: AgyHooksConfig.entryKey) != nil else {
            return
        }
        try writeHooksObject(root, to: hooksURL)
    }

    private static func isHammertimeHookHandler(
        _ handler: [String: Any],
        expectedExecutablePath: String? = nil,
        isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) -> Bool {
        guard let command = handler["command"] as? String else { return false }
        guard command.contains("hook agy") && command.lowercased().contains("hammer") else {
            return false
        }
        return HookCommandParser.matchesExpectedExecutable(
            command: command,
            expectedExecutablePath: expectedExecutablePath,
            isExecutable: isExecutable
        )
    }

    private static func isHammertimeHookGroup(
        _ group: [String: Any],
        expectedExecutablePath: String? = nil,
        isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) -> Bool {
        guard let innerHooks = group["hooks"] as? [[String: Any]] else {
            return false
        }
        return innerHooks.contains { handler in
            isHammertimeHookHandler(
                handler,
                expectedExecutablePath: expectedExecutablePath,
                isExecutable: isExecutable
            )
        }
    }

    private static func readHooksObject(at url: URL) throws -> [String: Any] {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return [:]
        }
        let data = try Data(contentsOf: url)
        guard !data.isEmpty else { return [:] }
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        return obj
    }

    private static func writeHooksObject(_ object: [String: Any], to url: URL) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = try JSONSerialization.data(
            withJSONObject: object,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
        try data.write(to: url, options: .atomic)
    }
}
