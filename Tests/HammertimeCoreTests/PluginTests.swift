import Foundation
import Testing
@testable import HammertimeCore

@Suite("PluginTests")
struct PluginTests {
    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("hammertime-plugin-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("HammertimePluginLoader discovers plugin.toml manifests in sorted order and skips disabled or malformed plugins")
    func discoversPluginsInSortedOrderAndSkipsDisabledOrMalformed() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let pluginsDir = root.appendingPathComponent("plugins", isDirectory: true)
        let zetaDir = pluginsDir.appendingPathComponent("zeta", isDirectory: true)
        let alphaDir = pluginsDir.appendingPathComponent("alpha", isDirectory: true)
        let disabledDir = pluginsDir.appendingPathComponent("disabled-plugin", isDirectory: true)
        let malformedDir = pluginsDir.appendingPathComponent("malformed-plugin", isDirectory: true)

        for dir in [zetaDir, alphaDir, disabledDir, malformedDir] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        try """
        [plugin]
        name = "Zeta Tools"
        version = "1.2.0"
        description = "Zeta helper"

        theme = "dark"

        [[agents]]
        id = "aider"
        name = "Aider"
        command = "./bin/aider --no-auto-commits"
        env = { AIDER_MODEL = "gpt-4o", AIDER_THEME = "dark" }
        install_hooks = "./scripts/install-hooks.sh"
        uninstall_hooks = "./scripts/uninstall-hooks.sh"

        [[formatters]]
        name = "ZetaFmt"
        extensions = [".swift", "RS"]
        command = "./bin/zetafmt"
        args = ["--stdin"]

        [[actions]]
        id = "zeta-lint"
        name = "Zeta Lint"
        command = "./bin/lint.sh"
        args = ["--fix"]
        contexts = ["editor", "file_tree"]
        extensions = [".swift", "ts"]
        in_terminal = true
        """.write(to: zetaDir.appendingPathComponent("plugin.toml"), atomically: true, encoding: .utf8)

        try """
        [plugin]
        name = "Alpha"

        theme = "light"

        [[actions]]
        name = "Alpha Check"
        command = "echo"
        args = ["ok"]
        contexts = ["global"]
        """.write(to: alphaDir.appendingPathComponent("plugin.toml"), atomically: true, encoding: .utf8)

        try """
        [plugin]
        name = "Disabled"
        enabled = false

        [[actions]]
        name = "Should Not Load"
        command = "true"
        """.write(to: disabledDir.appendingPathComponent("plugin.toml"), atomically: true, encoding: .utf8)

        try """
        [plugin]
        name = "Broken
        not valid toml without equals
        """.write(to: malformedDir.appendingPathComponent("plugin.toml"), atomically: true, encoding: .utf8)

        let discovered = HammertimePluginLoader.discoverPlugins(in: pluginsDir)
        #expect(discovered.map(\.name) == ["Alpha", "Zeta Tools"])

        let zeta = try #require(discovered.last)
        #expect(zeta.version == "1.2.0")
        #expect(zeta.description == "Zeta helper")
        #expect(zeta.theme == .dark)
        #expect(zeta.directory == zetaDir.standardizedFileURL)

        let aider = try #require(zeta.agents.first)
        #expect(aider.id == "aider")
        #expect(aider.name == "Aider")
        #expect(aider.command == "\(zetaDir.standardizedFileURL.appendingPathComponent("bin/aider").path) --no-auto-commits")
        #expect(aider.env == ["AIDER_MODEL": "gpt-4o", "AIDER_THEME": "dark"])
        #expect(aider.installHooksCommand == zetaDir.standardizedFileURL.appendingPathComponent("scripts/install-hooks.sh").path)
        #expect(aider.uninstallHooksCommand == zetaDir.standardizedFileURL.appendingPathComponent("scripts/uninstall-hooks.sh").path)
        #expect(aider.pluginDirectory == zetaDir.standardizedFileURL)

        let formatter = try #require(zeta.formatters.first)
        #expect(formatter.command == zetaDir.standardizedFileURL.appendingPathComponent("bin/zetafmt").path)
        #expect(formatter.extensions == ["swift", "rs"])

        let action = try #require(zeta.actions.first)
        #expect(action.id == "zeta-lint")
        #expect(action.name == "Zeta Lint")
        #expect(action.command == zetaDir.standardizedFileURL.appendingPathComponent("bin/lint.sh").path)
        #expect(action.args == ["--fix"])
        #expect(action.contexts == [.editor, .fileTree])
        #expect(action.extensions == ["swift", "ts"])
        #expect(action.inTerminal == true)
        #expect(action.pluginDirectory == zetaDir.standardizedFileURL)

        #expect(action.matches(context: .editor, fileURL: URL(fileURLWithPath: "/tmp/App.swift")))
        #expect(action.matches(context: .fileTree, fileURL: URL(fileURLWithPath: "/tmp/index.TS")))
        #expect(!action.matches(context: .global, fileURL: URL(fileURLWithPath: "/tmp/App.swift")))
        #expect(!action.matches(context: .editor, fileURL: URL(fileURLWithPath: "/tmp/README.md")))
        #expect(!action.matches(context: .editor, fileURL: nil))
    }

