import Foundation

public enum HammertimeConfigWriter: Sendable {
    public struct EditableSettings: Sendable, Equatable {
        public var theme: HammertimeTheme
        public var editorFontName: String
        public var editorFontSize: Double
        public var tabWidth: Int
        public var tabLimit: Int
        public var formatOnSave: Bool
        public var enableAgentControl: Bool
        public var sessionRestoreMode: SessionRestoreMode

        public init(
            theme: HammertimeTheme = .system,
            editorFontName: String = "SFMono-Regular",
            editorFontSize: Double = 13,
            tabWidth: Int = 4,
            tabLimit: Int = 0,
            formatOnSave: Bool = true,
            enableAgentControl: Bool = false,
            sessionRestoreMode: SessionRestoreMode = .prompt
        ) {
            self.theme = theme
            self.editorFontName = editorFontName
            self.editorFontSize = editorFontSize
            self.tabWidth = tabWidth
            self.tabLimit = tabLimit
            self.formatOnSave = formatOnSave
            self.enableAgentControl = enableAgentControl
            self.sessionRestoreMode = sessionRestoreMode
        }

        public init(config: HammertimeConfig) {
            self.theme = config.theme
            self.editorFontName = config.editorFontName
            self.editorFontSize = config.editorFontSize
            self.tabWidth = config.tabWidth
            self.tabLimit = config.tabLimit
            self.formatOnSave = config.formatOnSave
            self.enableAgentControl = config.enableAgentControl
            self.sessionRestoreMode = config.sessionRestoreMode
        }
    }

    public static func updateGlobalSettings(
        _ settings: EditableSettings,
        at url: URL = HammertimeConfigLoader.defaultGlobalConfigURL
    ) throws {
        let existing = try readExistingConfig(at: url)
        let updated = updatingSettings(settings, in: existing)
        try writeAtomically(updated, to: url)
    }

    public static func updateGlobalAgents(
        _ agents: [AgentPreset],
        at url: URL = HammertimeConfigLoader.defaultGlobalConfigURL
    ) throws {
        let existing = try readExistingConfig(at: url)
        let updated = updatingAgents(agents, in: existing)
        try writeAtomically(updated, to: url)
    }

    public static func updateGlobalKeybindings(
        _ keybindings: [KeybindingAction: KeybindingShortcut],
        allowCtrlShortcutsInTerminal: Bool,
        at url: URL = HammertimeConfigLoader.defaultGlobalConfigURL
    ) throws {
        let existing = try readExistingConfig(at: url)
        let updated = updatingKeybindings(
            keybindings,
            allowCtrlShortcutsInTerminal: allowCtrlShortcutsInTerminal,
            in: existing
        )
        try writeAtomically(updated, to: url)
    }

    private static func readExistingConfig(at url: URL) throws -> String {
        do {
            return try String(contentsOf: url, encoding: .utf8)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return ""
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) {
            return ""
        }
    }

    @discardableResult
    public static func ensureGlobalConfigFile(
        at url: URL = HammertimeConfigLoader.defaultGlobalConfigURL,
        defaults: HammertimeConfig = HammertimeConfig()
    ) throws -> URL {
        if FileManager.default.fileExists(atPath: url.path) {
            return url
        }
        let content = renderStarterConfig(EditableSettings(config: defaults))
        try writeAtomically(content, to: url)
        return url
    }

    // MARK: - TOML Transformation

