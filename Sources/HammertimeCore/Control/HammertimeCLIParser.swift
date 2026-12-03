import Foundation

public enum HammertimeCLICommand: Sendable, Equatable {
    case update(bundlePath: String, targetPath: String, storePath: String?)
    case updateHelper(transactionID: UUID, storePath: String)
    case recoverUpdate(transactionID: UUID, storePath: String?)
    case bundleInUse(path: String)
    case terminalAttach(PersistentTerminalAttachRequest)
    case event(ControlAgentEvent)
    case hookClaude(sessionID: UUID?, socketPath: String?)
    case hookAgy(sessionID: UUID?, socketPath: String?)
    case hookCodex(sessionID: UUID?, socketPath: String?)
    case installHooksClaude(uninstall: Bool)
    case installHooksAgy(uninstall: Bool)
    case installHooksCodex(uninstall: Bool)
    case open(path: String, line: Int?, column: Int?, sessionID: UUID?)
    case openStage(target: String, tab: StageTabKind, sessionID: UUID?)
    case diff(path: String, sessionID: UUID?)
    case notify(sessionID: UUID?, title: String, body: String?)
    case help

    public var explicitSocketPath: String? {
        switch self {
        case .hookClaude(_, let path), .hookAgy(_, let path), .hookCodex(_, let path): return path
        default: return nil
        }
    }

    public var sessionID: UUID? {
        switch self {
        case .event(let event): return event.sessionID
        case .hookClaude(let id, _), .hookAgy(let id, _), .hookCodex(let id, _),
             .open(_, _, _, let id), .openStage(_, _, let id), .diff(_, let id), .notify(let id, _, _): return id
        default: return nil
        }
    }
}

public enum HammertimeCLIParseError: Error, LocalizedError, Sendable, Equatable {
    case missingSubcommand
    case unknownSubcommand(String)
    case invalidArguments(String)

    public var errorDescription: String? {
        switch self {
        case .missingSubcommand:
            return "Missing command. Run `hammer --help` for usage."
        case .unknownSubcommand(let cmd):
            return "Unknown command: \(cmd)"
        case .invalidArguments(let message):
            return message
        }
    }
}

