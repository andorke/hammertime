import Foundation

public enum KeybindingModifier: String, Sendable, Equatable, Hashable, CaseIterable, Codable {
    case control
    case option
    case shift
    case command

    public var canonicalToken: String {
        switch self {
        case .control: return "ctrl"
        case .option: return "opt"
        case .shift: return "shift"
        case .command: return "cmd"
        }
    }

    public var displaySymbol: String {
        switch self {
        case .control: return "⌃"
        case .option: return "⌥"
        case .shift: return "⇧"
        case .command: return "⌘"
        }
    }

    public static let canonicalOrder: [KeybindingModifier] = [.control, .option, .shift, .command]
}

public struct KeybindingShortcut: Sendable, Equatable, Hashable, Codable {
    public let key: String
    public let modifiers: Set<KeybindingModifier>

    public init(key: String, modifiers: Set<KeybindingModifier>) {
        self.key = key.lowercased()
        self.modifiers = modifiers
    }

    public var usesControlModifier: Bool {
        modifiers.contains(.control)
    }

    public var canonicalString: String {
        var parts = KeybindingModifier.canonicalOrder
            .filter { modifiers.contains($0) }
            .map(\.canonicalToken)
        parts.append(key)
        return parts.joined(separator: "+")
    }

    public var displayString: String {
        let prefix = KeybindingModifier.canonicalOrder
            .filter { modifiers.contains($0) }
            .map(\.displaySymbol)
            .joined()
        return prefix + Self.displayKeyName(for: key)
    }

    public static func parse(_ raw: String) -> KeybindingShortcut? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Support compact symbol notation like "⌘⇧O", "⌃D", "⌥⇧F"
        var symbolMods: Set<KeybindingModifier> = []
        var remainder = trimmed
        while let first = remainder.first {
            switch first {
            case "⌘":
                symbolMods.insert(.command)
                remainder.removeFirst()
            case "⌃":
                symbolMods.insert(.control)
                remainder.removeFirst()
            case "⌥":
                symbolMods.insert(.option)
                remainder.removeFirst()
            case "⇧":
                symbolMods.insert(.shift)
                remainder.removeFirst()
            default:
                break
            }
            if !["⌘", "⌃", "⌥", "⇧"].contains(first) {
                break
            }
        }
        if !symbolMods.isEmpty {
            guard let normalizedKey = normalizeKeyToken(remainder) else { return nil }
            guard isValidCombination(key: normalizedKey, modifiers: symbolMods) else { return nil }
            return KeybindingShortcut(key: normalizedKey, modifiers: symbolMods)
        }

        // Support canonical '+' separated strings like "ctrl+d", "cmd+shift+\\"
        let rawTokens = splitTokens(trimmed)
        guard !rawTokens.isEmpty else { return nil }

        var mods: Set<KeybindingModifier> = []
        var keyToken: String?

        for token in rawTokens {
            let lower = token.lowercased()
            switch lower {
            case "cmd", "command", "meta", "super":
                mods.insert(.command)
            case "ctrl", "control":
                mods.insert(.control)
            case "opt", "option", "alt":
                mods.insert(.option)
            case "shift":
                mods.insert(.shift)
            default:
                guard keyToken == nil else { return nil }
                keyToken = token
            }
        }

        guard let rawKey = keyToken,
              let normalizedKey = normalizeKeyToken(rawKey),
              isValidCombination(key: normalizedKey, modifiers: mods)
        else {
            return nil
        }

