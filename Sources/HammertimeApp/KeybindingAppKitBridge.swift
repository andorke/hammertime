import AppKit
import HammertimeCore

extension KeybindingShortcut {
    var menuKeyEquivalent: String {
        switch key {
        case "f1": return String(UnicodeScalar(NSF1FunctionKey)!)
        case "f2": return String(UnicodeScalar(NSF2FunctionKey)!)
        case "f3": return String(UnicodeScalar(NSF3FunctionKey)!)
        case "f4": return String(UnicodeScalar(NSF4FunctionKey)!)
        case "f5": return String(UnicodeScalar(NSF5FunctionKey)!)
        case "f6": return String(UnicodeScalar(NSF6FunctionKey)!)
        case "f7": return String(UnicodeScalar(NSF7FunctionKey)!)
        case "f8": return String(UnicodeScalar(NSF8FunctionKey)!)
        case "f9": return String(UnicodeScalar(NSF9FunctionKey)!)
        case "f10": return String(UnicodeScalar(NSF10FunctionKey)!)
        case "f11": return String(UnicodeScalar(NSF11FunctionKey)!)
        case "f12": return String(UnicodeScalar(NSF12FunctionKey)!)
        case "up": return String(UnicodeScalar(NSUpArrowFunctionKey)!)
        case "down": return String(UnicodeScalar(NSDownArrowFunctionKey)!)
        case "left": return String(UnicodeScalar(NSLeftArrowFunctionKey)!)
        case "right": return String(UnicodeScalar(NSRightArrowFunctionKey)!)
        case "return": return "\r"
        case "tab": return "\t"
        case "space": return " "
        case "backspace": return String(UnicodeScalar(NSBackspaceCharacter)!)
        default:
            return key
        }
    }

    var menuModifierMask: NSEvent.ModifierFlags {
        var mask: NSEvent.ModifierFlags = []
        if modifiers.contains(.command) { mask.insert(.command) }
        if modifiers.contains(.control) { mask.insert(.control) }
        if modifiers.contains(.option) { mask.insert(.option) }
        if modifiers.contains(.shift) { mask.insert(.shift) }
        return mask
    }

    func apply(to menuItem: NSMenuItem) {
        menuItem.keyEquivalent = menuKeyEquivalent
        menuItem.keyEquivalentModifierMask = menuModifierMask
    }

