import Foundation
import Testing
@testable import HammertimeCore

@Suite("ThemeTests")
struct ThemeTests {
    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("hammertime-theme-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("HammertimeTheme parses built-in modes, ghostty, and preset IDs")
    func parsesHammertimeThemeValues() {
        #expect(HammertimeTheme(rawValue: "system") == .system)
        #expect(HammertimeTheme(rawValue: "DARK") == .dark)
        #expect(HammertimeTheme(rawValue: " light ") == .light)
        #expect(HammertimeTheme(rawValue: "ghostty") == .ghostty)
        #expect(HammertimeTheme(rawValue: "tokyo-night") == .preset("tokyo-night"))
        #expect(HammertimeTheme(rawValue: "Catppuccin-Mocha") == .preset("catppuccin-mocha"))
        #expect(HammertimeTheme(rawValue: "   ") == nil)

        #expect(HammertimeTheme.system.rawValue == "system")
        #expect(HammertimeTheme.dark.rawValue == "dark")
        #expect(HammertimeTheme.light.rawValue == "light")
        #expect(HammertimeTheme.ghostty.rawValue == "ghostty")
        #expect(HammertimeTheme.preset("nord").rawValue == "nord")
    }

    @Test("HammertimeColorPalette normalizes hex colors, infers appearance, and fills 16 ANSI slots")
    func normalizesHexAndAppearance() {
        #expect(HammertimeColorPalette.normalizeHex("#ABC") == "#aabbcc")
        #expect(HammertimeColorPalette.normalizeHex("1A2B3C") == "#1a2b3c")
        #expect(HammertimeColorPalette.normalizeHex(" #0b0e14 ") == "#0b0e14")
        #expect(HammertimeColorPalette.normalizeHex("not-hex") == nil)
        #expect(HammertimeColorPalette.normalizeHex("#12345") == nil)

        #expect(HammertimeColorPalette.inferredAppearance(forBackgroundHex: "#0b0e14") == .dark)
        #expect(HammertimeColorPalette.inferredAppearance(forBackgroundHex: "#2e3440") == .dark)
        #expect(HammertimeColorPalette.inferredAppearance(forBackgroundHex: "#fdf6e3") == .light)
        #expect(HammertimeColorPalette.inferredAppearance(forBackgroundHex: "#eff1f5") == .light)

        let palette = HammertimeColorPalette(
            id: "mini",
            name: "Mini",
            appearance: .dark,
            background: "112233",
            elevatedBackground: "#223344",
            foreground: "#eee",
            secondaryForeground: "#aaa",
            tertiaryForeground: "#666",
            accent: "#4E8EF7",
            selectionBackground: "#334455",
            cursor: "#fff",
            keyword: "#ff00ff",
            string: "#00ff00",
            comment: "#777777",
            number: "#ffff00",
            type: "#00ffff",
            function: "#0088ff",
            property: "#88aaff",
            constant: "#aa88ff",
            punctuation: "#cccccc",
            ansiPalette: ["#111", "ff0000"]
        )
        #expect(palette.background == "#112233")
        #expect(palette.foreground == "#eeeeee")
        #expect(palette.accent == "#4e8ef7")
        #expect(palette.cursor == "#ffffff")
        #expect(palette.ansiPalette.count == 16)
        #expect(palette.ansiPalette[0] == "#111111")
        #expect(palette.ansiPalette[1] == "#ff0000")
    }

    @Test("Built-in presets include Islands and classic themes with valid 4-step surfaces, signals, and 16 ANSI entries")
    func builtInPresetsAreComplete() {
        let ids = HammertimeThemePresets.all.map(\.id)
        #expect(ids == [
            "islands-dark",
            "islands-light",
            "hammer-forge",
            "ayu-dark",
            "tokyo-night",
            "catppuccin-mocha",
            "catppuccin-latte",
            "gruvbox-dark",
            "nord",
            "solarized-light",
        ])

