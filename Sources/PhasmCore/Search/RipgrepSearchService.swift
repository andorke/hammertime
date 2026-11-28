import Foundation

public struct ProjectSearchMatch: Sendable, Equatable {
    public let url: URL
    public let relativePath: String
    public let line: Int
    public let column: Int
    public let lineText: String

    public init(
        url: URL,
        relativePath: String,
        line: Int,
        column: Int,
        lineText: String
    ) {
        self.url = url.standardizedFileURL
        self.relativePath = relativePath
        self.line = line
        self.column = column
        self.lineText = lineText
    }
}

public enum RipgrepSearchError: Error, LocalizedError, Sendable, Equatable {
    case ripgrepNotFound
    case executionFailed(exitCode: Int32, stderr: String)

    public var errorDescription: String? {
        switch self {
        case .ripgrepNotFound:
            return "ripgrep (rg) was not found in PATH or standard installation directories."
        case .executionFailed(let exitCode, let stderr):
            let trimmed = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return "ripgrep failed with exit code \(exitCode)"
            }
            return trimmed
        }
    }
}

public enum RipgrepJSONParser {
    private struct Event: Decodable {
        let type: String
        let data: MatchData?
    }

    private struct MatchData: Decodable {
        let path: TextField?
        let lines: TextField?
        let line_number: Int?
        let submatches: [Submatch]?
    }

    private struct TextField: Decodable {
        let text: String?
    }

    private struct Submatch: Decodable {
        let start: Int?
    }

    public static func parse(output: String, rootURL: URL) -> [ProjectSearchMatch] {
        guard !output.isEmpty else { return [] }

        let standardizedRoot = rootURL.standardizedFileURL
        let resolvedRootPath = standardizedRoot.resolvingSymlinksInPath().path
        let rootPrefix = resolvedRootPath.hasSuffix("/") ? resolvedRootPath : resolvedRootPath + "/"
        let decoder = JSONDecoder()

        var matches: [ProjectSearchMatch] = []
        for rawLine in output.split(whereSeparator: \.isNewline) {
            guard !rawLine.isEmpty,
                  let data = rawLine.data(using: .utf8),
                  let event = try? decoder.decode(Event.self, from: data),
                  event.type == "match",
                  let matchData = event.data,
                  let rawPath = matchData.path?.text,
                  !rawPath.isEmpty,
                  let lineNumber = matchData.line_number,
                  lineNumber > 0,
                  let rawLineText = matchData.lines?.text
            else {
                continue
            }

            let (url, relativePath) = resolvePath(
                rawPath,
                standardizedRoot: standardizedRoot,
                rootPrefix: rootPrefix
            )
            let column = max(1, (matchData.submatches?.first?.start ?? 0) + 1)
            let lineText = trimTrailingNewlines(rawLineText)

            matches.append(
                ProjectSearchMatch(
                    url: url,
                    relativePath: relativePath,
                    line: lineNumber,
                    column: column,
                    lineText: lineText
                )
            )
        }
        return matches
    }

    private static func resolvePath(
        _ rawPath: String,
        standardizedRoot: URL,
        rootPrefix: String
    ) -> (URL, String) {
        if rawPath.hasPrefix("/") {
            let fileURL = URL(fileURLWithPath: rawPath).standardizedFileURL
            let resolvedPath = fileURL.resolvingSymlinksInPath().path
            if resolvedPath.hasPrefix(rootPrefix) {
                return (fileURL, String(resolvedPath.dropFirst(rootPrefix.count)))
            }
            return (fileURL, rawPath)
        }

        let cleanRelative = rawPath.hasPrefix("./") ? String(rawPath.dropFirst(2)) : rawPath
        let fileURL = standardizedRoot.appendingPathComponent(cleanRelative).standardizedFileURL
        return (fileURL, cleanRelative)
    }

    private static func trimTrailingNewlines(_ text: String) -> String {
        var result = text
        while result.last?.isNewline == true {
            result.removeLast()
        }
        return result
    }
}