    func matches(event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return false }
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard mods == menuModifierMask else { return false }
        guard let eventKey = Self.canonicalKey(from: event) else { return false }
        return eventKey == key
    }

    static func from(event: NSEvent) -> KeybindingShortcut? {
        guard event.type == .keyDown else { return nil }
        guard event.keyCode != 53 else { return nil } // Never bind Escape
        guard let canonicalKey = canonicalKey(from: event) else { return nil }

        let rawMods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        var mods: Set<KeybindingModifier> = []
        if rawMods.contains(.command) { mods.insert(.command) }
        if rawMods.contains(.control) { mods.insert(.control) }
        if rawMods.contains(.option) { mods.insert(.option) }
        if rawMods.contains(.shift) { mods.insert(.shift) }

        return KeybindingShortcut.parse(
            (KeybindingModifier.canonicalOrder.filter { mods.contains($0) }.map(\.canonicalToken) + [canonicalKey])
                .joined(separator: "+")
        )
    }

    static func canonicalKey(from event: NSEvent) -> String? {
        if let mapped = ansiKeyCodeMap[event.keyCode] {
            return mapped
        }
        guard let raw = event.charactersIgnoringModifiers, !raw.isEmpty else {
            return nil
        }
        if let scalar = raw.unicodeScalars.first {
            switch Int(scalar.value) {
            case NSF1FunctionKey: return "f1"
            case NSF2FunctionKey: return "f2"
            case NSF3FunctionKey: return "f3"
            case NSF4FunctionKey: return "f4"
            case NSF5FunctionKey: return "f5"
            case NSF6FunctionKey: return "f6"
            case NSF7FunctionKey: return "f7"
            case NSF8FunctionKey: return "f8"
            case NSF9FunctionKey: return "f9"
            case NSF10FunctionKey: return "f10"
            case NSF11FunctionKey: return "f11"
            case NSF12FunctionKey: return "f12"
            case NSUpArrowFunctionKey: return "up"
            case NSDownArrowFunctionKey: return "down"
            case NSLeftArrowFunctionKey: return "left"
            case NSRightArrowFunctionKey: return "right"
            default: break
            }
        }
        let lower = raw.lowercased()
        if lower.count == 1, let ch = lower.first, ch.isASCII {
            return lower
        }
        return nil
    }

    // Standard US ANSI virtual key codes so shortcuts stay layout-independent (e.g. Russian keyboard layout).
    private static let ansiKeyCodeMap: [UInt16: String] = [
        0: "a", 1: "s", 2: "d", 3: "f", 4: "h", 5: "g", 6: "z", 7: "x", 8: "c", 9: "v",
        11: "b", 12: "q", 13: "w", 14: "e", 15: "r", 16: "y", 17: "t",
        18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9", 26: "7",
        27: "-", 28: "8", 29: "0", 30: "]", 31: "o", 32: "u", 33: "[", 34: "i", 35: "p",
        36: "return", 37: "l", 38: "j", 39: "'", 40: "k", 41: ";", 42: "\\", 43: ",",
        44: "/", 45: "n", 46: "m", 47: ".", 48: "tab", 49: "space", 50: "`", 51: "backspace",
        96: "f5", 97: "f6", 98: "f7", 99: "f3", 100: "f8", 101: "f9", 103: "f11",
        109: "f10", 111: "f12", 118: "f4", 120: "f2", 122: "f1",
        123: "left", 124: "right", 125: "down", 126: "up",
    ]
}

@MainActor
final class TerminalShortcutYieldRegistry {
    static let shared = TerminalShortcutYieldRegistry()

    private(set) var effectiveShortcuts: [KeybindingAction: KeybindingShortcut] = {
        var map: [KeybindingAction: KeybindingShortcut] = [:]
        for action in KeybindingAction.allCases {
            map[action] = action.defaultShortcut
        }
        return map
    }()
    private(set) var allowCtrlShortcutsInTerminal: Bool = false

    func update(from config: HammertimeConfig) {
        effectiveShortcuts = config.effectiveKeybindings
        allowCtrlShortcutsInTerminal = config.allowCtrlShortcutsInTerminal
    }

    func shouldYieldToMainMenu(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return false }
        // Escape always goes straight to the terminal PTY.
        if event.keyCode == 53 {
            return false
        }

        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let rawKey = event.charactersIgnoringModifiers ?? ""
        let f12Key = String(UnicodeScalar(NSF12FunctionKey)!)

        if mods == .option && rawKey == f12Key {
            return true
        }

        // Check all dynamically configured action shortcuts first.
        for shortcut in effectiveShortcuts.values {
            if shortcut.usesControlModifier && !allowCtrlShortcutsInTerminal {
                continue
            }
            if shortcut.matches(event: event) {
                return true
            }
        }

        // Core macOS / editor / window Cmd shortcuts (never Ctrl+*).
        guard mods.contains(.command), !mods.contains(.control), !mods.contains(.option) else {
            return false
        }
        if mods == .command {
            let coreKeyCodes: Set<UInt16> = [13, 31, 1, 45, 12, 4, 46, 8, 9, 7, 0, 6, 43]
            return coreKeyCodes.contains(event.keyCode)
        }
        if mods == [.command, .shift] {
            let coreShiftKeyCodes: Set<UInt16> = [45, 6]
            return coreShiftKeyCodes.contains(event.keyCode) || rawKey == f12Key
        }
        return false
    }
}