        return KeybindingShortcut(key: normalizedKey, modifiers: mods)
    }

    private static func splitTokens(_ raw: String) -> [String] {
        // Handle literal '+' key like "cmd++" cleanly
        if raw.hasSuffix("++") {
            let prefix = String(raw.dropLast(2))
            var tokens = prefix.split(separator: "+").map { String($0).trimmingCharacters(in: .whitespaces) }
            tokens.append("+")
            return tokens.filter { !$0.isEmpty }
        }
        return raw
            .split(separator: "+")
            .map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    private static func normalizeKeyToken(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()

        switch lower {
        case "backslash": return "\\"
        case "slash": return "/"
        case "comma": return ","
        case "period", "dot": return "."
        case "minus", "dash": return "-"
        case "equal", "equals": return "="
        case "plus": return "+"
        case "leftbracket", "lbracket": return "["
        case "rightbracket", "rbracket": return "]"
        case "space", "spacebar": return "space"
        case "enter", "return", "↩": return "return"
        case "tab", "⇥": return "tab"
        case "backspace", "delete", "⌫": return "backspace"
        case "up", "↑": return "up"
        case "down", "↓": return "down"
        case "left", "←": return "left"
        case "right", "→": return "right"
        case "f1", "f2", "f3", "f4", "f5", "f6", "f7", "f8", "f9", "f10", "f11", "f12":
            return lower
        default:
            if lower.count == 1, let scalar = lower.unicodeScalars.first {
                let allowedPunctuation: Set<Character> = ["\\", "/", ",", ".", "[", "]", "-", "=", "+", ";", "'", "`"]
                let ch = Character(scalar)
                if ch.isASCII && (ch.isLetter || ch.isNumber || allowedPunctuation.contains(ch)) {
                    return lower
                }
            }
            return nil
        }
    }

    private static func isValidCombination(key: String, modifiers: Set<KeybindingModifier>) -> Bool {
        if key.hasPrefix("f"), let num = Int(key.dropFirst()), (1...12).contains(num) {
            return true
        }
        // Require at least one primary modifier (Cmd / Ctrl / Opt) so typing text is never hijacked.
        return modifiers.contains(.command) || modifiers.contains(.control) || modifiers.contains(.option)
    }

    private static func displayKeyName(for key: String) -> String {
        switch key {
        case "up": return "↑"
        case "down": return "↓"
        case "left": return "←"
        case "right": return "→"
        case "return": return "↩"
        case "tab": return "⇥"
        case "space": return "Space"
        case "backspace": return "⌫"
        default:
            return key.uppercased()
        }
    }
}

public enum KeybindingAction: String, Sendable, Equatable, Hashable, CaseIterable, Codable {
    case openDiff = "open_diff"
    case openInStage = "open_in_stage"
    case toggleStagePanel = "toggle_stage_panel"
    case toggleGitLog = "toggle_git_log"
    case quickOpen = "quick_open"
    case recentFiles = "recent_files"
    case findInFiles = "find_in_files"
    case commandPalette = "command_palette"
    case toggleProjectTree = "toggle_project_tree"
    case toggleWorkspaces = "toggle_workspaces"
    case toggleGitSidebar = "toggle_git_sidebar"
    case splitPaneRight = "split_pane_right"
    case splitPaneDown = "split_pane_down"
    case commitChanges = "commit_changes"
    case newTerminal = "new_terminal"
    case splitTerminalVertically = "split_terminal_vertically"
    case splitTerminalHorizontally = "split_terminal_horizontally"
    case nextAttentionTerminal = "next_attention_terminal"
    case openSessionRadar = "open_session_radar"
    case sendSelectionToAgent = "send_selection_to_agent"
    case formatDocument = "format_document"

    public var title: String {
        switch self {
        case .openDiff: return "Open / Toggle Diff"
        case .openInStage: return "Open File / Diff in Right Stage"
        case .toggleStagePanel: return "Toggle Right Stage Panel"
        case .toggleGitLog: return "Toggle Git Log Tree Dock"
        case .quickOpen: return "Quick Open"
        case .recentFiles: return "Recent & Agent Files"
        case .findInFiles: return "Find in Files"
        case .commandPalette: return "Command Palette"
        case .toggleProjectTree: return "Project Files"
        case .toggleWorkspaces: return "Workspaces & Terminals Pods"
        case .toggleGitSidebar: return "Git Sidebar"
        case .splitPaneRight: return "Split Pane Right"
        case .splitPaneDown: return "Split Pane Down"
        case .commitChanges: return "Git Commit"
        case .newTerminal: return "New Terminal Tab"
        case .splitTerminalVertically: return "Split Terminal Vertically"
        case .splitTerminalHorizontally: return "Split Terminal Horizontally"
        case .nextAttentionTerminal: return "Next Attention Terminal"
        case .openSessionRadar: return "Live CLI Session Radar"
        case .sendSelectionToAgent: return "Send Selection to Agent"
        case .formatDocument: return "Format Document"
        }
    }