public enum HammertimeCLIParser {
    public static func parse(
        arguments: [String],
        environment: [String: String] = ProcessInfo.processInfo.environment,
        currentDirectory: String = FileManager.default.currentDirectoryPath
    ) throws -> HammertimeCLICommand {
        guard let subcommand = arguments.first else {
            throw HammertimeCLIParseError.missingSubcommand
        }

        let rest = Array(arguments.dropFirst())
        let envSessionID = environment["HAMMERTIME_SESSION_ID"].flatMap(UUID.init(uuidString:))

        switch subcommand {
        case "bundle-in-use":
            guard rest.count == 1, rest[0].hasPrefix("/") else { throw HammertimeCLIParseError.invalidArguments("bundle-in-use requires an absolute app path") }
            return .bundleInUse(path: rest[0])
        case "update", "update-helper", "recover-update":
            let allowed = subcommand == "update" ? Set(["--bundle", "--target", "--store"]) : Set(["--transaction", "--store"])
            guard rest.count.isMultiple(of: 2) else { throw HammertimeCLIParseError.invalidArguments("Каждому флагу обновления требуется значение.") }
            var options: [String: String] = [:]
            for index in stride(from: 0, to: rest.count, by: 2) {
                guard allowed.contains(rest[index]), options[rest[index]] == nil, !rest[index + 1].isEmpty else {
                    throw HammertimeCLIParseError.invalidArguments("Неизвестный или повторный флаг обновления.")
                }
                options[rest[index]] = rest[index + 1]
            }
            func absolute(_ path: String) -> String {
                URL(fileURLWithPath: (path as NSString).expandingTildeInPath,
                    relativeTo: URL(fileURLWithPath: currentDirectory, isDirectory: true)).standardizedFileURL.path
            }
            let store = options["--store"].map(absolute)
            if subcommand == "update" {
                guard let bundle = options["--bundle"], let target = options["--target"] else {
                    throw HammertimeCLIParseError.invalidArguments("Usage: hammer update --bundle <path> --target <path> [--store <path>]")
                }
                return .update(bundlePath: absolute(bundle), targetPath: absolute(target), storePath: store)
            }
            guard let raw = options["--transaction"], let id = UUID(uuidString: raw) else {
                throw HammertimeCLIParseError.invalidArguments("Укажите --transaction <uuid>.")
            }
            if subcommand == "update-helper" {
                guard let store else { throw HammertimeCLIParseError.invalidArguments("Укажите --store <path>.") }
                return .updateHelper(transactionID: id, storePath: store)
            }
            return .recoverUpdate(transactionID: id, storePath: store)
        case "terminal-attach":
            return .terminalAttach(try PersistentTerminalAttachRequest.parse(rest))
        case "-h", "--help", "help":
            return .help

        case "event":
            guard let rawKind = rest.first,
                  let kind = ControlAgentEventKind(rawValue: rawKind) else {
                let valid = ControlAgentEventKind.allCases.map(\.rawValue).joined(separator: ", ")
                throw HammertimeCLIParseError.invalidArguments("Expected event type (\(valid))")
            }

            var sessionID = envSessionID
            var title: String?
            var agentID: String?
            var parentAgentID: String?
            var tool: String?
            var reason: String?

            var index = 1
            while index < rest.count {
                let flag = rest[index]
                let nextIndex = index + 1
                guard nextIndex < rest.count else {
                    throw HammertimeCLIParseError.invalidArguments("Missing value for \(flag)")
                }
                let value = rest[nextIndex]
                switch flag {
                case "--session":
                    sessionID = UUID(uuidString: value)
                case "--title":
                    title = value
                case "--agent-id":
                    agentID = value
                case "--parent-agent-id":
                    parentAgentID = value
                case "--tool":
                    tool = value
                case "--reason":
                    reason = value
                default:
                    throw HammertimeCLIParseError.invalidArguments("Unknown option: \(flag)")
                }
                index += 2
            }

            return .event(
                ControlAgentEvent(
                    sessionID: sessionID,
                    event: kind,
                    title: title,
                    agentID: agentID,
                    parentAgentID: parentAgentID,
                    tool: tool,
                    reason: reason
                )
            )

        case "hook":
            guard let target = rest.first, target == "claude" || target == "agy" || target == "codex" else {
                throw HammertimeCLIParseError.invalidArguments("Usage: hammer hook <claude|agy|codex> [--session <uuid>] [--socket <path>]")
            }
            var sessionID = envSessionID
            var socketPath: String?
            var index = 1
            while index < rest.count {
                let flag = rest[index]
                let nextIndex = index + 1
                guard nextIndex < rest.count else {
                    throw HammertimeCLIParseError.invalidArguments("Missing value for \(flag)")
                }
                let value = rest[nextIndex]
                switch flag {
                case "--session":
                    guard let parsed = UUID(uuidString: value) else {
                        throw HammertimeCLIParseError.invalidArguments("Invalid UUID for --session: \(value)")
                    }
                    sessionID = parsed
                case "--socket":
                    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    socketPath = trimmed.isEmpty ? nil : trimmed
                default:
                    throw HammertimeCLIParseError.invalidArguments("Unknown option: \(flag)")
                }
                index += 2
            }
            switch target {
            case "agy":
                return .hookAgy(sessionID: sessionID, socketPath: socketPath)
            case "codex":
                return .hookCodex(sessionID: sessionID, socketPath: socketPath)
            default:
                return .hookClaude(sessionID: sessionID, socketPath: socketPath)
            }

        case "install-hooks":
            guard let target = rest.first, target == "claude" || target == "agy" || target == "codex" else {
                throw HammertimeCLIParseError.invalidArguments("Usage: hammer install-hooks <claude|agy|codex> [--uninstall]")
            }
            let flags = rest.dropFirst()
            var uninstall = false
            for flag in flags {
                if flag == "--uninstall" {
                    uninstall = true
                } else {
                    throw HammertimeCLIParseError.invalidArguments("Unknown option: \(flag)")
                }
            }
            switch target {
            case "agy":
                return .installHooksAgy(uninstall: uninstall)
            case "codex":
                return .installHooksCodex(uninstall: uninstall)
            default:
                return .installHooksClaude(uninstall: uninstall)
            }

        case "open":
            guard let rawTarget = rest.first, !rawTarget.isEmpty else {
                throw HammertimeCLIParseError.invalidArguments("Usage: hammer open <path[:line[:col]]>")
            }
            let parsed = ControlPathParser.parsePathWithLocation(rawTarget, currentDirectory: currentDirectory)
            return .open(path: parsed.path, line: parsed.line, column: parsed.column, sessionID: envSessionID)

        case "open-stage":
            guard let rawTarget = rest.first, !rawTarget.isEmpty, !rawTarget.hasPrefix("--") else {
                throw HammertimeCLIParseError.invalidArguments("Usage: hammer open-stage <url-or-path> [--tab preview|diff|source|web] [--session <uuid>]")
            }
            var tab: StageTabKind = .auto
            var sessionID = envSessionID
            var index = 1
            while index < rest.count {
                let flag = rest[index]
                let nextIndex = index + 1
                guard nextIndex < rest.count else {
                    throw HammertimeCLIParseError.invalidArguments("Missing value for \(flag)")
                }
                let value = rest[nextIndex]
                switch flag {
                case "--tab":
                    guard let parsedTab = StageTabKind(rawValue: value.lowercased()) else {
                        throw HammertimeCLIParseError.invalidArguments("Invalid --tab value '\(value)'. Expected preview, web, diff, source, or auto.")
                    }
                    tab = parsedTab
                case "--session":
                    guard let parsed = UUID(uuidString: value) else {
                        throw HammertimeCLIParseError.invalidArguments("Invalid UUID for --session: \(value)")
                    }
                    sessionID = parsed
                default:
                    throw HammertimeCLIParseError.invalidArguments("Unknown option: \(flag)")
                }
                index += 2
            }
            let validatedTarget: StageTarget
            do {
                validatedTarget = try StageTargetValidator.validate(rawTarget, currentDirectory: currentDirectory)
            } catch {
                throw HammertimeCLIParseError.invalidArguments(error.localizedDescription)
            }
            let normalizedTarget: String
            switch validatedTarget {
            case .webURL(let url):
                normalizedTarget = url.absoluteString
            case .localFile(let url):
                normalizedTarget = url.path
            }
            return .openStage(target: normalizedTarget, tab: tab, sessionID: sessionID)

        case "diff":
            guard let rawTarget = rest.first, !rawTarget.isEmpty else {
                throw HammertimeCLIParseError.invalidArguments("Usage: hammer diff <path>")
            }
            let resolved = ControlPathParser.resolvePath(rawTarget, currentDirectory: currentDirectory)
            return .diff(path: resolved, sessionID: envSessionID)

        case "notify":
            guard let title = rest.first, !title.isEmpty else {
                throw HammertimeCLIParseError.invalidArguments("Usage: hammer notify <title> [body]")
            }
            let body = rest.count > 1 ? rest.dropFirst().joined(separator: " ") : nil
            return .notify(sessionID: envSessionID, title: title, body: body)

        default:
            throw HammertimeCLIParseError.unknownSubcommand(subcommand)
        }
    }