        for preset in HammertimeThemePresets.all {
            #expect(HammertimeColorPalette.normalizeHex(preset.background) == preset.background)
            #expect(HammertimeColorPalette.normalizeHex(preset.foreground) == preset.foreground)
            #expect(HammertimeColorPalette.normalizeHex(preset.accent) == preset.accent)
            #expect(HammertimeColorPalette.normalizeHex(preset.keyword) == preset.keyword)
            #expect(HammertimeColorPalette.normalizeHex(preset.canvasFrame) == preset.canvasFrame)
            #expect(HammertimeColorPalette.normalizeHex(preset.islandSurface) == preset.islandSurface)
            #expect(HammertimeColorPalette.normalizeHex(preset.islandElevated) == preset.islandElevated)
            #expect(HammertimeColorPalette.normalizeHex(preset.terminalWell) == preset.terminalWell)
            #expect(HammertimeColorPalette.normalizeHex(preset.selectionSurface) == preset.selectionSurface)
            #expect(HammertimeColorPalette.normalizeHex(preset.signalAttention) == preset.signalAttention)
            #expect(HammertimeColorPalette.normalizeHex(preset.signalError) == preset.signalError)
            #expect(HammertimeColorPalette.normalizeHex(preset.signalLive) == preset.signalLive)
            #expect(preset.ansiPalette.count == 16)
            for ansi in preset.ansiPalette {
                #expect(HammertimeColorPalette.normalizeHex(ansi) == ansi)
            }
        }