    public var category: String {
        switch self {
        case .openDiff, .commitChanges:
            return "Git"
        case .openInStage, .toggleStagePanel, .toggleGitLog, .commandPalette,
             .toggleProjectTree, .toggleWorkspaces, .toggleGitSidebar, .splitPaneRight, .splitPaneDown:
            return "View & Layout"
        case .quickOpen, .recentFiles:
            return "File & Navigation"
        case .findInFiles, .sendSelectionToAgent, .formatDocument:
            return "Editing & Search"
        case .newTerminal, .splitTerminalVertically, .splitTerminalHorizontally,
             .nextAttentionTerminal, .openSessionRadar:
            return "Terminal & Agents"
        }
    }

    public var defaultShortcut: KeybindingShortcut {
        switch self {
        case .openDiff:
            return KeybindingShortcut(key: "d", modifiers: [.control])
        case .openInStage:
            return KeybindingShortcut(key: "e", modifiers: [.command, .option])
        case .toggleStagePanel:
            return KeybindingShortcut(key: "e", modifiers: [.command])
        case .toggleGitLog:
            return KeybindingShortcut(key: "9", modifiers: [.command, .shift])
        case .quickOpen:
            return KeybindingShortcut(key: "o", modifiers: [.command, .shift])
        case .recentFiles:
            return KeybindingShortcut(key: "e", modifiers: [.command, .shift])
        case .findInFiles:
            return KeybindingShortcut(key: "f", modifiers: [.command, .shift])
        case .commandPalette:
            return KeybindingShortcut(key: "p", modifiers: [.command, .shift])
        case .toggleProjectTree:
            return KeybindingShortcut(key: "1", modifiers: [.command])
        case .toggleWorkspaces:
            return KeybindingShortcut(key: "2", modifiers: [.command])
        case .toggleGitSidebar:
            return KeybindingShortcut(key: "9", modifiers: [.command])
        case .splitPaneRight:
            return KeybindingShortcut(key: "\\", modifiers: [.command])
        case .splitPaneDown:
            return KeybindingShortcut(key: "\\", modifiers: [.command, .shift])
        case .commitChanges:
            return KeybindingShortcut(key: "k", modifiers: [.command])
        case .newTerminal:
            return KeybindingShortcut(key: "t", modifiers: [.command])
        case .splitTerminalVertically:
            return KeybindingShortcut(key: "d", modifiers: [.command])
        case .splitTerminalHorizontally:
            return KeybindingShortcut(key: "d", modifiers: [.command, .shift])
        case .nextAttentionTerminal:
            return KeybindingShortcut(key: "j", modifiers: [.command])
        case .openSessionRadar:
            return KeybindingShortcut(key: "a", modifiers: [.command, .shift])
        case .sendSelectionToAgent:
            return KeybindingShortcut(key: "l", modifiers: [.command, .shift])
        case .formatDocument:
            return KeybindingShortcut(key: "f", modifiers: [.option, .shift])
        }
    }

    public static func fromConfigKey(_ rawKey: String) -> KeybindingAction? {
        let cleaned = rawKey
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "_")
        if let exact = KeybindingAction(rawValue: cleaned) {
            return exact
        }
        let compact = cleaned.replacingOccurrences(of: "_", with: "")
        return Self.allCases.first {
            $0.rawValue.replacingOccurrences(of: "_", with: "") == compact
        }
    }
}
