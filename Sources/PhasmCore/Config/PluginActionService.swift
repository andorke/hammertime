import Foundation

public struct PluginActionContextData: Sendable, Equatable {
    public var workspaceRoot: URL?
    public var fileURL: URL?
    public var line: Int?
    public var selection: String?
    public var socketPath: String?

    public init(
        workspaceRoot: URL? = nil,
        fileURL: URL? = nil,
        line: Int? = nil,
        selection: String? = nil,
        socketPath: String? = nil
    ) {
        self.workspaceRoot = workspaceRoot?.standardizedFileURL
        self.fileURL = fileURL?.standardizedFileURL
        self.line = line
        self.selection = selection
        self.socketPath = socketPath
    }
}

public struct PluginActionResult: Sendable, Equatable {
    public var exitCode: Int32
    public var stdout: String
    public var stderr: String

    public init(exitCode: Int32, stdout: String, stderr: String) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }
}

public enum PluginActionError: Error, LocalizedError, Sendable, Equatable {
    case executableNotFound(command: String)
    case nonZeroExit(code: Int32, stderr: String)
    case timedOut(seconds: TimeInterval)
    case launchFailed(String)

    public var errorDescription: String? {
        switch self {
        case .executableNotFound(let command):
            return "Action executable \"\(command)\" was not found."
        case .nonZeroExit(let code, let stderr):
            let trimmed = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return "Action exited with code \(code)."
            }
            return trimmed
        case .timedOut(let seconds):
            let formatted = seconds.rounded() == seconds ? "\(Int(seconds))" : String(format: "%.1f", seconds)
            return "Action timed out after \(formatted)s."
        case .launchFailed(let message):
            return "Failed to launch action: \(message)"
        }
    }
}

public enum PluginActionService {
    public static let defaultTimeoutSeconds: TimeInterval = 30