    @Test("HammertimePluginLoader.resolveRelativeShellCommand quotes paths with spaces and single quotes")
    func quotesRelativeShellCommandsWithSpacesAndQuotes() {
        let pluginDir = URL(fileURLWithPath: "/tmp/my plugins/bob's plugin")

        let agentCmd = HammertimePluginLoader.resolveRelativeShellCommand("./bin/agent", relativeTo: pluginDir)
        #expect(agentCmd == "'/tmp/my plugins/bob'\\''s plugin/bin/agent'")

        let agentWithArgs = HammertimePluginLoader.resolveRelativeShellCommand("./bin/agent --verbose", relativeTo: pluginDir)
        #expect(agentWithArgs == "'/tmp/my plugins/bob'\\''s plugin/bin/agent' --verbose")

        let installHooks = HammertimePluginLoader.resolveRelativeShellCommand("./scripts/install.sh", relativeTo: pluginDir)
        #expect(installHooks == "'/tmp/my plugins/bob'\\''s plugin/scripts/install.sh'")

        let quoteOnlyDir = URL(fileURLWithPath: "/tmp/bob's-plugin")
        let quoteOnlyWithArgs = HammertimePluginLoader.resolveRelativeShellCommand("./bin/agent --flag", relativeTo: quoteOnlyDir)
        #expect(quoteOnlyWithArgs == "'/tmp/bob'\\''s-plugin/bin/agent' --flag")
    }

    @Test("HammertimeConfigLoader merges global plugins, global config, project plugins, and project config in precedence order")
    func mergesPluginsAndConfigsWithPrecedence() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let globalPluginsDir = root.appendingPathComponent("global-plugins", isDirectory: true)
        let globalPluginA = globalPluginsDir.appendingPathComponent("01-base", isDirectory: true)
        let projectRoot = root.appendingPathComponent("workspace", isDirectory: true)
        let projectPlugin = projectRoot.appendingPathComponent(".hammertime/plugins/01-proj", isDirectory: true)

        for dir in [globalPluginA, projectPlugin] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        try """
        theme = "dark"

        [[agents]]
        id = "custom-agent"
        name = "Custom Agent"
        command = "custom-v1"
        env = { TOKEN = "from-global-plugin" }

        [[formatters]]
        name = "SwiftFmt"
        extensions = ["swift"]
        command = "swift-format-plugin"

        [[actions]]
        id = "run-check"
        name = "Run Check"
        command = "global-check"
        """.write(to: globalPluginA.appendingPathComponent("plugin.toml"), atomically: true, encoding: .utf8)

        let globalConfigURL = root.appendingPathComponent("config.toml")
        try """
        theme = "light"

        [[agents]]
        id = "custom-agent"
        name = "Custom Agent"
        command = "custom-v2"

        [[formatters]]
        name = "SwiftFmt"
        extensions = ["swift"]
        command = "swift-format-global"
        """.write(to: globalConfigURL, atomically: true, encoding: .utf8)

        try """
        theme = "dark"

        [[actions]]
        id = "run-check"
        name = "Run Check"
        command = "project-plugin-check"

        [[actions]]
        id = "proj-only"
        name = "Project Only"
        command = "proj-cmd"
        """.write(to: projectPlugin.appendingPathComponent("plugin.toml"), atomically: true, encoding: .utf8)