    private static func renderStarterConfig(_ settings: EditableSettings) -> String {
        var lines = ["# Hammertime global configuration"]
        for (_, canonicalKey, formattedValue) in orderedEntries(for: settings) {
            lines.append("\(canonicalKey) = \(formattedValue)")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func orderedEntries(
        for settings: EditableSettings
    ) -> [(normalizedKey: String, canonicalKey: String, value: String)] {
        [
            ("theme", "theme", quoteTOMLString(settings.theme.rawValue)),
            ("editorfontname", "editor_font_name", quoteTOMLString(settings.editorFontName)),
            ("editorfontsize", "editor_font_size", formatNumber(settings.editorFontSize)),
            ("tabwidth", "tab_width", String(settings.tabWidth)),
            ("tablimit", "tab_limit", String(settings.tabLimit)),
            ("formatonsave", "format_on_save", settings.formatOnSave ? "true" : "false"),
            ("enableagentcontrol", "enable_agent_control", settings.enableAgentControl ? "true" : "false"),
            ("sessionrestoremode", "session_restore_mode", quoteTOMLString(settings.sessionRestoreMode.rawValue)),
        ]
    }

    private static func updatingSettings(_ settings: EditableSettings, in source: String) -> String {
        let entries = orderedEntries(for: settings)
        let valuesByNormalizedKey = Dictionary(
            uniqueKeysWithValues: entries.map { ($0.normalizedKey, $0.value) }
        )

        var lines = splitLines(source)
        var currentSection = ""
        var currentArrayTable: String?
        var inAgentEnvSubtable = false
        var bracketDepth = 0
        var braceDepth = 0

        var firstHeaderIndex: Int?
        var lastTopLevelAssignmentEndIndex: Int?
        var inTopLevelMultilineAssignment = false
        var updatedKeys = Set<String>()

        for index in lines.indices {
            let line = lines[index]
            let (code, comment) = splitCodeAndComment(line)
            let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)

            if bracketDepth > 0 || braceDepth > 0 {
                updateDelimiterDepth(code, bracketDepth: &bracketDepth, braceDepth: &braceDepth)
                if inTopLevelMultilineAssignment, bracketDepth == 0, braceDepth == 0 {
                    lastTopLevelAssignmentEndIndex = index
                    inTopLevelMultilineAssignment = false
                }
                continue
            }

            if trimmed.isEmpty {
                continue
            }

            if let header = parseHeader(trimmed) {
                if firstHeaderIndex == nil {
                    firstHeaderIndex = index
                }
                applyHeader(
                    header,
                    currentSection: &currentSection,
                    currentArrayTable: &currentArrayTable,
                    inAgentEnvSubtable: &inAgentEnvSubtable
                )
                continue
            }

            if let eqIndex = findAssignmentEquals(in: code) {
                let rawKeyPart = String(code[..<eqIndex])
                let rawKeyTrimmed = rawKeyPart.trimmingCharacters(in: .whitespacesAndNewlines)
                let unquotedKey = unquoteKey(rawKeyTrimmed)
                let valuePart = String(code[code.index(after: eqIndex)...])

                updateDelimiterDepth(valuePart, bracketDepth: &bracketDepth, braceDepth: &braceDepth)

                let isTopLevel = firstHeaderIndex == nil && currentArrayTable == nil && currentSection.isEmpty
                if isTopLevel {
                    if bracketDepth == 0 && braceDepth == 0 {
                        lastTopLevelAssignmentEndIndex = index
                    } else {
                        inTopLevelMultilineAssignment = true
                    }
                }

                if currentArrayTable == nil && !inAgentEnvSubtable && !unquotedKey.isEmpty {
                    let normalized = normalizeKey(section: currentSection, key: unquotedKey)
                    if let newValue = valuesByNormalizedKey[normalized], bracketDepth == 0, braceDepth == 0 {
                        lines[index] = rebuildAssignmentLine(
                            originalLine: line,
                            rawKeyTrimmed: rawKeyTrimmed,
                            newValue: newValue,
                            comment: comment
                        )
                        updatedKeys.insert(normalized)
                    }
                }
            }
        }

        let missingLines = entries
            .filter { !updatedKeys.contains($0.normalizedKey) }
            .map { "\($0.canonicalKey) = \($0.value)" }

        if !missingLines.isEmpty {
            if let insertAfter = lastTopLevelAssignmentEndIndex {
                lines.insert(contentsOf: missingLines, at: insertAfter + 1)
            } else if firstHeaderIndex != nil {
                var prefix = missingLines
                prefix.append("")
                lines.insert(contentsOf: prefix, at: 0)
            } else {
                while let last = lines.last, last.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    lines.removeLast()
                }
                lines.append(contentsOf: missingLines)
            }
        }

        return finalizeLines(lines)
    }

