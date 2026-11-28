import Foundation

public enum GitServiceError: Error, LocalizedError, Sendable, Equatable {
    case commandFailed(arguments: [String], exitCode: Int32, stderr: String)
    case invalidOutput(String)
    case emptyCommitMessage

    public var errorDescription: String? {
        switch self {
        case .commandFailed(let arguments, let exitCode, let stderr):
            let trimmed = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return "git \(arguments.joined(separator: " ")) failed with exit code \(exitCode)"
            }
            return trimmed
        case .invalidOutput(let message):
            return message
        case .emptyCommitMessage:
            return "Commit message cannot be empty."
        }
    }
}

public actor GitService {
    public let gitExecutableURL: URL

    public init(gitExecutableURL: URL = URL(fileURLWithPath: "/usr/bin/git")) {
        self.gitExecutableURL = gitExecutableURL
    }

    public func status(in repoURL: URL) async throws -> GitRepositoryStatus {
        let result = try await runGit(["status", "--porcelain=v2", "--branch", "-uall"], in: repoURL)
        return GitStatusParser.parse(result.stdout)
    }

    public func diff(
        in repoURL: URL,
        path: String? = nil,
        staged: Bool = false
    ) async throws -> String {
        var args = ["diff", "--no-color"]
        if staged {
            args.append("--cached")
        }
        if let path {
            args.append("--")
            args.append(path)
        }
        let result = try await runGit(args, in: repoURL)
        return result.stdout
    }

    public func untrackedDiff(in repoURL: URL, path: String) async throws -> String {
        let result = try await runGit(
            ["diff", "--no-index", "--no-color", "--", "/dev/null", path],
            in: repoURL,
            acceptedExitCodes: [0, 1]
        )
        return result.stdout
    }

    public func diffAgainstHead(in repoURL: URL, path: String) async -> String? {
        guard let result = try? await runGit(["diff", "--no-color", "HEAD", "--", path], in: repoURL) else {
            return nil
        }
        return result.stdout.isEmpty ? nil : result.stdout
    }

    public func stage(in repoURL: URL, path: String) async throws {
        _ = try await runGit(["add", "--", path], in: repoURL)
    }

    public func unstage(in repoURL: URL, path: String) async throws {
        let headExists = (try? await runGit(["rev-parse", "--verify", "HEAD"], in: repoURL)) != nil
        if headExists {
            _ = try await runGit(["restore", "--staged", "--", path], in: repoURL)
        } else {
            _ = try await runGit(["rm", "--cached", "-q", "--", path], in: repoURL)
        }
    }

    public func restore(in repoURL: URL, path: String) async throws {
        _ = try await runGit(["restore", "--worktree", "--", path], in: repoURL)
    }

    public func applyPatch(
        in repoURL: URL,
        patch: String,
        cached: Bool = false,
        reverse: Bool = false
    ) async throws {
        var args = ["apply"]
        if cached {
            args.append("--cached")
        }
        if reverse {
            args.append("--reverse")
        }
        args.append("-")
        _ = try await runGit(args, in: repoURL, stdinData: Data(patch.utf8))
    }

    public func commit(in repoURL: URL, message: String) async throws {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw GitServiceError.emptyCommitMessage
        }
        _ = try await runGit(["commit", "-m", trimmed], in: repoURL)
    }

    public func branches(in repoURL: URL) async throws -> [String] {
        let result = try await runGit(["branch", "--format=%(refname:short)"], in: repoURL)
        return result.stdout
            .split(whereSeparator: \.isNewline)
            .map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    public func switchBranch(in repoURL: URL, name: String) async throws {
        _ = try await runGit(["switch", name], in: repoURL)
    }

    private struct CommandOutput: Sendable {
        let stdout: String
        let stderr: String
        let exitCode: Int32
    }

    private func runGit(
        _ arguments: [String],
        in repoURL: URL,
        stdinData: Data? = nil,
        acceptedExitCodes: Set<Int32> = [0]
    ) async throws -> CommandOutput {
        let executableURL = gitExecutableURL
        let workingDir = repoURL.standardizedFileURL

        let output: CommandOutput = try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = executableURL
            process.arguments = arguments
            process.currentDirectoryURL = workingDir

            var env = ProcessInfo.processInfo.environment
            env["GIT_TERMINAL_PROMPT"] = "0"
            env["LC_ALL"] = "C"
            process.environment = env

            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe

            let stdinPipe = Pipe()
            process.standardInput = stdinPipe

            final class DataBox: @unchecked Sendable {
                var stdout = Data()
                var stderr = Data()
            }

            let box = DataBox()
            let ioGroup = DispatchGroup()

            ioGroup.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                box.stdout = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                ioGroup.leave()
            }

            ioGroup.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                box.stderr = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                ioGroup.leave()
            }

            process.terminationHandler = { finishedProcess in
                ioGroup.wait()
                let stdout = String(data: box.stdout, encoding: .utf8) ?? ""
                let stderr = String(data: box.stderr, encoding: .utf8) ?? ""
                continuation.resume(
                    returning: CommandOutput(
                        stdout: stdout,
                        stderr: stderr,
                        exitCode: finishedProcess.terminationStatus
                    )
                )
            }

            do {
                try process.run()
                if let stdinData {
                    stdinPipe.fileHandleForWriting.write(stdinData)
                }
                try? stdinPipe.fileHandleForWriting.close()
            } catch {
                try? stdinPipe.fileHandleForWriting.close()
                continuation.resume(throwing: error)
            }
        }

        guard acceptedExitCodes.contains(output.exitCode) else {
            throw GitServiceError.commandFailed(
                arguments: arguments,
                exitCode: output.exitCode,
                stderr: output.stderr
            )
        }
        return output
    }
}
