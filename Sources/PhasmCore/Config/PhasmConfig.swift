import Foundation

public enum PhasmTheme: String, Sendable, Equatable, CaseIterable {
    case system
    case dark
    case light
}

public struct AgentPreset: Identifiable, Sendable, Equatable {
    public let id: String
    public var name: String
    public var command: String

    public init(id: String? = nil, name: String, command: String) {
        self.id = id ?? Self.makeID(from: name)
        self.name = name
        self.command = command
    }

    public static func makeID(from name: String) -> String {
        let lowercased = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var slug = ""
        var previousWasDash = false
        for scalar in lowercased.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                slug.append(Character(scalar))
                previousWasDash = false
            } else if !previousWasDash, !slug.isEmpty {
                slug.append("-")
                previousWasDash = true
            }
        }
        while slug.hasSuffix("-") {
            slug.removeLast()
        }
        return slug.isEmpty ? lowercased : slug
    }
}

public struct FormatterPreset: Identifiable, Sendable, Equatable {
    public let id: String
    public var name: String
    public var extensions: [String]
    public var command: String
    public var args: [String]
    public var onSave: Bool

    public init(
        id: String? = nil,
        name: String? = nil,
        extensions: [String],
        command: String,
        args: [String] = [],
        onSave: Bool = true
    ) {
        let trimmedCommand = command.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedExtensions = Self.normalizeExtensions(extensions)
        let explicitName = name?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let hasExplicitName = explicitName.map { !$0.isEmpty } ?? false
        let resolvedName = hasExplicitName
            ? explicitName!
            : Self.defaultName(forCommand: trimmedCommand)
        let explicitID = id?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedID: String
        if let explicitID, !explicitID.isEmpty {
            resolvedID = explicitID
        } else if hasExplicitName {
            resolvedID = AgentPreset.makeID(from: resolvedName)
        } else {
            let parts = [resolvedName] + normalizedExtensions
            resolvedID = AgentPreset.makeID(from: parts.joined(separator: " "))
        }

        self.id = resolvedID
        self.name = resolvedName
        self.extensions = normalizedExtensions
        self.command = trimmedCommand
        self.args = args
        self.onSave = onSave
    }

    public static func defaultName(forCommand command: String) -> String {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let basename = URL(fileURLWithPath: trimmed).lastPathComponent
        return basename.isEmpty ? trimmed : basename
    }

    public static func normalizeExtension(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while value.hasPrefix(".") {
            value.removeFirst()
        }
        return value
    }

    public static func normalizeExtensions(_ rawExtensions: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in rawExtensions {
            let normalized = normalizeExtension(raw)
            guard !normalized.isEmpty, seen.insert(normalized).inserted else { continue }
            result.append(normalized)
        }
        return result
    }
}

public struct PhasmConfig: Sendable, Equatable {
    public static let defaultAgents: [AgentPreset] = [
        AgentPreset(id: "claude-code", name: "Claude Code", command: "claude"),
        AgentPreset(id: "codex", name: "Codex", command: "codex"),
        AgentPreset(id: "gemini-cli", name: "Gemini CLI", command: "gemini"),
        AgentPreset(id: "opencode", name: "OpenCode", command: "opencode"),
    ]

    public var theme: PhasmTheme
    public var editorFontName: String
    public var editorFontSize: Double
    public var tabWidth: Int
    public var leftSidebarWidth: Double
    public var rightTerminalWidth: Double
    public var ignoredDirectories: [String]
    public var largeFileThresholdBytes: Int
    public var agents: [AgentPreset]
    public var enableAgentControl: Bool
    public var formatOnSave: Bool
    public var formatters: [FormatterPreset]

    public init(
        theme: PhasmTheme = .system,
        editorFontName: String = "SFMono-Regular",
        editorFontSize: Double = 13,
        tabWidth: Int = 4,
        leftSidebarWidth: Double = 250,
        rightTerminalWidth: Double = 420,
        ignoredDirectories: [String] = [".DS_Store", ".build", ".git", ".swiftpm", "node_modules"],
        largeFileThresholdBytes: Int = 1_048_576,
        agents: [AgentPreset] = PhasmConfig.defaultAgents,
        enableAgentControl: Bool = false,
        formatOnSave: Bool = true,
        formatters: [FormatterPreset] = []
    ) {
        self.theme = theme
        self.editorFontName = editorFontName
        self.editorFontSize = editorFontSize
        self.tabWidth = tabWidth
        self.leftSidebarWidth = leftSidebarWidth
        self.rightTerminalWidth = rightTerminalWidth
        self.ignoredDirectories = ignoredDirectories
        self.largeFileThresholdBytes = largeFileThresholdBytes
        self.agents = agents
        self.enableAgentControl = enableAgentControl
        self.formatOnSave = formatOnSave
        self.formatters = formatters
    }