    private static func updatingAgents(_ agents: [AgentPreset], in source: String) -> String {
        var lines = splitLines(source)
        var currentSection = ""
        var currentArrayTable: String?
        var inAgentEnvSubtable = false
        var bracketDepth = 0
        var braceDepth = 0

        var agentBlockRanges: [ClosedRange<Int>] = []
        var activeBlockStart: Int?
        var activeBlockLastCodeLine: Int?

        func closeActiveBlockIfNeeded() {
            if let start = activeBlockStart, let end = activeBlockLastCodeLine {
                agentBlockRanges.append(start...end)
            }
            activeBlockStart = nil
            activeBlockLastCodeLine = nil
        }

        for index in lines.indices {
            let line = lines[index]
            let (code, _) = splitCodeAndComment(line)
            let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)

            if bracketDepth > 0 || braceDepth > 0 {
                updateDelimiterDepth(code, bracketDepth: &bracketDepth, braceDepth: &braceDepth)
                if activeBlockStart != nil && !trimmed.isEmpty {
                    activeBlockLastCodeLine = index
                }
                continue
            }

            if trimmed.isEmpty {
                continue
            }

            if let header = parseHeader(trimmed) {
                switch header {
                case .array(let name):
                    let normalized = normalizeIdentifier(name)
                    if normalized == "agents" {
                        if activeBlockStart == nil {
                            activeBlockStart = index
                        }
                        activeBlockLastCodeLine = index
                    } else {
                        closeActiveBlockIfNeeded()
                    }
                case .table(let name):
                    let normalized = normalizeIdentifier(name)
                    if normalized == "agents.env", currentArrayTable == "agents" {
                        activeBlockLastCodeLine = index
                    } else {
                        closeActiveBlockIfNeeded()
                    }
                }
                applyHeader(
                    header,
                    currentSection: &currentSection,
                    currentArrayTable: &currentArrayTable,
                    inAgentEnvSubtable: &inAgentEnvSubtable
                )
                continue
            }

            if let eqIndex = findAssignmentEquals(in: code) {
                let valuePart = String(code[code.index(after: eqIndex)...])
                updateDelimiterDepth(valuePart, bracketDepth: &bracketDepth, braceDepth: &braceDepth)
            }

            if activeBlockStart != nil {
                activeBlockLastCodeLine = index
            }
        }
        closeActiveBlockIfNeeded()

        let renderedAgentLines = renderAgents(agents)