    private static let safeShellScalars = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789/._-:"
    )

    public static func shellQuote(_ value: String) -> String {
        guard !value.isEmpty else { return "''" }
        let isSafe = value.unicodeScalars.allSatisfy { safeShellScalars.contains($0) }
        if isSafe {
            return value
        }
        return "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    public static func injectedVariables(
        for action: PluginAction,
        context: PluginActionContextData
    ) -> [String: String] {
        var vars: [String: String] = [:]
        if let fileURL = context.fileURL {
            vars["PHASM_FILE"] = fileURL.standardizedFileURL.path
        }
        if let line = context.line, line > 0 {
            vars["PHASM_LINE"] = String(line)
        }
        if let selection = context.selection {
            vars["PHASM_SELECTION"] = selection
        }
        if let workspaceRoot = context.workspaceRoot {
            vars["PHASM_WORKSPACE"] = workspaceRoot.standardizedFileURL.path
        }
        if let socketPath = context.socketPath?.trimmingCharacters(in: .whitespacesAndNewlines),
           !socketPath.isEmpty {
            vars["PHASM_SOCKET"] = socketPath
        }
        if let pluginDirectory = action.pluginDirectory {
            vars["PHASM_PLUGIN_DIR"] = pluginDirectory.standardizedFileURL.path
        }
        return vars
    }

    public static func buildEnvironment(
        for action: PluginAction,
        context: PluginActionContextData,
        baseEnvironment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String: String] {
        var env = baseEnvironment
        for (key, value) in injectedVariables(for: action, context: context) {
            env[key] = value
        }
        return env
    }

    public static func resolveExecutable(
        for action: PluginAction,
        workspaceRoot: URL?,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL? {
        let resolvedCommand: String
        if let pluginDirectory = action.pluginDirectory {
            resolvedCommand = PhasmPluginLoader.resolveRelativeExecutablePath(
                action.command,
                relativeTo: pluginDirectory
            )
        } else {
            resolvedCommand = action.command
        }

        let baseDir = workspaceRoot
            ?? action.pluginDirectory
            ?? FileManager.default.homeDirectoryForCurrentUser

        return CLIFormatterService.resolveExecutable(
            command: resolvedCommand,
            workspaceRoot: baseDir,
            environment: environment
        )
    }

    public static func terminalCommand(
        for action: PluginAction,
        context: PluginActionContextData
    ) -> String {
        let resolvedCommand: String
        if let pluginDirectory = action.pluginDirectory {
            resolvedCommand = PhasmPluginLoader.resolveRelativeExecutablePath(
                action.command,
                relativeTo: pluginDirectory
            )
        } else {
            resolvedCommand = action.command
        }

        let vars = injectedVariables(for: action, context: context)
        var parts: [String] = vars.keys.sorted().map { key in
            "\(key)=\(shellQuote(vars[key] ?? ""))"
        }
        parts.append(shellQuote(resolvedCommand))
        for arg in action.args {
            parts.append(shellQuote(arg))
        }
        return parts.joined(separator: " ")
    }

    public static func agentLaunchCommand(for agent: AgentPreset) -> String {
        var env = agent.env
        if let pluginDir = agent.pluginDirectory, env["PHASM_PLUGIN_DIR"] == nil {
            env["PHASM_PLUGIN_DIR"] = pluginDir.standardizedFileURL.path
        }
        guard !env.isEmpty else {
            return agent.command
        }
        let prefix = env.keys.sorted().map { key in
            "\(key)=\(shellQuote(env[key] ?? ""))"
        }.joined(separator: " ")
        return "\(prefix) \(agent.command)"
    }

    public static func runBackground(
        action: PluginAction,
        context: PluginActionContextData,
        timeoutSeconds: TimeInterval = defaultTimeoutSeconds,
        baseEnvironment: [String: String] = ProcessInfo.processInfo.environment
    ) async throws -> PluginActionResult {
        guard let executableURL = resolveExecutable(
            for: action,
            workspaceRoot: context.workspaceRoot,
            environment: baseEnvironment
        ) else {
            throw PluginActionError.executableNotFound(command: action.command)
        }

        let env = buildEnvironment(for: action, context: context, baseEnvironment: baseEnvironment)
        let workingDir = context.workspaceRoot ?? action.pluginDirectory

        return try await runProcess(
            executableURL: executableURL,
            arguments: action.args,
            currentDirectoryURL: workingDir,
            environment: env,
            timeoutSeconds: timeoutSeconds
        )
    }

    public static func runHookCommand(
        _ command: String,
        agent: AgentPreset,
        workspaceRoot: URL?,
        socketPath: String?,
        cliPath: String?,
        timeoutSeconds: TimeInterval = defaultTimeoutSeconds,
        baseEnvironment: [String: String] = ProcessInfo.processInfo.environment
    ) async throws -> PluginActionResult {
        var env = baseEnvironment
        for (key, value) in agent.env {
            env[key] = value
        }
        if let pluginDir = agent.pluginDirectory {
            env["PHASM_PLUGIN_DIR"] = pluginDir.standardizedFileURL.path
        }
        if let workspaceRoot {
            env["PHASM_WORKSPACE"] = workspaceRoot.standardizedFileURL.path
        }
        if let socketPath, !socketPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            env["PHASM_SOCKET"] = socketPath
        }
        if let cliPath, !cliPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            env["PHASM_CLI"] = cliPath
        }

        let workingDir = agent.pluginDirectory ?? workspaceRoot
        return try await runProcess(
            executableURL: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", command],
            currentDirectoryURL: workingDir,
            environment: env,
            timeoutSeconds: timeoutSeconds
        )
    }

    private final class ProcessState: @unchecked Sendable {
        private let lock = NSLock()
        private var finished = false
        private var timeoutWorkItem: DispatchWorkItem?
        let process: Process

        init(process: Process) {
            self.process = process
        }

        func setTimeoutWorkItem(_ workItem: DispatchWorkItem) {
            lock.lock()
            defer { lock.unlock() }
            if finished {
                workItem.cancel()
            } else {
                timeoutWorkItem = workItem
            }
        }

        func markFinished() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard !finished else { return false }
            finished = true
            timeoutWorkItem?.cancel()
            timeoutWorkItem = nil
            return true
        }
    }

    private final class DataBox: @unchecked Sendable {
        var data = Data()
    }

    private static func runProcess(
        executableURL: URL,
        arguments: [String],
        currentDirectoryURL: URL?,
        environment: [String: String],
        timeoutSeconds: TimeInterval
    ) async throws -> PluginActionResult {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = executableURL
                process.arguments = arguments
                if let currentDirectoryURL {
                    process.currentDirectoryURL = currentDirectoryURL
                }
                process.environment = environment

                let stdoutPipe = Pipe()
                let stderrPipe = Pipe()
                process.standardOutput = stdoutPipe
                process.standardError = stderrPipe
                process.standardInput = FileHandle.nullDevice

                let state = ProcessState(process: process)
                let stdoutBox = DataBox()
                let stderrBox = DataBox()
                let readGroup = DispatchGroup()

                process.terminationHandler = { terminatedProcess in
                    readGroup.notify(queue: DispatchQueue.global(qos: .userInitiated)) {
                        guard state.markFinished() else { return }
                        let stdout = String(data: stdoutBox.data, encoding: .utf8) ?? ""
                        let stderr = String(data: stderrBox.data, encoding: .utf8) ?? ""
                        if terminatedProcess.terminationStatus == 0 {
                            continuation.resume(returning: PluginActionResult(
                                exitCode: 0,
                                stdout: stdout,
                                stderr: stderr
                            ))
                        } else {
                            continuation.resume(throwing: PluginActionError.nonZeroExit(
                                code: terminatedProcess.terminationStatus,
                                stderr: stderr
                            ))
                        }
                    }
                }

                readGroup.enter()
                readGroup.enter()

                do {
                    try process.run()
                } catch {
                    readGroup.leave()
                    readGroup.leave()
                    if state.markFinished() {
                        continuation.resume(throwing: PluginActionError.launchFailed(error.localizedDescription))
                    }
                    return
                }

                DispatchQueue.global(qos: .utility).async {
                    stdoutBox.data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                    readGroup.leave()
                }

                DispatchQueue.global(qos: .utility).async {
                    stderrBox.data = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                    readGroup.leave()
                }

                if timeoutSeconds > 0 {
                    let workItem = DispatchWorkItem {
                        guard state.markFinished() else { return }
                        if process.isRunning {
                            process.terminate()
                        }
                        continuation.resume(throwing: PluginActionError.timedOut(seconds: timeoutSeconds))
                    }
                    state.setTimeoutWorkItem(workItem)
                    DispatchQueue.global(qos: .utility).asyncAfter(
                        deadline: .now() + timeoutSeconds,
                        execute: workItem
                    )
                }
            }
        }
    }
}