        try """
        theme = "system"

        [[actions]]
        id = "run-check"
        name = "Run Check"
        command = "project-config-check"
        """.write(to: projectRoot.appendingPathComponent(".hammertime.toml"), atomically: true, encoding: .utf8)

        // Global config overrides global plugin
        let globalOnly = HammertimeConfigLoader.load(
            globalURL: globalConfigURL,
            globalPluginsDirectory: globalPluginsDir,
            projectRoot: nil
        )
        #expect(globalOnly.theme == .light)
        let globalAgent = try #require(globalOnly.agents.first(where: { $0.id == "custom-agent" }))
        #expect(globalAgent.command == "custom-v2")
        #expect(globalAgent.env["TOKEN"] == "from-global-plugin")
        let globalFmt = try #require(globalOnly.formatter(for: URL(fileURLWithPath: "/tmp/a.swift"), forSave: true))
        #expect(globalFmt.command == "swift-format-global")
        #expect(globalOnly.actions.first(where: { $0.id == "run-check" })?.command == "global-check")

        // Full chain: project config overrides project plugin which overrides global config
        let full = HammertimeConfigLoader.load(
            globalURL: globalConfigURL,
            globalPluginsDirectory: globalPluginsDir,
            projectRoot: projectRoot
        )
        #expect(full.theme == .system)
        #expect(full.actions.first(where: { $0.id == "run-check" })?.command == "project-config-check")
        #expect(full.actions.first(where: { $0.id == "proj-only" })?.command == "proj-cmd")
        #expect(full.plugins.count == 2)
    }

    @Test("HammertimeConfigLoader preserves distinct unnamed formatters sharing a command basename")
    func preservesDistinctUnnamedFormattersSharingCommandBasename() throws {
        let toml = """
        [[formatters]]
        extensions = ["js"]
        command = "prettier"
        args = ["--parser", "babel"]

        [[formatters]]
        extensions = ["ts"]
        command = "prettier"
        args = ["--parser", "typescript"]
        """

        let config = HammertimeConfigLoader.parse(toml)
        let jsFormatter = try #require(config.formatter(for: URL(fileURLWithPath: "/tmp/app.js"), forSave: true))
        let tsFormatter = try #require(config.formatter(for: URL(fileURLWithPath: "/tmp/app.ts"), forSave: true))
        #expect(jsFormatter.args == ["--parser", "babel"])
        #expect(tsFormatter.args == ["--parser", "typescript"])
        #expect(config.formatters.count == 2)
    }

    @Test("PluginActionService builds HAMMERTIME_* environment and POSIX-quoted terminal and agent commands")
    func buildsEnvironmentAndQuotedShellCommands() {
        let pluginDir = URL(fileURLWithPath: "/tmp/my plugins/helper")
        let workspaceRoot = URL(fileURLWithPath: "/tmp/work space")
        let fileURL = workspaceRoot.appendingPathComponent("src/Main's File.swift")

        let action = PluginAction(
            id: "explain",
            name: "Explain",
            command: "./run tool.sh",
            args: ["--mode", "it's fast"],
            inTerminal: true,
            pluginDirectory: pluginDir
        )

        let context = PluginActionContextData(
            workspaceRoot: workspaceRoot,
            fileURL: fileURL,
            line: 42,
            selection: "let x = 'hi'",
            socketPath: "/tmp/hammertime.sock"
        )

        let env = PluginActionService.buildEnvironment(
            for: action,
            context: context,
            baseEnvironment: ["EXISTING": "1"]
        )
        #expect(env["EXISTING"] == "1")
        #expect(env["HAMMERTIME_FILE"] == fileURL.standardizedFileURL.path)
        #expect(env["HAMMERTIME_LINE"] == "42")
        #expect(env["HAMMERTIME_SELECTION"] == "let x = 'hi'")
        #expect(env["HAMMERTIME_WORKSPACE"] == workspaceRoot.standardizedFileURL.path)
        #expect(env["HAMMERTIME_SOCKET"] == "/tmp/hammertime.sock")
        #expect(env["HAMMERTIME_PLUGIN_DIR"] == pluginDir.standardizedFileURL.path)

        let terminalCmd = PluginActionService.terminalCommand(for: action, context: context)
        #expect(terminalCmd.contains("HAMMERTIME_FILE='/tmp/work space/src/Main'\\''s File.swift'"))
        #expect(terminalCmd.contains("HAMMERTIME_LINE=42"))
        #expect(terminalCmd.contains("HAMMERTIME_SELECTION='let x = '\\''hi'\\'''"))
        #expect(terminalCmd.contains("HAMMERTIME_PLUGIN_DIR='/tmp/my plugins/helper'"))
        #expect(terminalCmd.contains("'/tmp/my plugins/helper/run tool.sh'"))
        #expect(terminalCmd.contains("'it'\\''s fast'"))

        let agent = AgentPreset(
            id: "custom",
            name: "Custom",
            command: "custom-cli --flag",
            env: ["API_KEY": "a'b c", "PLAIN": "ok"],
            pluginDirectory: pluginDir
        )
        let agentCmd = PluginActionService.agentLaunchCommand(for: agent)
        #expect(agentCmd == "API_KEY='a'\\''b c' HAMMERTIME_PLUGIN_DIR='/tmp/my plugins/helper' PLAIN=ok custom-cli --flag")

        let plainAgent = AgentPreset(id: "claude", name: "Claude", command: "claude")
        #expect(PluginActionService.agentLaunchCommand(for: plainAgent) == "claude")
    }

    @Test("PluginActionService runs plugin-relative background actions with HAMMERTIME_* env, errors, and timeout")
    func runsBackgroundActionsWithEnvErrorsAndTimeout() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let pluginDir = root.appendingPathComponent("plugin", isDirectory: true)
        let workspaceDir = root.appendingPathComponent("workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: pluginDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: workspaceDir, withIntermediateDirectories: true)

        let scriptURL = pluginDir.appendingPathComponent("echo-env.sh")
        try """
        #!/bin/sh
        printf "%s|%s|%s|%s|%s|%s|%s" "$HAMMERTIME_FILE" "$HAMMERTIME_LINE" "$HAMMERTIME_SELECTION" "$HAMMERTIME_WORKSPACE" "$HAMMERTIME_SOCKET" "$HAMMERTIME_PLUGIN_DIR" "$1"
        """.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        let fileURL = workspaceDir.appendingPathComponent("hello.swift")
        let action = PluginAction(
            id: "echo-env",
            name: "Echo Env",
            command: "./echo-env.sh",
            args: ["arg1"],
            pluginDirectory: pluginDir
        )
        let context = PluginActionContextData(
            workspaceRoot: workspaceDir,
            fileURL: fileURL,
            line: 7,
            selection: "foo",
            socketPath: "/tmp/s.sock"
        )

        let result = try await PluginActionService.runBackground(action: action, context: context)
        #expect(result.exitCode == 0)
        #expect(result.stdout == "\(fileURL.standardizedFileURL.path)|7|foo|\(workspaceDir.standardizedFileURL.path)|/tmp/s.sock|\(pluginDir.standardizedFileURL.path)|arg1")

        // Non-zero exit reports error
        let failScriptURL = pluginDir.appendingPathComponent("fail.sh")
        try """
        #!/bin/sh
        echo "boom" >&2
        exit 3
        """.write(to: failScriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: failScriptURL.path)

        let failAction = PluginAction(
            id: "fail",
            name: "Fail",
            command: "./fail.sh",
            pluginDirectory: pluginDir
        )
        do {
            _ = try await PluginActionService.runBackground(action: failAction, context: context)
            Issue.record("Expected nonZeroExit error")
        } catch let error as PluginActionError {
            #expect(error == .nonZeroExit(code: 3, stderr: "boom\n"))
        }

        // Timeout reports timedOut
        let slowScriptURL = pluginDir.appendingPathComponent("slow.sh")
        try """
        #!/bin/sh
        sleep 5
        """.write(to: slowScriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: slowScriptURL.path)

        let slowAction = PluginAction(
            id: "slow",
            name: "Slow",
            command: "./slow.sh",
            pluginDirectory: pluginDir
        )
        do {
            _ = try await PluginActionService.runBackground(
                action: slowAction,
                context: context,
                timeoutSeconds: 0.2
            )
            Issue.record("Expected timedOut error")
        } catch let error as PluginActionError {
            #expect(error == .timedOut(seconds: 0.2))
        }
    }

    @Test("PluginActionService reliably captures stdout from short-lived echo actions")
    func capturesStdoutFromShortLivedEchoActions() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let action = PluginAction(
            id: "fast-echo",
            name: "Fast Echo",
            command: "/bin/echo",
            args: ["hello"]
        )
        let context = PluginActionContextData(workspaceRoot: root)

        for _ in 0..<25 {
            let result = try await PluginActionService.runBackground(action: action, context: context)
            #expect(result.exitCode == 0)
            #expect(!result.stdout.isEmpty)
            #expect(result.stdout == "hello\n")
        }
    }

    @Test("PluginActionService omits unsafe agent.env keys from agentLaunchCommand")
    func omitsUnsafeAgentEnvKeysFromAgentLaunchCommand() {
        let agent = AgentPreset(
            id: "custom",
            name: "Custom",
            command: "my-agent",
            env: [
                "SAFE_KEY_1": "ok",
                "_PRIVATE": "yes",
                "1INVALID": "bad",
                "FOO;rm -rf /": "bad",
                "A B": "bad",
                "": "bad",
                "BAD-DASH": "bad",
                "$(id)": "bad",
            ]
        )

        let cmd = PluginActionService.agentLaunchCommand(for: agent)
        #expect(cmd == "SAFE_KEY_1=ok _PRIVATE=yes my-agent")

        let onlyUnsafe = AgentPreset(
            id: "unsafe",
            name: "Unsafe",
            command: "my-agent",
            env: ["FOO;echo pwn": "1", "9NOPE": "2"]
        )
        #expect(PluginActionService.agentLaunchCommand(for: onlyUnsafe) == "my-agent")
    }

    @Test("PluginActionService terminates child process promptly when background task is cancelled")
    func terminatesChildProcessPromptlyWhenTaskIsCancelled() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let action = PluginAction(
            id: "sleep-cancel",
            name: "Sleep Cancel",
            command: "/bin/sleep",
            args: ["10"]
        )
        let context = PluginActionContextData(workspaceRoot: root)

        let task = Task {
            try await PluginActionService.runBackground(
                action: action,
                context: context,
                timeoutSeconds: 10
            )
        }

        try await Task.sleep(for: .milliseconds(150))
        let cancelStart = Date()
        task.cancel()

        var caughtCancellation = false
        do {
            _ = try await task.value
            Issue.record("Expected cancellation error")
        } catch is CancellationError {
            caughtCancellation = true
        } catch {
            Issue.record("Expected CancellationError, got \(error)")
        }

        let elapsedSinceCancel = Date().timeIntervalSince(cancelStart)
        #expect(caughtCancellation)
        #expect(elapsedSinceCancel < 3.0)
    }

    @Test("Later config layer overrides plugin formatter by explicit name without duplicating")
    func laterLayerOverridesPluginFormatterByExplicitNameWithoutDuplicating() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let globalPluginsDir = root.appendingPathComponent("global-plugins", isDirectory: true)
        let globalPlugin = globalPluginsDir.appendingPathComponent("01-base", isDirectory: true)
        let projectRoot = root.appendingPathComponent("workspace", isDirectory: true)
        let projectPlugin = projectRoot.appendingPathComponent(".hammertime/plugins/01-proj", isDirectory: true)

        for dir in [globalPlugin, projectPlugin] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        try """
        [[formatters]]
        id = "swift-fmt-id"
        name = "SwiftFmt"
        extensions = ["swift"]
        command = "swift-format-v1"
        """.write(to: globalPlugin.appendingPathComponent("plugin.toml"), atomically: true, encoding: .utf8)

        try """
        [[formatters]]
        name = "SwiftFmt"
        extensions = ["swift"]
        command = "swift-format-v2"
        """.write(to: projectPlugin.appendingPathComponent("plugin.toml"), atomically: true, encoding: .utf8)

        let config = HammertimeConfigLoader.load(
            globalURL: nil,
            globalPluginsDirectory: globalPluginsDir,
            projectRoot: projectRoot
        )

        #expect(config.formatters.count == 1)
        let fmt = try #require(config.formatters.first)
        #expect(fmt.id == "swift-fmt-id")
        #expect(fmt.name == "SwiftFmt")
        #expect(fmt.command == "swift-format-v2")
    }
}
