import Foundation
import Testing
@testable import HammertimeCore

@Suite("HammertimeConfigWriterTests")
struct HammertimeConfigWriterTests {
    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("hammertime-config-writer-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("updateGlobalSettings creates missing directories and round-trips through HammertimeConfigLoader")
    func createsNewFileAndRoundTrips() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let configURL = dir.appendingPathComponent("nested/config/config.toml")
        let settings = HammertimeConfigWriter.EditableSettings(
            theme: .preset("tokyo-night"),
            editorFontName: "JetBrains Mono",
            editorFontSize: 13.5,
            tabWidth: 2,
            tabLimit: 24,
            formatOnSave: false,
            enableAgentControl: true
        )

        try HammertimeConfigWriter.updateGlobalSettings(settings, at: configURL)

        let raw = try String(contentsOf: configURL, encoding: .utf8)
        #expect(raw.contains("theme = \"tokyo-night\""))
        #expect(raw.contains("editor_font_name = \"JetBrains Mono\""))
        #expect(raw.contains("editor_font_size = 13.5"))
        #expect(raw.contains("tab_width = 2"))
        #expect(raw.contains("tab_limit = 24"))
        #expect(raw.contains("format_on_save = false"))
        #expect(raw.contains("enable_agent_control = true"))

        let loaded = HammertimeConfigLoader.load(
            globalURL: configURL,
            globalPluginsDirectory: nil,
            projectRoot: nil
        )
        #expect(loaded.theme == .preset("tokyo-night"))
        #expect(loaded.editorFontName == "JetBrains Mono")
        #expect(loaded.editorFontSize == 13.5)
        #expect(loaded.tabWidth == 2)
        #expect(loaded.tabLimit == 24)
        #expect(loaded.formatOnSave == false)
        #expect(loaded.enableAgentControl == true)
    }

    @Test("editor_font_size formats whole numbers without decimal suffix")
    func formatsWholeFontSizeCleanly() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let configURL = dir.appendingPathComponent("config.toml")
        let settings = HammertimeConfigWriter.EditableSettings(editorFontSize: 14.0)

        try HammertimeConfigWriter.updateGlobalSettings(settings, at: configURL)

