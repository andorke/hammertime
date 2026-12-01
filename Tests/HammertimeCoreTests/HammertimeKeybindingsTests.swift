import Foundation
import Testing
@testable import HammertimeCore

@Suite("HammertimeKeybindings")
struct HammertimeKeybindingsTests {
    @Test("Parses canonical strings, symbol strings, and function keys")
    func parsesShortcutFormats() {
        let ctrlD = KeybindingShortcut.parse("ctrl+d")
        #expect(ctrlD == KeybindingShortcut(key: "d", modifiers: [.control]))
        #expect(ctrlD?.canonicalString == "ctrl+d")
        #expect(ctrlD?.displayString == "⌃D")
        #expect(ctrlD?.usesControlModifier == true)

        let symOpen = KeybindingShortcut.parse("⌘⇧O")
        #expect(symOpen == KeybindingShortcut(key: "o", modifiers: [.command, .shift]))
        #expect(symOpen?.canonicalString == "shift+cmd+o")
        #expect(symOpen?.displayString == "⇧⌘O")

        let splitDown = KeybindingShortcut.parse("cmd+shift+\\")
        #expect(splitDown == KeybindingShortcut(key: "\\", modifiers: [.command, .shift]))

        let fnKey = KeybindingShortcut.parse("f7")
        #expect(fnKey == KeybindingShortcut(key: "f7", modifiers: []))
        #expect(fnKey?.displayString == "F7")
    }

    @Test("Rejects bare letters and invalid modifier-only shortcuts")
    func rejectsInvalidShortcuts() {
        #expect(KeybindingShortcut.parse("") == nil)
        #expect(KeybindingShortcut.parse("d") == nil)
        #expect(KeybindingShortcut.parse("shift+d") == nil)
        #expect(KeybindingShortcut.parse("cmd+") == nil)
        #expect(KeybindingShortcut.parse("cmd+shift") == nil)
    }

    @Test("Parses [keybindings] table and allow_ctrl_shortcuts_in_terminal from TOML")
    func parsesKeybindingsConfig() {
        let toml = """
        theme = "dark"

        [keybindings]
        allow_ctrl_shortcuts_in_terminal = true
        open_diff = "cmd+opt+d"
        open_in_stage = "⌥⌘S"
        """

        let parsed = HammertimeConfigLoader.parse(toml)
        #expect(parsed.allowCtrlShortcutsInTerminal == true)
        #expect(parsed.shortcut(for: .openDiff) == KeybindingShortcut(key: "d", modifiers: [.command, .option]))
        #expect(parsed.shortcut(for: .openInStage) == KeybindingShortcut(key: "s", modifiers: [.command, .option]))
        // Non-overridden actions preserve defaults
        #expect(parsed.shortcut(for: .quickOpen) == KeybindingAction.quickOpen.defaultShortcut)
    }

    @Test("Resets override to default when config specifies empty or default")
    func parsesDefaultResetOverride() {
        let base = """
        [keybindings]
        open_diff = "cmd+opt+d"
        """
        let override = """
        [keybindings]
        open_diff = "default"
        """

        var config = HammertimeConfigLoader.parse(base)
        #expect(config.keybindings[.openDiff] != nil)
        HammertimeConfigLoader.apply(toml: override, to: &config)
        #expect(config.keybindings[.openDiff] == nil)
        #expect(config.shortcut(for: .openDiff) == KeybindingAction.openDiff.defaultShortcut)
    }

    @Test("ConfigWriter writes, preserves siblings, and removes [keybindings] on reset")
    func configWriterKeybindingsRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("hammertime-keybindings-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let configURL = dir.appendingPathComponent("config.toml")
        let initial = """
        # User settings
        theme = "dark"
        tab_limit = 0
        """
        try initial.write(to: configURL, atomically: true, encoding: .utf8)

        let custom: [KeybindingAction: KeybindingShortcut] = [
            .openDiff: KeybindingShortcut(key: "d", modifiers: [.command, .option]),
            .quickOpen: KeybindingShortcut(key: "p", modifiers: [.command]),
        ]
        try HammertimeConfigWriter.updateGlobalKeybindings(
            custom,
            allowCtrlShortcutsInTerminal: true,
            at: configURL
        )

        let afterWrite = try String(contentsOf: configURL, encoding: .utf8)
        #expect(afterWrite.contains("# User settings"))
        #expect(afterWrite.contains("theme = \"dark\""))
        #expect(afterWrite.contains("[keybindings]"))
        #expect(afterWrite.contains("allow_ctrl_shortcuts_in_terminal = true"))

        let reloaded = HammertimeConfigLoader.parse(afterWrite)
        #expect(reloaded.allowCtrlShortcutsInTerminal == true)
        #expect(reloaded.shortcut(for: .openDiff) == KeybindingShortcut(key: "d", modifiers: [.command, .option]))
        #expect(reloaded.shortcut(for: .quickOpen) == KeybindingShortcut(key: "p", modifiers: [.command]))

        // Reset back to defaults removes the [keybindings] section cleanly
        try HammertimeConfigWriter.updateGlobalKeybindings(
            [:],
            allowCtrlShortcutsInTerminal: false,
            at: configURL
        )

        let afterReset = try String(contentsOf: configURL, encoding: .utf8)
        #expect(afterReset.contains("# User settings"))
        #expect(afterReset.contains("theme = \"dark\""))
        #expect(!afterReset.contains("[keybindings]"))
        let resetConfig = HammertimeConfigLoader.parse(afterReset)
        #expect(resetConfig.keybindings.isEmpty)
        #expect(resetConfig.allowCtrlShortcutsInTerminal == false)
    }
}