        #expect(HammertimeThemePresets.islandsDark.appearance == .dark)
        #expect(HammertimeThemePresets.islandsLight.appearance == .light)
        #expect(HammertimeThemePresets.hammerForge.appearance == .dark)
        #expect(HammertimeThemePresets.catppuccinLatte.appearance == .light)
        #expect(HammertimeThemePresets.solarizedLight.appearance == .light)
        #expect(HammertimeThemePresets.tokyoNight.appearance == .dark)
        #expect(HammertimeThemePresets.nord.appearance == .dark)
    }

    @Test("Islands Dark, Islands Light, and Hammer Forge expose exact 90/8/2 surface ladder and semantic signals")
    func islandsPresetsExposeExactTokens() throws {
        let missingGhostty = FileManager.default.temporaryDirectory
            .appendingPathComponent("nonexistent-ghostty-\(UUID().uuidString)")
        let config = HammertimeConfig()

        let dark = try #require(config.resolvePalette(for: .preset("islands-dark"), ghosttyConfigURL: missingGhostty))
        #expect(dark.appearance == .dark)
        #expect(dark.canvasFrame == "#0e1014")
        #expect(dark.islandSurface == "#16181e")
        #expect(dark.islandElevated == "#1c1f26")
        #expect(dark.terminalWell == "#111318")
        #expect(dark.selectionSurface == "#232834")
        #expect(dark.accent == "#528bff")
        #expect(dark.signalAttention == "#d99b26")
        #expect(dark.signalError == "#dc5959")
        #expect(dark.signalLive == "#47a86a")

        let light = try #require(config.resolvePalette(for: .preset("islands-light"), ghosttyConfigURL: missingGhostty))
        #expect(light.appearance == .light)
        #expect(light.canvasFrame == "#e5e8ee")
        #expect(light.islandSurface == "#ffffff")
        #expect(light.islandElevated == "#f5f6f9")
        #expect(light.terminalWell == "#fafbfc")
        #expect(light.selectionSurface == "#e8eef9")
        #expect(light.accent == "#2f66d0")
        #expect(light.signalAttention == "#b57a14")
        #expect(light.signalError == "#c43d3d")
        #expect(light.signalLive == "#237a45")

        let forge = try #require(config.resolvePalette(for: .preset("hammer-forge"), ghosttyConfigURL: missingGhostty))
        #expect(forge.appearance == .dark)
        #expect(forge.canvasFrame == "#0e1014")
        #expect(forge.islandSurface == "#16181e")
        #expect(forge.accent == "#e6a23c")
    }

    @Test("Legacy [[themes]] with only background deterministically derives 4 surfaces and 3 semantic signals")
    func legacyThemesDeriveIslandsSurfacesAndSignals() throws {
        let missingGhostty = FileManager.default.temporaryDirectory
            .appendingPathComponent("nonexistent-ghostty-\(UUID().uuidString)")

        let config = HammertimeConfigLoader.parse("""
        [[themes]]
        id = "legacy-dark"
        name = "Legacy Dark"
        background = "#141820"

        [[themes]]
        id = "legacy-light"
        name = "Legacy Light"
        background = "#f4f5f7"
        """)

        let dark = try #require(config.resolvePalette(for: .preset("legacy-dark"), ghosttyConfigURL: missingGhostty))
        #expect(dark.appearance == .dark)
        #expect(dark.canvasFrame == HammertimeColorPalette.blend(dark.background, with: "#000000", fraction: 0.22))
        #expect(dark.islandSurface == dark.elevatedBackground)
        #expect(dark.islandElevated == HammertimeColorPalette.blend(dark.elevatedBackground, with: dark.foreground, fraction: 0.06))
        #expect(dark.terminalWell == dark.background)
        #expect(dark.selectionSurface == dark.selectionBackground)
        #expect(dark.signalAttention == "#d99b26")
        #expect(dark.signalError == "#dc5959")
        #expect(dark.signalLive == "#47a86a")

        let light = try #require(config.resolvePalette(for: .preset("legacy-light"), ghosttyConfigURL: missingGhostty))
        #expect(light.appearance == .light)
        #expect(light.canvasFrame == HammertimeColorPalette.blend(light.background, with: light.foreground, fraction: 0.08))
        #expect(light.islandSurface == HammertimeColorPalette.blend(light.background, with: "#ffffff", fraction: 0.70))
        #expect(light.islandElevated == HammertimeColorPalette.blend(light.background, with: light.foreground, fraction: 0.03))
        #expect(light.terminalWell == light.background)
        #expect(light.selectionSurface == light.selectionBackground)
        #expect(light.signalAttention == "#b57a14")
        #expect(light.signalError == "#c43d3d")
        #expect(light.signalLive == "#237a45")
    }

    @Test("Custom [[themes]] can explicitly override Islands surface ladder and semantic signal keys")
    func customThemesOverrideIslandsTokens() throws {
        let missingGhostty = FileManager.default.temporaryDirectory
            .appendingPathComponent("nonexistent-ghostty-\(UUID().uuidString)")

        let config = HammertimeConfigLoader.parse("""
        [[themes]]
        id = "custom-islands"
        name = "Custom Islands"
        background = "#101216"
        canvas_frame = "#090a0d"
        island_surface = "#181b22"
        island_elevated = "#212630"
        terminal_well = "#0c0e12"
        selection_surface = "#2a3140"
        signal_attention = "#f0a500"
        signal_error = "#e5484d"
        signal_live = "#30a46c"
        """)

        let palette = try #require(config.resolvePalette(for: .preset("custom-islands"), ghosttyConfigURL: missingGhostty))
        #expect(palette.canvasFrame == "#090a0d")
        #expect(palette.islandSurface == "#181b22")
        #expect(palette.islandElevated == "#212630")
        #expect(palette.terminalWell == "#0c0e12")
        #expect(palette.selectionSurface == "#2a3140")
        #expect(palette.signalAttention == "#f0a500")
        #expect(palette.signalError == "#e5484d")
        #expect(palette.signalLive == "#30a46c")
    }

    @Test("Islands preset overrides respect built-in -> global plugin -> global config -> project plugin -> project config precedence")
    func islandsThemePrecedenceAcrossAllLayers() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let globalPluginsDir = root.appendingPathComponent("global-plugins", isDirectory: true)
        let globalPluginDir = globalPluginsDir.appendingPathComponent("p1", isDirectory: true)
        try FileManager.default.createDirectory(at: globalPluginDir, withIntermediateDirectories: true)
        try """
        [plugin]
        name = "Global Override"

        [[themes]]
        id = "islands-dark"
        name = "Islands Dark"
        background = "#111318"
        canvas_frame = "#010101"
        """.write(to: globalPluginDir.appendingPathComponent("plugin.toml"), atomically: true, encoding: .utf8)

        let globalConfigURL = root.appendingPathComponent("config.toml")
        try """
        [[themes]]
        id = "islands-dark"
        name = "Islands Dark"
        background = "#111318"
        canvas_frame = "#020202"
        """.write(to: globalConfigURL, atomically: true, encoding: .utf8)

        let projectRoot = root.appendingPathComponent("project", isDirectory: true)
        let projectPluginDir = projectRoot.appendingPathComponent(".hammertime/plugins/p2", isDirectory: true)
        try FileManager.default.createDirectory(at: projectPluginDir, withIntermediateDirectories: true)
        try """
        [plugin]
        name = "Project Override"

        [[themes]]
        id = "islands-dark"
        name = "Islands Dark"
        background = "#111318"
        canvas_frame = "#030303"
        """.write(to: projectPluginDir.appendingPathComponent("plugin.toml"), atomically: true, encoding: .utf8)

        try """
        theme = "islands-dark"

        [[themes]]
        id = "islands-dark"
        name = "Islands Dark"
        background = "#111318"
        canvas_frame = "#040404"
        """.write(to: projectRoot.appendingPathComponent(".hammertime.toml"), atomically: true, encoding: .utf8)

        let missingGhostty = root.appendingPathComponent("missing-ghostty")
        let config = HammertimeConfigLoader.load(
            globalURL: globalConfigURL,
            globalPluginsDirectory: globalPluginsDir,
            projectRoot: projectRoot
        )
        let resolved = try #require(config.resolvePalette(ghosttyConfigURL: missingGhostty))
        #expect(resolved.id == "islands-dark")
        #expect(resolved.canvasFrame == "#040404")
    }

    @Test("GhosttyThemeParser parses direct colors, palette entries, and theme file inheritance")
    func ghosttyParserParsesConfigAndThemeFiles() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let themesDir = root.appendingPathComponent("themes", isDirectory: true)
        try FileManager.default.createDirectory(at: themesDir, withIntermediateDirectories: true)

        let baseThemeFile = themesDir.appendingPathComponent("CustomNight")
        try """
        # Ghostty theme file
        background = #1a1b26
        foreground = #c0caf5
        selection-background = #33467c
        cursor-color = #c0caf5
        palette = 0=#15161e
        palette = 2=9ece6a
        palette = 4=#7aa2f7
        palette = 5=#bb9af7
        """.write(to: baseThemeFile, atomically: true, encoding: .utf8)

        let configURL = root.appendingPathComponent("config")
        try """
        # User ghostty config
        font-family = JetBrains Mono
        theme = CustomNight
        cursor-color = #ff9e64
        palette = 2=#a6e3a1
        """.write(to: configURL, atomically: true, encoding: .utf8)

        let palette = try #require(
            GhosttyThemeParser.loadPalette(configURL: configURL, themesDirectories: [themesDir])
        )
        #expect(palette.id == "ghostty")
        #expect(palette.appearance == .dark)
        #expect(palette.background == "#1a1b26")
        #expect(palette.foreground == "#c0caf5")
        #expect(palette.selectionBackground == "#33467c")
        #expect(palette.cursor == "#ff9e64")
        #expect(palette.ansiPalette.count == 16)
        #expect(palette.ansiPalette[0] == "#15161e")
        #expect(palette.ansiPalette[2] == "#a6e3a1")
        #expect(palette.ansiPalette[4] == "#7aa2f7")
        #expect(palette.keyword == "#bb9af7")
        #expect(palette.string == "#a6e3a1")
    }

    @Test("GhosttyThemeParser infers light appearance and returns nil when missing or colorless")
    func ghosttyParserLightAndMissingBehavior() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let missingURL = root.appendingPathComponent("does-not-exist")
        #expect(GhosttyThemeParser.loadPalette(configURL: missingURL, themesDirectories: []) == nil)

        let colorlessConfig = """
        font-size = 14
        window-padding-x = 8
        """
        #expect(GhosttyThemeParser.parse(configText: colorlessConfig, themesDirectories: []) == nil)

        let lightConfig = """
        background = #fdf6e3
        foreground = #657b83
        """
        let lightPalette = try #require(GhosttyThemeParser.parse(configText: lightConfig, themesDirectories: []))
        #expect(lightPalette.appearance == .light)
        #expect(lightPalette.background == "#fdf6e3")
        #expect(lightPalette.foreground == "#657b83")
    }

    @Test("[[themes]] parses in config.toml, .hammertime.toml, and plugin.toml with full precedence")
    func themesTableParsingAndPrecedence() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let globalPluginsDir = root.appendingPathComponent("global-plugins", isDirectory: true)
        let globalPluginDir = globalPluginsDir.appendingPathComponent("sunset", isDirectory: true)
        try FileManager.default.createDirectory(at: globalPluginDir, withIntermediateDirectories: true)

        try """
        [plugin]
        name = "Sunset Theme Pack"
        theme = "sunset-dark"

        [[themes]]
        id = "sunset-dark"
        name = "Sunset Dark"
        background = "#181018"
        foreground = "#f4e8e1"
        accent = "#ff7b54"
        keyword = "#ff5e78"

        [[themes]]
        id = "nord"
        name = "Nord"
        background = "#2a303c"
        foreground = "#d8dee9"
        """.write(to: globalPluginDir.appendingPathComponent("plugin.toml"), atomically: true, encoding: .utf8)

        let globalConfigURL = root.appendingPathComponent("config.toml")
        try """
        theme = "nord"

        [[themes]]
        id = "nord"
        name = "Nord"
        background = "#202630"
        foreground = "#eceff4"
        """.write(to: globalConfigURL, atomically: true, encoding: .utf8)

        let projectRoot = root.appendingPathComponent("project", isDirectory: true)
        let projectPluginDir = projectRoot.appendingPathComponent(".hammertime/plugins/brand", isDirectory: true)
        try FileManager.default.createDirectory(at: projectPluginDir, withIntermediateDirectories: true)

        try """
        [plugin]
        name = "Brand Theme"

        [[themes]]
        id = "brand-light"
        name = "Brand Light"
        background = "#faf8f5"
        foreground = "#222222"
        accent = "#0055ff"
        """.write(to: projectPluginDir.appendingPathComponent("plugin.toml"), atomically: true, encoding: .utf8)

        try """
        theme = "brand-light"

        [[themes]]
        id = "brand-light"
        name = "Brand Light"
        background = "#ffffff"
        foreground = "#111111"
        accent = "#0066ff"

        [[themes]]
        name = "Invalid Without Background"
        """.write(to: projectRoot.appendingPathComponent(".hammertime.toml"), atomically: true, encoding: .utf8)

        let missingGhostty = root.appendingPathComponent("no-ghostty")
        let config = HammertimeConfigLoader.load(
            globalURL: globalConfigURL,
            globalPluginsDirectory: globalPluginsDir,
            projectRoot: projectRoot
        )

        #expect(config.theme == .preset("brand-light"))
        let available = config.availableThemes(ghosttyConfigURL: missingGhostty)
        #expect(available.contains(where: { $0.id == "sunset-dark" }))
        #expect(available.contains(where: { $0.id == "brand-light" }))
        #expect(!available.contains(where: { $0.name == "Invalid Without Background" }))

        // Global config overrides global plugin which overrides built-in Nord
        let nord = try #require(config.resolvePalette(for: .preset("nord"), ghosttyConfigURL: missingGhostty))
        #expect(nord.background == "#202630")

        // Project .hammertime.toml overrides project plugin
        let brand = try #require(config.resolvePalette(for: nil, ghosttyConfigURL: missingGhostty))
        #expect(brand.id == "brand-light")
        #expect(brand.appearance == .light)
        #expect(brand.background == "#ffffff")
        #expect(brand.accent == "#0066ff")

        // Built-in modes resolve to nil palette
        #expect(config.resolvePalette(for: .system, ghosttyConfigURL: missingGhostty) == nil)
        #expect(config.resolvePalette(for: .dark, ghosttyConfigURL: missingGhostty) == nil)
        #expect(config.resolvePalette(for: .light, ghosttyConfigURL: missingGhostty) == nil)
        #expect(config.resolvePalette(for: .ghostty, ghosttyConfigURL: missingGhostty) == nil)
        #expect(config.resolvePalette(for: .preset("nonexistent"), ghosttyConfigURL: missingGhostty) == nil)
    }

    @Test("availableThemes and resolvePalette include Ghostty when config exists")
    func resolvesGhosttyThemeWhenPresent() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let ghosttyURL = root.appendingPathComponent("ghostty-config")
        try """
        background = #12161f
        foreground = #d0d7de
        """.write(to: ghosttyURL, atomically: true, encoding: .utf8)

        let config = HammertimeConfigLoader.parse(#"theme = "ghostty""#)
        #expect(config.theme == .ghostty)

        let resolved = try #require(config.resolvePalette(ghosttyConfigURL: ghosttyURL))
        #expect(resolved.id == "ghostty")
        #expect(resolved.background == "#12161f")
        #expect(resolved.foreground == "#d0d7de")

        let available = config.availableThemes(ghosttyConfigURL: ghosttyURL)
        #expect(available.contains(where: { $0.id == "ghostty" }))
    }

    @Test("GhosttyThemeParser ignores theme names attempting .. path traversal outside themesDirectories")
    func ghosttyParserRejectsPathTraversalAndEscapingSymlinks() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let themesDir = root.appendingPathComponent("themes", isDirectory: true)
        try FileManager.default.createDirectory(at: themesDir, withIntermediateDirectories: true)

        let outsideFile = root.appendingPathComponent("secret-theme")
        try """
        background = #112233
        foreground = #ddeeff
        """.write(to: outsideFile, atomically: true, encoding: .utf8)

        let escapingSymlink = themesDir.appendingPathComponent("escaped")
        try FileManager.default.createSymbolicLink(at: escapingSymlink, withDestinationURL: outsideFile)

        #expect(
            GhosttyThemeParser.parse(
                configText: "theme = ../secret-theme",
                themesDirectories: [themesDir]
            ) == nil
        )
        #expect(
            GhosttyThemeParser.parse(
                configText: "theme = escaped",
                themesDirectories: [themesDir]
            ) == nil
        )
    }

    @Test("HammertimeConfig.resolvePalette skips Ghostty config disk read for built-in and custom presets")
    func resolvePaletteSkipsGhosttyReadForNonGhosttyPresets() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let fifoURL = root.appendingPathComponent("ghostty-fifo")
        #expect(mkfifo(fifoURL.path, 0o600) == 0)

        final class ProbeState: @unchecked Sendable {
            private let lock = NSLock()
            private var finished = false
            var opened = false

            func markOpenedIfActive() {
                lock.lock()
                if !finished {
                    opened = true
                }
                lock.unlock()
            }

            func finish() {
                lock.lock()
                finished = true
                lock.unlock()
            }
        }

        let probe = ProbeState()
        let writerDone = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            let fd = open(fifoURL.path, O_WRONLY)
            if fd >= 0 {
                probe.markOpenedIfActive()
                close(fd)
            }
            writerDone.signal()
        }
        defer {
            probe.finish()
            let readFD = open(fifoURL.path, O_RDONLY | O_NONBLOCK)
            if readFD >= 0 {
                close(readFD)
            }
            _ = writerDone.wait(timeout: .now() + 2)
        }

        Thread.sleep(forTimeInterval: 0.02)

        let config = HammertimeConfigLoader.parse("""
        [[themes]]
        id = "my-custom"
        name = "My Custom"
        background = "#10141c"
        foreground = "#e6edf3"
        """)

        let builtIn = config.resolvePalette(for: .preset("nord"), ghosttyConfigURL: fifoURL)
        #expect(builtIn?.id == "nord")

        let custom = config.resolvePalette(for: .preset("my-custom"), ghosttyConfigURL: fifoURL)
        #expect(custom?.id == "my-custom")

        #expect(!probe.opened)
    }
}
