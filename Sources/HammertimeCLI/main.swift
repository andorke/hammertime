import Darwin
import Foundation
import HammertimeCore

private func printUsage() {
    let usage = """
    Usage: hammer <command> [options]

    Commands:
      event <type> [--session <uuid>] [--title <text>] [--agent-id <id>] [--parent-agent-id <id>] [--tool <name>] [--reason <text>]
      hook <claude|agy|codex> [--session <uuid>] [--socket <path>]
      install-hooks <claude|agy|codex> [--uninstall]
      open <path[:line[:col]]>
      open-stage <url-or-path> [--tab preview|diff|source|web] [--session <uuid>]
      diff <path>
      notify <title> [body]
    """
    print(usage)
}

private func resolvedExecutablePath() -> String {
    let rawArg = CommandLine.arguments.first ?? "hammer"
    if rawArg.contains("/") {
        return URL(fileURLWithPath: rawArg).standardizedFileURL.resolvingSymlinksInPath().path
    }
    if let execURL = Bundle.main.executableURL {
        return execURL.standardizedFileURL.resolvingSymlinksInPath().path
    }
    return rawArg
}

private func run() -> Int32 {
    let environment = ProcessInfo.processInfo.environment
    let args = Array(CommandLine.arguments.dropFirst())

    let command: HammertimeCLICommand
    do {
        command = try HammertimeCLIParser.parse(arguments: args, environment: environment)
    } catch {
        fputs("hammer: \(error.localizedDescription)\n", stderr)
        return 1
    }

    switch command {
    case .help:
        printUsage()
        return 0

    case .event(let event):
        guard let socketPath = HammertimeCLIParser.resolveSocketPath(for: command, environment: environment) else {
            return 0
        }
        do {
            let response = try ControlSocketClient.send(.event(event), socketPath: socketPath, timeoutSeconds: 1.0)
            if !response.ok, isatty(STDERR_FILENO) != 0 {
                fputs("hammer event: \(response.error ?? "request failed")\n", stderr)
            }
        } catch {
            if isatty(STDERR_FILENO) != 0 {
                fputs("hammer event: \(error.localizedDescription)\n", stderr)
            }
        }
        return 0

    case .hookClaude(let sessionID, _):
        guard let socketPath = HammertimeCLIParser.resolveSocketPath(for: command, environment: environment) else {
            return 0
        }
        let stdinData = FileHandle.standardInput.readDataToEndOfFile()
        guard let event = ClaudeHookMapper.mapHookPayload(stdinData, sessionID: sessionID) else {
            return 0
        }
        _ = try? ControlSocketClient.send(.event(event), socketPath: socketPath, timeoutSeconds: 1.0)
        return 0

    case .hookAgy(let sessionID, _):
        let stdinData = FileHandle.standardInput.readDataToEndOfFile()
        let response = AgyHookMapper.stdoutResponse(for: stdinData)
        if let socketPath = HammertimeCLIParser.resolveSocketPath(for: command, environment: environment),
           let event = AgyHookMapper.mapHookPayload(stdinData, sessionID: sessionID) {
            _ = try? ControlSocketClient.send(.event(event), socketPath: socketPath, timeoutSeconds: 1.0)
        }
        print(response)
        return 0

    case .hookCodex(let sessionID, _):
        guard let socketPath = HammertimeCLIParser.resolveSocketPath(for: command, environment: environment) else {
            return 0
        }
        let stdinData = FileHandle.standardInput.readDataToEndOfFile()
        guard let event = CodexHookMapper.mapHookPayload(stdinData, sessionID: sessionID) else {
            return 0
        }
        _ = try? ControlSocketClient.send(.event(event), socketPath: socketPath, timeoutSeconds: 1.0)
        return 0

    case .installHooksClaude(let uninstall):
        do {
            if uninstall {
                try ClaudeHooksInstaller.uninstall()
                print("Removed Hammertime hooks from \(ClaudeHooksInstaller.defaultSettingsURL.path)")
            } else {
                let exePath = resolvedExecutablePath()
                try ClaudeHooksInstaller.install(hammerExecutablePath: exePath)
                print("Installed Hammertime hooks in \(ClaudeHooksInstaller.defaultSettingsURL.path)")
            }
            return 0
        } catch {
            fputs("hammer: \(error.localizedDescription)\n", stderr)
            return 1
        }

    case .installHooksAgy(let uninstall):
        do {
            if uninstall {
                try AgyHooksInstaller.uninstall()
                print("Removed Hammertime hooks from \(AgyHooksInstaller.defaultHooksURL.path)")
            } else {
                let exePath = resolvedExecutablePath()
                try AgyHooksInstaller.install(hammerExecutablePath: exePath)
                print("Installed Hammertime hooks in \(AgyHooksInstaller.defaultHooksURL.path)")
            }
            return 0
        } catch {
            fputs("hammer: \(error.localizedDescription)\n", stderr)
            return 1
        }

    case .installHooksCodex(let uninstall):
        do {
            let hooksURL = CodexHooksInstaller.hooksURL(environment: environment)
            if uninstall {
                try CodexHooksInstaller.uninstall(hooksURL: hooksURL)
                print("Removed Hammertime hooks from \(hooksURL.path)")
            } else {
                let exePath = resolvedExecutablePath()
                try CodexHooksInstaller.install(hooksURL: hooksURL, hammerExecutablePath: exePath)
                print("Installed Hammertime hooks in \(hooksURL.path)")
            }
            return 0
        } catch {
            fputs("hammer: \(error.localizedDescription)\n", stderr)
            return 1
        }

    case .open(let path, let line, let column, let sessionID):
        guard let socketPath = HammertimeCLIParser.resolveSocketPath(for: command, environment: environment) else {
            fputs("hammer: Hammertime control socket is not available\n", stderr)
            return 1
        }
        do {
            let response = try ControlSocketClient.send(
                .open(path: path, line: line, column: column, sessionID: sessionID),
                socketPath: socketPath,
                timeoutSeconds: 1.0
            )
            if !response.ok {
                fputs("hammer: \(response.error ?? "request failed")\n", stderr)
                return 1
            }
            return 0
        } catch {
            fputs("hammer: \(error.localizedDescription)\n", stderr)
            return 1
        }

    case .openStage(let target, let tab, let sessionID):
        guard let socketPath = HammertimeCLIParser.resolveSocketPath(for: command, environment: environment) else {
            fputs("hammer: Hammertime control socket is not available\n", stderr)
            return 1
        }
        do {
            let response = try ControlSocketClient.send(
                .openStage(target: target, tab: tab, sessionID: sessionID),
                socketPath: socketPath,
                timeoutSeconds: 1.0
            )
            if !response.ok {
                fputs("hammer: \(response.error ?? "request failed")\n", stderr)
                return 1
            }
            return 0
        } catch {
            fputs("hammer: \(error.localizedDescription)\n", stderr)
            return 1
        }

    case .diff(let path, let sessionID):
        guard let socketPath = HammertimeCLIParser.resolveSocketPath(for: command, environment: environment) else {
            fputs("hammer: Hammertime control socket is not available\n", stderr)
            return 1
        }
        do {
            let response = try ControlSocketClient.send(
                .diff(path: path, sessionID: sessionID),
                socketPath: socketPath,
                timeoutSeconds: 1.0
            )
            if !response.ok {
                fputs("hammer: \(response.error ?? "request failed")\n", stderr)
                return 1
            }
            return 0
        } catch {
            fputs("hammer: \(error.localizedDescription)\n", stderr)
            return 1
        }

    case .notify(let sessionID, let title, let body):
        guard let socketPath = HammertimeCLIParser.resolveSocketPath(for: command, environment: environment) else {
            fputs("hammer: Hammertime control socket is not available\n", stderr)
            return 1
        }
        do {
            let response = try ControlSocketClient.send(
                .notify(sessionID: sessionID, title: title, body: body),
                socketPath: socketPath,
                timeoutSeconds: 1.0
            )
            if !response.ok {
                fputs("hammer: \(response.error ?? "request failed")\n", stderr)
                return 1
            }
            return 0
        } catch {
            fputs("hammer: \(error.localizedDescription)\n", stderr)
            return 1
        }
    }
}

exit(run())