        if agentBlockRanges.isEmpty {
            guard !renderedAgentLines.isEmpty else {
                return source.isEmpty ? "" : finalizeLines(lines)
            }
            while let last = lines.last, last.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                lines.removeLast()
            }
            if !lines.isEmpty {
                lines.append("")
            }
            lines.append(contentsOf: renderedAgentLines)
            return finalizeLines(lines)
        }

        let insertionIndex = agentBlockRanges[0].lowerBound
        for range in agentBlockRanges.reversed() {
            lines.removeSubrange(range)
        }

        if !renderedAgentLines.isEmpty {
            let safeIndex = min(insertionIndex, lines.count)
            lines.insert(contentsOf: renderedAgentLines, at: safeIndex)
        }

        lines = collapseExcessiveBlankLines(lines)
        return finalizeLines(lines)
    }

    private static func updatingKeybindings(
        _ keybindings: [KeybindingAction: KeybindingShortcut],
        allowCtrlShortcutsInTerminal: Bool,
        in source: String
    ) -> String {
        var lines = splitLines(source)
        var bracketDepth = 0
        var braceDepth = 0
        var blockRanges: [Range<Int>] = []
        var activeStart: Int?
        var activeLastCode: Int?

        func closeActive() {
            guard let start = activeStart else { return }
            var end = (activeLastCode ?? start) + 1
            while end < lines.count && lines[end].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                end += 1
            }
            blockRanges.append(start..<end)
            activeStart = nil
            activeLastCode = nil
        }

        for index in lines.indices {
            let (code, _) = splitCodeAndComment(lines[index])
            let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)

            if bracketDepth > 0 || braceDepth > 0 {
                updateDelimiterDepth(code, bracketDepth: &bracketDepth, braceDepth: &braceDepth)
                if activeStart != nil {
                    activeLastCode = index
                }
                continue
            }

            if trimmed.isEmpty { continue }

            if let header = parseHeader(trimmed) {
                switch header {
                case .table(let name):
                    let normalized = normalizeIdentifier(name)
                    if normalized == "keybindings" || normalized == "shortcuts" {
                        if activeStart == nil {
                            activeStart = index
                        }
                        activeLastCode = index
                    } else {
                        closeActive()
                    }
                case .array:
                    closeActive()
                }
                continue
            }

            if let eqIndex = findAssignmentEquals(in: code) {
                let valuePart = String(code[code.index(after: eqIndex)...])
                updateDelimiterDepth(valuePart, bracketDepth: &bracketDepth, braceDepth: &braceDepth)
            }

            if activeStart != nil {
                activeLastCode = index
            }
        }
        closeActive()

        let renderedLines = renderKeybindings(
            keybindings,
            allowCtrlShortcutsInTerminal: allowCtrlShortcutsInTerminal
        )

        if blockRanges.isEmpty {
            guard !renderedLines.isEmpty else {
                return source.isEmpty ? "" : finalizeLines(lines)
            }
            while let last = lines.last, last.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                lines.removeLast()
            }
            if !lines.isEmpty {
                lines.append("")
            }
            lines.append(contentsOf: renderedLines)
            return finalizeLines(lines)
        }

        let insertionIndex = blockRanges[0].lowerBound
        for range in blockRanges.reversed() {
            lines.removeSubrange(range)
        }
        if !renderedLines.isEmpty {
            let safeIndex = min(insertionIndex, lines.count)
            lines.insert(contentsOf: renderedLines, at: safeIndex)
        }

        lines = collapseExcessiveBlankLines(lines)
        return finalizeLines(lines)
    }

    private static func renderKeybindings(
        _ keybindings: [KeybindingAction: KeybindingShortcut],
        allowCtrlShortcutsInTerminal: Bool
    ) -> [String] {
        var entries: [String] = []
        if allowCtrlShortcutsInTerminal {
            entries.append("allow_ctrl_shortcuts_in_terminal = true")
        }
        for action in KeybindingAction.allCases {
            if let custom = keybindings[action], custom != action.defaultShortcut {
                entries.append("\(action.rawValue) = \(quoteTOMLString(custom.canonicalString))")
            }
        }
        guard !entries.isEmpty else { return [] }
        return ["[keybindings]"] + entries
    }

    private static func renderAgents(_ agents: [AgentPreset]) -> [String] {
        var result: [String] = []
        for (idx, agent) in agents.enumerated() {
            if idx > 0 {
                result.append("")
            }
            result.append("[[agents]]")
            let trimmedID = agent.id.trimmingCharacters(in: .whitespacesAndNewlines)
            let derivedID = AgentPreset.makeID(from: agent.name)
            if !trimmedID.isEmpty, trimmedID != derivedID {
                result.append("id = \(quoteTOMLString(trimmedID))")
            }
            result.append("name = \(quoteTOMLString(agent.name))")
            result.append("command = \(quoteTOMLString(agent.command))")

            if let installHooks = agent.installHooksCommand?.trimmingCharacters(in: .whitespacesAndNewlines),
               !installHooks.isEmpty {
                result.append("install_hooks = \(quoteTOMLString(installHooks))")
            }
            if let uninstallHooks = agent.uninstallHooksCommand?.trimmingCharacters(in: .whitespacesAndNewlines),
               !uninstallHooks.isEmpty {
                result.append("uninstall_hooks = \(quoteTOMLString(uninstallHooks))")
            }
            if !agent.env.isEmpty {
                result.append("[agents.env]")
                for key in agent.env.keys.sorted() {
                    if let value = agent.env[key] {
                        result.append("\(formatTOMLKey(key)) = \(quoteTOMLString(value))")
                    }
                }
            }
        }
        return result
    }

    // MARK: - TOML Helpers

    private enum Header {
        case array(String)
        case table(String)
    }

    private static func parseHeader(_ trimmedCode: String) -> Header? {
        if trimmedCode.hasPrefix("[[") && trimmedCode.hasSuffix("]]") && !trimmedCode.contains("=") {
            let inner = trimmedCode.dropFirst(2).dropLast(2).trimmingCharacters(in: .whitespacesAndNewlines)
            return .array(inner)
        }
        if trimmedCode.hasPrefix("[") && trimmedCode.hasSuffix("]") && !trimmedCode.contains("=") {
            let inner = trimmedCode.dropFirst().dropLast().trimmingCharacters(in: .whitespacesAndNewlines)
            return .table(inner)
        }
        return nil
    }

    private static func applyHeader(
        _ header: Header,
        currentSection: inout String,
        currentArrayTable: inout String?,
        inAgentEnvSubtable: inout Bool
    ) {
        switch header {
        case .array(let inner):
            currentSection = ""
            inAgentEnvSubtable = false
            currentArrayTable = normalizeIdentifier(inner)
        case .table(let inner):
            let normalized = normalizeIdentifier(inner)
            if normalized == "agents.env", currentArrayTable == "agents" {
                inAgentEnvSubtable = true
            } else {
                inAgentEnvSubtable = false
                currentArrayTable = nil
                currentSection = inner
            }
        }
    }

    private static func normalizeIdentifier(_ value: String) -> String {
        value.replacingOccurrences(of: "_", with: "").lowercased()
    }

    private static func normalizeKey(section: String, key: String) -> String {
        let cleanKey = normalizeIdentifier(key)
        let cleanSection = normalizeIdentifier(section)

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

    private static func rebuildAssignmentLine(
        originalLine: String,
        rawKeyTrimmed: String,
        newValue: String,
        comment: String
    ) -> String {
        let indent = String(originalLine.prefix(while: { $0 == " " || $0 == "\t" }))
        if comment.isEmpty {
            return "\(indent)\(rawKeyTrimmed) = \(newValue)"
        }
        return "\(indent)\(rawKeyTrimmed) = \(newValue) \(comment)"
    }

    private static func splitCodeAndComment(_ line: String) -> (code: String, comment: String) {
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
            } else if ch == "#" {
                return (String(line[..<index]), String(line[index...]))
            } else if ch == "\"" {
                inDoubleQuote = true
            } else if ch == "'" {
                inSingleQuote = true
            }
        }
        return (line, "")
    }

    private static func findAssignmentEquals(in code: String) -> String.Index? {
        var inDoubleQuote = false
        var inSingleQuote = false
        var escaped = false

        for index in code.indices {
            let ch = code[index]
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

    private static func updateDelimiterDepth(
        _ code: String,
        bracketDepth: inout Int,
        braceDepth: inout Int
    ) {
        var inDoubleQuote = false
        var inSingleQuote = false
        var escaped = false

        for ch in code {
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
            } else {
                switch ch {
                case "\"": inDoubleQuote = true
                case "'": inSingleQuote = true
                case "[": bracketDepth += 1
                case "]": bracketDepth = max(0, bracketDepth - 1)
                case "{": braceDepth += 1
                case "}": braceDepth = max(0, braceDepth - 1)
                default: break
                }
            }
        }
    }

    private static func unquoteKey(_ raw: String) -> String {
        HammertimeConfigLoader.parseString(raw) ?? raw
    }

    private static func formatNumber(_ value: Double) -> String {
        if value.isFinite,
           value.rounded() == value,
           value >= Double(Int.min),
           value <= Double(Int.max) {
            return String(Int(value))
        }
        return String(value)
    }

    private static func quoteTOMLString(_ value: String) -> String {
        var escaped = ""
        escaped.reserveCapacity(value.count + 2)
        escaped.append("\"")
        for ch in value {
            switch ch {
            case "\\": escaped.append("\\\\")
            case "\"": escaped.append("\\\"")
            case "\n": escaped.append("\\n")
            case "\r": escaped.append("\\r")
            case "\t": escaped.append("\\t")
            default: escaped.append(ch)
            }
        }
        escaped.append("\"")
        return escaped
    }

    private static func formatTOMLKey(_ key: String) -> String {
        let isBareKey = !key.isEmpty && key.unicodeScalars.allSatisfy { scalar in
            (scalar >= "A" && scalar <= "Z")
                || (scalar >= "a" && scalar <= "z")
                || (scalar >= "0" && scalar <= "9")
                || scalar == "_"
                || scalar == "-"
        }
        return isBareKey ? key : quoteTOMLString(key)
    }

    private static func splitLines(_ source: String) -> [String] {
        guard !source.isEmpty else { return [] }
        let normalized = source.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.last == "" {
            lines.removeLast()
        }
        return lines
    }

    private static func collapseExcessiveBlankLines(_ lines: [String]) -> [String] {
        var result: [String] = []
        var previousWasBlank = false
        for line in lines {
            let isBlank = line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if isBlank {
                if !previousWasBlank && !result.isEmpty {
                    result.append("")
                }
                previousWasBlank = true
            } else {
                result.append(line)
                previousWasBlank = false
            }
        }
        while let last = result.last, last.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            result.removeLast()
        }
        return result
    }

    private static func finalizeLines(_ lines: [String]) -> String {
        var trimmed = lines
        while let last = trimmed.last, last.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            trimmed.removeLast()
        }
        guard !trimmed.isEmpty else { return "" }
        return trimmed.joined(separator: "\n") + "\n"
    }

    private static func writeAtomically(_ content: String, to url: URL) throws {
        let parent = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        try content.write(to: url, atomically: true, encoding: .utf8)
    }
}