    public func formatter(for fileURL: URL, forSave: Bool) -> FormatterPreset? {
        if forSave && !formatOnSave {
            return nil
        }
        let ext = FormatterPreset.normalizeExtension(fileURL.pathExtension)
        guard !ext.isEmpty else { return nil }
        guard let match = formatters.last(where: { $0.extensions.contains(ext) }) else {
            return nil
        }
        if forSave && !match.onSave {
            return nil
        }
        return match
    }
}

public enum PhasmConfigLoader {
    public static var defaultGlobalConfigURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/phasm/config.toml")
    }

    public static func load(
        globalURL: URL? = defaultGlobalConfigURL,
        projectRoot: URL? = nil
    ) -> PhasmConfig {
        var config = PhasmConfig()

        if let globalURL, let contents = try? String(contentsOf: globalURL, encoding: .utf8) {
            apply(toml: contents, to: &config)
        }

        if let projectRoot {
            let projectConfigURL = projectRoot.standardizedFileURL.appendingPathComponent(".phasm.toml")
            if let contents = try? String(contentsOf: projectConfigURL, encoding: .utf8) {
                apply(toml: contents, to: &config)
            }
        }

        return config
    }

    public static func parse(_ toml: String) -> PhasmConfig {
        var config = PhasmConfig()
        apply(toml: toml, to: &config)
        return config
    }

    public static func apply(toml: String, to config: inout PhasmConfig) {
        let parsed = parseTOML(toml)
        for (section, key, rawValue) in parsed.entries {
            applyEntry(section: section, key: key, rawValue: rawValue, to: &config)
        }
        applyAgentTables(parsed.agentTables, to: &config)
        applyFormatterTables(parsed.formatterTables, to: &config)
    }

    private static func applyFormatterTables(
        _ tables: [[String: String]],
        to config: inout PhasmConfig
    ) {
        for table in tables {
            guard let rawCommand = table["command"],
                  let command = parseString(rawCommand)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !command.isEmpty,
                  let rawExtensions = table["extensions"],
                  let parsedExtensions = parseStringArray(rawExtensions) else {
                continue
            }

            let normalizedExtensions = FormatterPreset.normalizeExtensions(parsedExtensions)
            guard !normalizedExtensions.isEmpty else { continue }

            let explicitID = table["id"]
                .flatMap(parseString)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .flatMap { $0.isEmpty ? nil : $0 }

            let explicitName = table["name"]
                .flatMap(parseString)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .flatMap { $0.isEmpty ? nil : $0 }

            let args = table["args"].flatMap(parseStringArray) ?? []
            let onSave = (table["on_save"] ?? table["onsave"]).flatMap(parseBool) ?? true

            let candidate = FormatterPreset(
                id: explicitID,
                name: explicitName,
                extensions: normalizedExtensions,
                command: command,
                args: args,
                onSave: onSave
            )

            if let existingIndex = config.formatters.firstIndex(where: { existing in
                if existing.id == candidate.id {
                    return true
                }
                if let explicitName,
                   existing.name.caseInsensitiveCompare(explicitName) == .orderedSame {
                    return true
                }
                return false
            }) {
                let resolvedID = explicitID ?? config.formatters[existingIndex].id
                config.formatters[existingIndex] = FormatterPreset(
                    id: resolvedID,
                    name: candidate.name,
                    extensions: candidate.extensions,
                    command: candidate.command,
                    args: candidate.args,
                    onSave: candidate.onSave
                )
            } else {
                config.formatters.append(candidate)
            }
        }
    }

    private static func applyAgentTables(
        _ tables: [[String: String]],
        to config: inout PhasmConfig
    ) {
        for table in tables {
            guard let rawName = table["name"],
                  let name = parseString(rawName)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty,
                  let rawCommand = table["command"],
                  let command = parseString(rawCommand)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !command.isEmpty else {
                continue
            }

            let explicitID = table["id"]
                .flatMap(parseString)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .flatMap { $0.isEmpty ? nil : $0 }

            let candidate = AgentPreset(id: explicitID, name: name, command: command)

            if let existingIndex = config.agents.firstIndex(where: {
                $0.id == candidate.id || $0.name.caseInsensitiveCompare(candidate.name) == .orderedSame
            }) {
                let resolvedID = explicitID ?? config.agents[existingIndex].id
                config.agents[existingIndex] = AgentPreset(id: resolvedID, name: candidate.name, command: candidate.command)
            } else {
                config.agents.append(candidate)
            }
        }
    }

    private static func applyEntry(
        section: String,
        key: String,
        rawValue: String,
        to config: inout PhasmConfig
    ) {
        let normalizedKey = normalizeKey(section: section, key: key)

        switch normalizedKey {
        case "theme":
            if let str = parseString(rawValue),
               let theme = PhasmTheme(rawValue: str.lowercased()) {
                config.theme = theme
            }
        case "editorfontname":
            if let str = parseString(rawValue), !str.isEmpty {
                config.editorFontName = str
            }
        case "editorfontsize":
            if let num = parseDouble(rawValue), num >= 6, num <= 72 {
                config.editorFontSize = num
            }
        case "tabwidth":
            if let num = parseInt(rawValue), num >= 1, num <= 16 {
                config.tabWidth = num
            }
        case "leftsidebarwidth":
            if let num = parseDouble(rawValue), num >= 120, num <= 1000 {
                config.leftSidebarWidth = num
            }
        case "rightterminalwidth":
            if let num = parseDouble(rawValue), num >= 120, num <= 1600 {
                config.rightTerminalWidth = num
            }
        case "ignoreddirectories":
            if let array = parseStringArray(rawValue) {
                config.ignoredDirectories = array
            }
        case "largefilethresholdbytes":
            if let num = parseInt(rawValue), num > 0 {
                config.largeFileThresholdBytes = num
            }
        case "enableagentcontrol":
            if let flag = parseBool(rawValue) {
                config.enableAgentControl = flag
            }
        case "formatonsave":
            if let flag = parseBool(rawValue) {
                config.formatOnSave = flag
            }
        default:
            break
        }
    }

    private static func normalizeKey(section: String, key: String) -> String {
        let cleanKey = key.replacingOccurrences(of: "_", with: "").lowercased()
        let cleanSection = section.replacingOccurrences(of: "_", with: "").lowercased()

        if cleanSection.isEmpty {
            return cleanKey
        }
        if cleanSection == "editor" {
            switch cleanKey {
            case "fontname": return "editorfontname"
            case "fontsize": return "editorfontsize"
            default: return cleanKey
            }
        }
        if cleanSection == "layout" || cleanSection == "ui" || cleanSection == "sidebar" {
            switch cleanKey {
            case "leftwidth": return "leftsidebarwidth"
            case "rightwidth": return "rightterminalwidth"
            default: return cleanKey
            }
        }
        if cleanSection == "features" || cleanSection == "experimental" {
            switch cleanKey {
            case "agentcontrol", "enableagentcontrol": return "enableagentcontrol"
            default: return cleanKey
            }
        }
        return cleanKey
    }

    private static func parseTOML(
        _ source: String
    ) -> (
        entries: [(section: String, key: String, value: String)],
        agentTables: [[String: String]],
        formatterTables: [[String: String]]
    ) {
        var entries: [(String, String, String)] = []
        var agentTables: [[String: String]] = []
        var formatterTables: [[String: String]] = []
        var currentSection = ""
        var currentArrayTable: String?

        let lines = splitLogicalStatements(source)
        for line in lines {
            let trimmed = stripComments(line).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            if trimmed.hasPrefix("[[") && trimmed.hasSuffix("]]") && !trimmed.contains("=") {
                let inner = trimmed.dropFirst(2).dropLast(2).trimmingCharacters(in: .whitespacesAndNewlines)
                let normalizedTable = inner.replacingOccurrences(of: "_", with: "").lowercased()
                currentSection = ""
                currentArrayTable = normalizedTable
                if normalizedTable == "agents" {
                    agentTables.append([:])
                } else if normalizedTable == "formatters" {
                    formatterTables.append([:])
                }
                continue
            }

            if trimmed.hasPrefix("[") && trimmed.hasSuffix("]") && !trimmed.contains("=") {
                let inner = trimmed.dropFirst().dropLast().trimmingCharacters(in: .whitespacesAndNewlines)
                currentArrayTable = nil
                currentSection = inner
                continue
            }

            guard let eqIndex = findAssignmentEquals(in: trimmed) else { continue }
            let rawKey = trimmed[..<eqIndex].trimmingCharacters(in: .whitespacesAndNewlines)
            let rawVal = trimmed[trimmed.index(after: eqIndex)...].trimmingCharacters(in: .whitespacesAndNewlines)
            let key = unquoteSimpleKey(rawKey)
            guard !key.isEmpty, !rawVal.isEmpty else { continue }

            if let currentArrayTable {
                if currentArrayTable == "agents", !agentTables.isEmpty {
                    agentTables[agentTables.count - 1][key.lowercased()] = rawVal
                } else if currentArrayTable == "formatters", !formatterTables.isEmpty {
                    formatterTables[formatterTables.count - 1][key.lowercased()] = rawVal
                }
            } else {
                entries.append((currentSection, key, rawVal))
            }
        }

        return (entries, agentTables, formatterTables)
    }

    private static func splitLogicalStatements(_ source: String) -> [String] {
        var statements: [String] = []
        var current = ""
        var bracketDepth = 0
        var inDoubleQuote = false
        var inSingleQuote = false
        var escaped = false
        var inComment = false

        for ch in source {
            if inComment {
                if ch == "\n" || ch == "\r" {
                    inComment = false
                    if bracketDepth == 0 {
                        statements.append(current)
                        current = ""
                    } else {
                        current.append("\n")
                    }
                }
                continue
            }

            if inDoubleQuote {
                current.append(ch)
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inDoubleQuote = false
                }
                continue
            }

            if inSingleQuote {
                current.append(ch)
                if ch == "'" {
                    inSingleQuote = false
                }
                continue
            }

            switch ch {
            case "#":
                inComment = true
            case "\"":
                inDoubleQuote = true
                current.append(ch)
            case "'":
                inSingleQuote = true
                current.append(ch)
            case "[":
                bracketDepth += 1
                current.append(ch)
            case "]":
                bracketDepth = max(0, bracketDepth - 1)
                current.append(ch)
            case "\n", "\r":
                if bracketDepth == 0 {
                    statements.append(current)
                    current = ""
                } else {
                    current.append(" ")
                }
            default:
                current.append(ch)
            }
        }

        if !current.isEmpty {
            statements.append(current)
        }
        return statements
    }

    private static func stripComments(_ line: String) -> String {
        var result = ""
        var inDoubleQuote = false
        var inSingleQuote = false
        var escaped = false

        for ch in line {
            if inDoubleQuote {
                result.append(ch)
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inDoubleQuote = false
                }
            } else if inSingleQuote {
                result.append(ch)
                if ch == "'" {
                    inSingleQuote = false
                }
            } else if ch == "#" {
                break
            } else {
                if ch == "\"" { inDoubleQuote = true }
                if ch == "'" { inSingleQuote = true }
                result.append(ch)
            }
        }
        return result
    }

    private static func findAssignmentEquals(in line: String) -> String.Index? {
        var inDoubleQuote = false
        var inSingleQuote = false
        var escaped = false

        for index in line.indices {
            let ch = line[index]
            if inDoubleQuote {
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inDoubleQuote = false
                }
            } else if inSingleQuote {
                if ch == "'" {
                    inSingleQuote = false
                }
            } else if ch == "\"" {
                inDoubleQuote = true
            } else if ch == "'" {
                inSingleQuote = true
            } else if ch == "=" {
                return index
            }
        }
        return nil
    }

    private static func unquoteSimpleKey(_ raw: String) -> String {
        parseString(raw) ?? raw
    }

    private static func parseString(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count >= 2, trimmed.hasPrefix("\""), trimmed.hasSuffix("\"") {
            let inner = trimmed.dropFirst().dropLast()
            var out = ""
            var escaped = false
            for ch in inner {
                if escaped {
                    switch ch {
                    case "n": out.append("\n")
                    case "t": out.append("\t")
                    case "r": out.append("\r")
                    case "\\": out.append("\\")
                    case "\"": out.append("\"")
                    default: out.append(ch)
                    }
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else {
                    out.append(ch)
                }
            }
            return out
        }

        if trimmed.count >= 2, trimmed.hasPrefix("'"), trimmed.hasSuffix("'") {
            return String(trimmed.dropFirst().dropLast())
        }

        return nil
    }

    private static func parseInt(_ raw: String) -> Int? {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "_", with: "")
        return Int(cleaned)
    }

    private static func parseDouble(_ raw: String) -> Double? {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "_", with: "")
        return Double(cleaned)
    }

    private static func parseBool(_ raw: String) -> Bool? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "true": return true
        case "false": return false
        default: return nil
        }
    }

    private static func parseStringArray(_ raw: String) -> [String]? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("["), trimmed.hasSuffix("]") else { return nil }
        let inner = trimmed.dropFirst().dropLast()

        var items: [String] = []
        var token = ""
        var inDoubleQuote = false
        var inSingleQuote = false
        var escaped = false

        for ch in inner {
            if inDoubleQuote {
                token.append(ch)
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inDoubleQuote = false
                }
            } else if inSingleQuote {
                token.append(ch)
                if ch == "'" {
                    inSingleQuote = false
                }
            } else if ch == "\"" {
                inDoubleQuote = true
                token.append(ch)
            } else if ch == "'" {
                inSingleQuote = true
                token.append(ch)
            } else if ch == "," {
                let cleaned = token.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleaned.isEmpty {
                    guard let value = parseString(cleaned) else { return nil }
                    items.append(value)
                }
                token = ""
            } else {
                token.append(ch)
            }
        }

        let trailing = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trailing.isEmpty {
            guard let value = parseString(trailing) else { return nil }
            items.append(value)
        }

        return items
    }
}