public actor RipgrepSearchService {
    public static let candidateExecutablePaths = [
        "/opt/homebrew/bin/rg",
        "/usr/local/bin/rg",
        "/usr/bin/rg",
        (NSHomeDirectory() as NSString).appendingPathComponent(".cargo/bin/rg"),
        "/nix/var/nix/profiles/default/bin/rg",
    ]

    private let customExecutableURL: URL?
    private var cachedExecutableURL: URL?
    private var hasResolvedExecutable = false
    private var activeProcess: Process?
    private var activeSearchID: UUID?

    public init(executableURL: URL? = nil) {
        self.customExecutableURL = executableURL
    }

    public static func findRipgrepExecutable(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        isExecutableFile: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) },
        loginShellPathProvider: (() -> String?)? = nil
    ) -> URL? {
        var checkedPaths = Set<String>()

        func firstExecutable(inDirectories directories: [String]) -> URL? {
            for rawDirectory in directories where !rawDirectory.isEmpty {
                let expandedDirectory = (rawDirectory as NSString).expandingTildeInPath
                let candidatePath = URL(fileURLWithPath: expandedDirectory, isDirectory: true)
                    .standardizedFileURL
                    .appendingPathComponent("rg", isDirectory: false)
                    .path
                guard checkedPaths.insert(candidatePath).inserted else { continue }
                if isExecutableFile(candidatePath) {
                    return URL(fileURLWithPath: candidatePath)
                }
            }
            return nil
        }

        func firstExecutable(inPathList pathList: String?) -> URL? {
            guard let pathList, !pathList.isEmpty else { return nil }
            let directories = pathList
                .split(separator: ":", omittingEmptySubsequences: true)
                .map(String.init)
            return firstExecutable(inDirectories: directories)
        }

        if let match = firstExecutable(inPathList: environment["PATH"]) {
            return match
        }

        if let match = firstExecutable(inDirectories: fallbackDirectories(for: environment)) {
            return match
        }

        let shellPath = loginShellPathProvider.map { $0() } ?? defaultLoginShellPath(environment: environment)
        return firstExecutable(inPathList: shellPath)
    }

    private static func fallbackDirectories(for environment: [String: String]) -> [String] {
        let home = environment["HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory()
        return [
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/usr/bin",
            (home as NSString).appendingPathComponent(".cargo/bin"),
            "/nix/var/nix/profiles/default/bin",
        ]
    }

    private static func defaultLoginShellPath(environment: [String: String]) -> String? {
        let configuredShell = environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 }
        let shellPath: String
        if let configuredShell, FileManager.default.isExecutableFile(atPath: configuredShell) {
            shellPath = configuredShell
        } else {
            shellPath = "/bin/zsh"
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: shellPath)
        process.arguments = ["-lc", "printf %s \"$PATH\""]
        process.environment = environment

        let stdoutPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice

        final class DataBox: @unchecked Sendable {
            var data = Data()
        }

        let dataBox = DataBox()
        let readDone = DispatchSemaphore(value: 0)
        let terminated = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in
            terminated.signal()
        }

        do {
            try process.run()
        } catch {
            return nil
        }

        DispatchQueue.global(qos: .utility).async {
            dataBox.data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            readDone.signal()
        }

        if terminated.wait(timeout: .now() + 2.0) == .timedOut {
            if process.isRunning {
                process.terminate()
            }
            return nil
        }

        _ = readDone.wait(timeout: .now() + 0.5)
        guard process.terminationStatus == 0 else {
            return nil
        }

        let output = String(data: dataBox.data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (output?.isEmpty == false) ? output : nil
    }

    private func resolveExecutableURL() -> URL? {
        if let customExecutableURL {
            return customExecutableURL
        }
        if !hasResolvedExecutable {
            cachedExecutableURL = Self.findRipgrepExecutable()
            hasResolvedExecutable = true
        }
        return cachedExecutableURL
    }

    public func search(
        query: String,
        in rootURL: URL,
        ignoredDirectories: [String] = [".DS_Store", ".build", ".git", ".swiftpm", "node_modules"],
        maxResults: Int = 500
    ) async throws -> [ProjectSearchMatch] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, maxResults > 0 else {
            cancelActiveSearch()
            return []
        }

        guard let executableURL = resolveExecutableURL() else {
            throw RipgrepSearchError.ripgrepNotFound
        }

        cancelActiveSearch()
        let searchID = UUID()
        activeSearchID = searchID

        var arguments = [
            "--json",
            "--line-number",
            "--column",
            "--smart-case",
            "--max-count", "200",
            "--max-filesize", "1M",
        ]
        for dir in ignoredDirectories where !dir.isEmpty {
            arguments.append("--glob")
            arguments.append("!\(dir)/**")
        }
        arguments.append("--")
        arguments.append(trimmed)
        arguments.append(".")

        let process = Process()
        process.executableURL = executableURL
        process.arguments = arguments
        process.currentDirectoryURL = rootURL.standardizedFileURL
        activeProcess = process

        let box = ProcessBox(process: process)

        let output = try await withTaskCancellationHandler {
            try await runProcess(process)
        } onCancel: {
            box.terminate()
        }

        if activeSearchID == searchID {
            activeProcess = nil
        }

        try Task.checkCancellation()
        guard activeSearchID == searchID else {
            throw CancellationError()
        }

        if output.exitCode == 1 {
            return []
        }
        guard output.exitCode == 0 else {
            throw RipgrepSearchError.executionFailed(
                exitCode: output.exitCode,
                stderr: output.stderr
            )
        }

        let parsed = RipgrepJSONParser.parse(output: output.stdout, rootURL: rootURL)
        if parsed.count > maxResults {
            return Array(parsed.prefix(maxResults))
        }
        return parsed
    }

    public func cancelActiveSearch() {
        activeSearchID = nil
        if let process = activeProcess, process.isRunning {
            process.terminate()
        }
        activeProcess = nil
    }

    private final class ProcessBox: @unchecked Sendable {
        let process: Process
        init(process: Process) {
            self.process = process
        }
        func terminate() {
            if process.isRunning {
                process.terminate()
            }
        }
    }

    private struct CommandOutput: Sendable {
        let stdout: String
        let stderr: String
        let exitCode: Int32
    }

    private func runProcess(_ process: Process) async throws -> CommandOutput {
        try await withCheckedThrowingContinuation { continuation in
            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe
            process.standardInput = FileHandle.nullDevice

            final class DataBox: @unchecked Sendable {
                var stdout = Data()
                var stderr = Data()
            }

            let dataBox = DataBox()
            let ioGroup = DispatchGroup()

            ioGroup.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                dataBox.stdout = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                ioGroup.leave()
            }

            ioGroup.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                dataBox.stderr = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                ioGroup.leave()
            }

            process.terminationHandler = { finished in
                ioGroup.wait()
                let stdout = String(data: dataBox.stdout, encoding: .utf8) ?? ""
                let stderr = String(data: dataBox.stderr, encoding: .utf8) ?? ""
                continuation.resume(
                    returning: CommandOutput(
                        stdout: stdout,
                        stderr: stderr,
                        exitCode: finished.terminationStatus
                    )
                )
            }

            do {
                try process.run()
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }
}
