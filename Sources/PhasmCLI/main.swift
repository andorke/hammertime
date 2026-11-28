import Darwin
import Foundation
import PhasmCore

private func printUsage() {
    let usage = """
    Usage: phasm <command> [options]

    Commands:
      event <type> [--session <uuid>] [--title <text>] [--agent-id <id>] [--parent-agent-id <id>] [--tool <name>] [--reason <text>]
      hook <claude|agy|codex> [--session <uuid>] [--socket <path>]
      install-hooks <claude|agy|codex> [--uninstall]
      open <path[:line[:col]]>
      diff <path>
      notify <title> [body]
    """
    print(usage)
}

private func resolvedExecutablePath() -> String {
    let rawArg = CommandLine.arguments.first ?? "phasm"
    if rawArg.contains("/") {
        return URL(fileURLWithPath: rawArg).standardizedFileURL.resolvingSymlinksInPath().path
    }
    if let execURL = Bundle.main.executableURL {
        return execURL.standardizedFileURL.resolvingSymlinksInPath().path
    }
    return rawArg
}

private func resolvedSocketPath(environment: [String: String], allowDefaultFallback: Bool) -> String? {
    if let envPath = environment["PHASM_SOCKET"]?.trimmingCharacters(in: .whitespacesAndNewlines),
       !envPath.isEmpty {
        return envPath
    }
    if allowDefaultFallback {
        let fallback = ControlSocketPath.symlinkURL().path
        if FileManager.default.fileExists(atPath: fallback) {
            return fallback
        }
    }
    return nil
}

private func run() -> Int32 {
    let environment = ProcessInfo.processInfo.environment
    let args = Array(CommandLine.arguments.dropFirst())

    let command: PhasmCLICommand
    do {
        command = try PhasmCLIParser.parse(arguments: args, environment: environment)
    } catch {
        fputs("phasm: \(error.localizedDescription)\n", stderr)
        return 1
    }

    switch command {
    case .help:
        printUsage()
        return 0

    case .event(let event):
        guard let socketPath = resolvedSocketPath(environment: environment, allowDefaultFallback: false) else {
            return 0
        }
        do {
            let response = try ControlSocketClient.send(.event(event), socketPath: socketPath, timeoutSeconds: 1.0)
            if !response.ok, isatty(STDERR_FILENO) != 0 {
                fputs("phasm event: \(response.error ?? "request failed")\n", stderr)
            }
        } catch {
            if isatty(STDERR_FILENO) != 0 {
                fputs("phasm event: \(error.localizedDescription)\n", stderr)
            }
        }
        return 0

    case .hookClaude(let sessionID, let explicitSocketPath):
        guard let socketPath = explicitSocketPath ?? resolvedSocketPath(environment: environment, allowDefaultFallback: false) else {
            return 0
        }
        let stdinData = FileHandle.standardInput.readDataToEndOfFile()
        guard let event = ClaudeHookMapper.mapHookPayload(stdinData, sessionID: sessionID) else {
            return 0
        }
        _ = try? ControlSocketClient.send(.event(event), socketPath: socketPath, timeoutSeconds: 1.0)
        return 0

    case .hookAgy(let sessionID, let explicitSocketPath):
        let stdinData = FileHandle.standardInput.readDataToEndOfFile()
        let response = AgyHookMapper.stdoutResponse(for: stdinData)
        if let socketPath = explicitSocketPath ?? resolvedSocketPath(environment: environment, allowDefaultFallback: false),
           let event = AgyHookMapper.mapHookPayload(stdinData, sessionID: sessionID) {
            _ = try? ControlSocketClient.send(.event(event), socketPath: socketPath, timeoutSeconds: 1.0)
        }
        print(response)
        return 0

    case .hookCodex(let sessionID, let explicitSocketPath):
        guard let socketPath = explicitSocketPath ?? resolvedSocketPath(environment: environment, allowDefaultFallback: true) else {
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
                print("Removed Phasm hooks from \(ClaudeHooksInstaller.defaultSettingsURL.path)")
            } else {
                let exePath = resolvedExecutablePath()
                try ClaudeHooksInstaller.install(phasmExecutablePath: exePath)
                print("Installed Phasm hooks in \(ClaudeHooksInstaller.defaultSettingsURL.path)")
            }
            return 0
        } catch {
            fputs("phasm: \(error.localizedDescription)\n", stderr)
            return 1
        }

    case .installHooksAgy(let uninstall):
        do {
            if uninstall {
                try AgyHooksInstaller.uninstall()
                print("Removed Phasm hooks from \(AgyHooksInstaller.defaultHooksURL.path)")
            } else {
                let exePath = resolvedExecutablePath()
                try AgyHooksInstaller.install(phasmExecutablePath: exePath)
                print("Installed Phasm hooks in \(AgyHooksInstaller.defaultHooksURL.path)")
            }
            return 0
        } catch {
            fputs("phasm: \(error.localizedDescription)\n", stderr)
            return 1
        }

    case .installHooksCodex(let uninstall):
        do {
            let hooksURL = CodexHooksInstaller.hooksURL(environment: environment)
            if uninstall {
                try CodexHooksInstaller.uninstall(hooksURL: hooksURL)
                print("Removed Phasm hooks from \(hooksURL.path)")
            } else {
                let exePath = resolvedExecutablePath()
                try CodexHooksInstaller.install(hooksURL: hooksURL, phasmExecutablePath: exePath)
                print("Installed Phasm hooks in \(hooksURL.path)")
            }
            return 0
        } catch {
            fputs("phasm: \(error.localizedDescription)\n", stderr)
            return 1
        }

    case .open(let path, let line, let column, let sessionID):
        guard let socketPath = resolvedSocketPath(environment: environment, allowDefaultFallback: true) else {
            fputs("phasm: Phasm control socket is not available\n", stderr)
            return 1
        }
        do {
            let response = try ControlSocketClient.send(
                .open(path: path, line: line, column: column, sessionID: sessionID),
                socketPath: socketPath,
                timeoutSeconds: 1.0
            )
            if !response.ok {
                fputs("phasm: \(response.error ?? "request failed")\n", stderr)
                return 1
            }
            return 0
        } catch {
            fputs("phasm: \(error.localizedDescription)\n", stderr)
            return 1
        }

    case .diff(let path, let sessionID):
        guard let socketPath = resolvedSocketPath(environment: environment, allowDefaultFallback: true) else {
            fputs("phasm: Phasm control socket is not available\n", stderr)
            return 1
        }
        do {
            let response = try ControlSocketClient.send(
                .diff(path: path, sessionID: sessionID),
                socketPath: socketPath,
                timeoutSeconds: 1.0
            )
            if !response.ok {
                fputs("phasm: \(response.error ?? "request failed")\n", stderr)
                return 1
            }
            return 0
        } catch {
            fputs("phasm: \(error.localizedDescription)\n", stderr)
            return 1
        }

    case .notify(let sessionID, let title, let body):
        guard let socketPath = resolvedSocketPath(environment: environment, allowDefaultFallback: true) else {
            fputs("phasm: Phasm control socket is not available\n", stderr)
            return 1
        }
        do {
            let response = try ControlSocketClient.send(
                .notify(sessionID: sessionID, title: title, body: body),
                socketPath: socketPath,
                timeoutSeconds: 1.0
            )
            if !response.ok {
                fputs("phasm: \(response.error ?? "request failed")\n", stderr)
                return 1
            }
            return 0
        } catch {
            fputs("phasm: \(error.localizedDescription)\n", stderr)
            return 1
        }
    }
}

exit(run())