    public static func resolveSocketPath(
        for command: HammertimeCLICommand,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        defaultSymlinkURL: URL = ControlSocketPath.symlinkURL()
    ) -> String? {
        let explicitSocketPath: String?
        let allowDefaultFallback: Bool

        switch command {
        case .hookClaude(_, let socketPath),
             .hookAgy(_, let socketPath),
             .hookCodex(_, let socketPath):
            explicitSocketPath = socketPath
            allowDefaultFallback = false
        case .event:
            explicitSocketPath = nil
            allowDefaultFallback = false
        case .open, .openStage, .diff, .notify:
            explicitSocketPath = nil
            allowDefaultFallback = true
        case .help, .installHooksClaude, .installHooksAgy, .installHooksCodex, .terminalAttach, .update, .updateHelper, .recoverUpdate, .bundleInUse:
            return nil
        }

        if let trimmedExplicit = explicitSocketPath?.trimmingCharacters(in: .whitespacesAndNewlines),
           !trimmedExplicit.isEmpty {
            return trimmedExplicit
        }
        if environment["HAMMERTIME_ROUTE_ID"] != nil {
            return (try? PersistentControlContext.resolve(environment: environment, sessionID: command.sessionID))?.route.activeSocketPath
        }
        if let envPath = environment["HAMMERTIME_SOCKET"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !envPath.isEmpty {
            return envPath
        }
        if allowDefaultFallback, FileManager.default.fileExists(atPath: defaultSymlinkURL.path) {
            return defaultSymlinkURL.path
        }
        return nil
    }
}