        let raw = try String(contentsOf: configURL, encoding: .utf8)
        #expect(raw.contains("editor_font_size = 14\n"))
        #expect(!raw.contains("14.0"))
    }

    @Test("updateGlobalSettings preserves comments, multiline arrays, and unrelated tables")
    func updatesKeysWhilePreservingCommentsAndTables() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let configURL = dir.appendingPathComponent("config.toml")
        let initial = """
        # Top-level user comment
        theme = "dark" # keep inline comment
        editor_font_size = 12
        ignored_directories = [
            ".git",
            "dist",
        ]

        # Custom formatters
        [[formatters]]
        name = "SwiftFormat"
        command = "swiftformat"
        extensions = ["swift"]
        args = ["--stdinpath", "{file}"]

        # Custom themes
        [[themes]]
        id = "midnight"
        name = "Midnight"
        background = "#0b0e14"
        foreground = "#e6e6eb"

        # Custom actions
        [[actions]]
        name = "Run Tests"
        command = "swift"
        args = ["test"]
        contexts = ["file"]

        [[agents]]
        name = "Custom Bot"
        command = "custom-bot --fast"
        """
        try initial.write(to: configURL, atomically: true, encoding: .utf8)

        let updatedSettings = HammertimeConfigWriter.EditableSettings(
            theme: .light,
            editorFontName: "Fira Code",
            editorFontSize: 15,
            tabWidth: 2,
            tabLimit: 18,
            formatOnSave: false,
            enableAgentControl: true
        )

        try HammertimeConfigWriter.updateGlobalSettings(updatedSettings, at: configURL)

        let raw = try String(contentsOf: configURL, encoding: .utf8)
        #expect(raw.contains("# Top-level user comment"))
        #expect(raw.contains("theme = \"light\" # keep inline comment"))
        #expect(raw.contains("editor_font_size = 15"))
        #expect(raw.contains("# Custom formatters\n[[formatters]]"))
        #expect(raw.contains("# Custom themes\n[[themes]]"))
        #expect(raw.contains("# Custom actions\n[[actions]]"))

        let loaded = HammertimeConfigLoader.load(
            globalURL: configURL,
            globalPluginsDirectory: nil,
            projectRoot: nil
        )
        #expect(loaded.theme == .light)
        #expect(loaded.editorFontName == "Fira Code")
        #expect(loaded.editorFontSize == 15)
        #expect(loaded.tabWidth == 2)
        #expect(loaded.tabLimit == 18)
        #expect(loaded.formatOnSave == false)
        #expect(loaded.enableAgentControl == true)
        #expect(loaded.ignoredDirectories == [".git", "dist"])
        #expect(loaded.formatters.count == 1)
        #expect(loaded.formatters[0].name == "SwiftFormat")
        #expect(loaded.themes.count == 1)
        #expect(loaded.themes[0].id == "midnight")
        #expect(loaded.actions.count == 1)
        #expect(loaded.actions[0].name == "Run Tests")
        #expect(loaded.agents.contains(where: { $0.name == "Custom Bot" && $0.command == "custom-bot --fast" }))
    }

    @Test("updateGlobalSettings updates keys in [editor] and [features] without stale override conflicts")
    func avoidsStaleSectionOverrides() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let configURL = dir.appendingPathComponent("config.toml")
        let initial = """
        theme = "dark"
        editor_font_size = 13

        [editor]
        font_name = "Menlo"
        font_size = 12
        tab_width = 4
        tab_limit = 10
        format_on_save = true

        [features]
        agent_control = false
        """
        try initial.write(to: configURL, atomically: true, encoding: .utf8)

        let updatedSettings = HammertimeConfigWriter.EditableSettings(
            theme: .ghostty,
            editorFontName: "Berkeley Mono",
            editorFontSize: 14.5,
            tabWidth: 2,
            tabLimit: 30,
            formatOnSave: false,
            enableAgentControl: true
        )

        try HammertimeConfigWriter.updateGlobalSettings(updatedSettings, at: configURL)

        let loaded = HammertimeConfigLoader.load(
            globalURL: configURL,
            globalPluginsDirectory: nil,
            projectRoot: nil
        )
        #expect(loaded.theme == .ghostty)
        #expect(loaded.editorFontName == "Berkeley Mono")
        #expect(loaded.editorFontSize == 14.5)
        #expect(loaded.tabWidth == 2)
        #expect(loaded.tabLimit == 30)
        #expect(loaded.formatOnSave == false)
        #expect(loaded.enableAgentControl == true)
    }

    @Test("updateGlobalAgents replaces agents with escaping and preserves other tables and comments")
    func replacesAgentsAndRoundTrips() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let configURL = dir.appendingPathComponent("config.toml")
        let initial = """
        # Keep top-level comment
        theme = "dark"

        # Agent definitions
        [[agents]]
        name = "Old Agent"
        command = "old-cli"
        [agents.env]
        OLD_VAR = "1"

        # Formatter definitions
        [[formatters]]
        name = "Prettier"
        command = "prettier"
        extensions = ["ts"]

        [[agents]]
        name = "Second Old"
        command = "second-old"

        # Action definitions
        [[actions]]
        name = "Build"
        command = "swift"
        args = ["build"]
        """
        try initial.write(to: configURL, atomically: true, encoding: .utf8)

        let agents = [
            AgentPreset(
                name: "My Helper",
                command: #"my-cli --prompt "fix \"bugs\"" --path C:\work\repo"#
            ),
            AgentPreset(
                id: "custom-id",
                name: "Special Agent",
                command: "special --flag",
                env: ["API_MODE": "local", "QUOTED_VAL": #"a"b\c"#],
                installHooksCommand: "special hooks install",
                uninstallHooksCommand: "special hooks uninstall"
            ),
        ]

        try HammertimeConfigWriter.updateGlobalAgents(agents, at: configURL)

        let raw = try String(contentsOf: configURL, encoding: .utf8)
        #expect(raw.contains("# Keep top-level comment"))
        #expect(raw.contains("# Agent definitions"))
        #expect(raw.contains("# Formatter definitions\n[[formatters]]"))
        #expect(raw.contains("# Action definitions\n[[actions]]"))
        #expect(!raw.contains("Old Agent"))
        #expect(!raw.contains("Second Old"))
        #expect(!raw.contains("OLD_VAR"))
        #expect(!raw.contains("id = \"my-helper\""))
        #expect(raw.contains("id = \"custom-id\""))

        let loaded = HammertimeConfigLoader.load(
            globalURL: configURL,
            globalPluginsDirectory: nil,
            projectRoot: nil
        )
        #expect(loaded.theme == .dark)
        #expect(loaded.formatters.count == 1)
        #expect(loaded.formatters[0].name == "Prettier")
        #expect(loaded.actions.count == 1)
        #expect(loaded.actions[0].name == "Build")

        let helper = loaded.agents.first(where: { $0.id == "my-helper" })
        #expect(helper?.name == "My Helper")
        #expect(helper?.command == #"my-cli --prompt "fix \"bugs\"" --path C:\work\repo"#)

        let special = loaded.agents.first(where: { $0.id == "custom-id" })
        #expect(special?.name == "Special Agent")
        #expect(special?.command == "special --flag")
        #expect(special?.env == ["API_MODE": "local", "QUOTED_VAL": #"a"b\c"#])
        #expect(special?.installHooksCommand == "special hooks install")
        #expect(special?.uninstallHooksCommand == "special hooks uninstall")
        #expect(!loaded.agents.contains(where: { $0.name == "Old Agent" }))
        #expect(!loaded.agents.contains(where: { $0.name == "Second Old" }))

        // Removing all agents removes [[agents]] blocks while preserving other tables
        try HammertimeConfigWriter.updateGlobalAgents([], at: configURL)
        let afterClear = try String(contentsOf: configURL, encoding: .utf8)
        #expect(!afterClear.contains("[[agents]]"))
        #expect(afterClear.contains("[[formatters]]"))
        #expect(afterClear.contains("[[actions]]"))

        let loadedAfterClear = HammertimeConfigLoader.load(
            globalURL: configURL,
            globalPluginsDirectory: nil,
            projectRoot: nil
        )
        #expect(!loadedAfterClear.agents.contains(where: { $0.id == "my-helper" }))
        #expect(!loadedAfterClear.agents.contains(where: { $0.id == "custom-id" }))
        #expect(loadedAfterClear.formatters.count == 1)
    }

    @Test("ensureGlobalConfigFile creates starter file when missing and does not overwrite existing file")
    func ensureGlobalConfigFileBehavior() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let configURL = dir.appendingPathComponent("hammertime/config.toml")
        let customDefaults = HammertimeConfig(
            theme: .dark,
            editorFontName: "SFMono-Regular",
            editorFontSize: 14,
            tabWidth: 2,
            tabLimit: 12,
            enableAgentControl: true,
            formatOnSave: false
        )

        let createdURL = try HammertimeConfigWriter.ensureGlobalConfigFile(
            at: configURL,
            defaults: customDefaults
        )
        #expect(createdURL == configURL)
        #expect(FileManager.default.fileExists(atPath: configURL.path))

        let loaded = HammertimeConfigLoader.load(
            globalURL: configURL,
            globalPluginsDirectory: nil,
            projectRoot: nil
        )
        #expect(loaded.theme == .dark)
        #expect(loaded.editorFontName == "SFMono-Regular")
        #expect(loaded.editorFontSize == 14)
        #expect(loaded.tabWidth == 2)
        #expect(loaded.tabLimit == 12)
        #expect(loaded.formatOnSave == false)
        #expect(loaded.enableAgentControl == true)

        // Write sentinel content and ensure calling again does NOT overwrite
        let sentinel = "# Custom untouched config\ntheme = \"light\"\n"
        try sentinel.write(to: configURL, atomically: true, encoding: .utf8)

        let returnedURL = try HammertimeConfigWriter.ensureGlobalConfigFile(
            at: configURL,
            defaults: customDefaults
        )
        #expect(returnedURL == configURL)
        let afterEnsure = try String(contentsOf: configURL, encoding: .utf8)
        #expect(afterEnsure == sentinel)
    }

    @Test("HammertimeConfigWriter throws instead of overwriting when existing config file cannot be read")
    func throwsInsteadOfOverwritingUnreadableConfigFile() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let configURL = dir.appendingPathComponent("config.toml")
        let invalidUTF8 = Data([0xFF, 0xFE, 0x80, 0x81])
        try invalidUTF8.write(to: configURL)

        var settingsThrew = false
        do {
            try HammertimeConfigWriter.updateGlobalSettings(
                HammertimeConfigWriter.EditableSettings(theme: .dark),
                at: configURL
            )
        } catch {
            settingsThrew = true
        }
        #expect(settingsThrew)
        #expect(try Data(contentsOf: configURL) == invalidUTF8)

        var agentsThrew = false
        do {
            try HammertimeConfigWriter.updateGlobalAgents(
                [AgentPreset(name: "Bot", command: "bot")],
                at: configURL
            )
        } catch {
            agentsThrew = true
        }
        #expect(agentsThrew)
        #expect(try Data(contentsOf: configURL) == invalidUTF8)
    }
}
