import Foundation
import Testing
@testable import PhasmCore

@Suite("Git Operations")
struct GitOperationsTests {
    private let service = GitService()

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("phasm-git-ops-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @discardableResult
    private func runGit(_ args: [String], in dir: URL) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = args
        process.currentDirectoryURL = dir
        var env = ProcessInfo.processInfo.environment
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["LC_ALL"] = "C"
        process.environment = env

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        try process.run()
        process.waitUntilExit()

        let stdout = String(data: stdoutPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let stderr = String(data: stderrPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        guard process.terminationStatus == 0 else {
            throw GitServiceError.commandFailed(arguments: args, exitCode: process.terminationStatus, stderr: stderr)
        }
        return stdout
    }

    private func initRepo(at dir: URL, withInitialCommit: Bool = true) throws {
        try runGit(["init", "-b", "main"], in: dir)
        try runGit(["config", "user.name", "Phasm Test"], in: dir)
        try runGit(["config", "user.email", "test@phasm.local"], in: dir)
        if withInitialCommit {
            try "hello\n".write(to: dir.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
            try runGit(["add", "README.md"], in: dir)
            try runGit(["commit", "-m", "initial commit"], in: dir)
        }
    }

    @Test("push auto-sets upstream with -u, and fetch/pull sync with bare remote")
    func pushFetchPull() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let bareRemote = root.appendingPathComponent("remote.git", isDirectory: true)
        let repoA = root.appendingPathComponent("repo-a", isDirectory: true)
        let repoB = root.appendingPathComponent("repo-b", isDirectory: true)
        try FileManager.default.createDirectory(at: bareRemote, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: repoA, withIntermediateDirectories: true)

        try runGit(["init", "--bare", "-b", "main"], in: bareRemote)
        try initRepo(at: repoA, withInitialCommit: true)
        try runGit(["remote", "add", "origin", bareRemote.path], in: repoA)

        // First push has no upstream -> should auto-set upstream via `push -u origin main`
        try await service.push(in: repoA)
        let statusAfterFirstPush = try await service.status(in: repoA)
        #expect(statusAfterFirstPush.branch.upstream == "origin/main")
        #expect(statusAfterFirstPush.branch.ahead == 0)
        #expect(statusAfterFirstPush.branch.behind == 0)

        // Clone into repoB
        try runGit(["clone", bareRemote.path, repoB.path], in: root)
        try runGit(["config", "user.name", "Phasm Test"], in: repoB)
        try runGit(["config", "user.email", "test@phasm.local"], in: repoB)

        // Commit and push from repoA (now has upstream)
        try "line2\n".write(to: repoA.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        try await service.stageAll(in: repoA)
        try await service.commit(in: repoA, message: "second commit")

        let statusBeforePush = try await service.status(in: repoA)
        #expect(statusBeforePush.branch.ahead == 1)

        try await service.push(in: repoA)
        let statusAfterPush = try await service.status(in: repoA)
        #expect(statusAfterPush.branch.ahead == 0)

        // Fetch in repoB -> should see behind == 1
        try await service.fetch(in: repoB)
        let statusBBehind = try await service.status(in: repoB)
        #expect(statusBBehind.branch.behind == 1)

        // Pull in repoB -> should fast-forward and behind == 0
        try await service.pull(in: repoB)
        let statusBAfterPull = try await service.status(in: repoB)
        #expect(statusBAfterPull.branch.behind == 0)
        let contentB = try String(contentsOf: repoB.appendingPathComponent("README.md"), encoding: .utf8)
        #expect(contentB == "line2\n")
    }

    @Test("push throws clear error on detached HEAD or missing remote")
    func pushErrors() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let repo = root.appendingPathComponent("repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try initRepo(at: repo, withInitialCommit: true)

        // No remote configured
        await #expect(throws: GitServiceError.self) {
            try await service.push(in: repo)
        }

        // Detached HEAD
        let sha = try runGit(["rev-parse", "HEAD"], in: repo).trimmingCharacters(in: .whitespacesAndNewlines)
        try runGit(["checkout", "--detach", sha], in: repo)
        await #expect(throws: GitServiceError.invalidOutput("Cannot push from a detached HEAD.")) {
            try await service.push(in: repo)
        }
    }

    @Test("createBranch creates and switches to branch, rejecting empty names")
    func createBranch() async throws {
        let repo = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: repo) }
        try initRepo(at: repo, withInitialCommit: true)

        await #expect(throws: GitServiceError.invalidOutput("Branch name cannot be empty.")) {
            try await service.createBranch(in: repo, name: "   ")
        }

        try await service.createBranch(in: repo, name: "feature/git-ops")
        let status = try await service.status(in: repo)
        #expect(status.branch.head == "feature/git-ops")
        let branches = try await service.branches(in: repo)
        #expect(branches.contains("feature/git-ops"))
    }

    @Test("stageAll and unstageAll work with and without HEAD")
    func stageAndUnstageAll() async throws {
        // 1. Unborn repo (no HEAD)
        let unbornRepo = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: unbornRepo) }
        try initRepo(at: unbornRepo, withInitialCommit: false)

        try "a".write(to: unbornRepo.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try "b".write(to: unbornRepo.appendingPathComponent("b.txt"), atomically: true, encoding: .utf8)

        try await service.stageAll(in: unbornRepo)
        var unbornStatus = try await service.status(in: unbornRepo)
        #expect(unbornStatus.stagedEntries.count == 2)

        try await service.unstageAll(in: unbornRepo)
        unbornStatus = try await service.status(in: unbornRepo)
        #expect(unbornStatus.stagedEntries.isEmpty)
        #expect(unbornStatus.untrackedEntries.count == 2)

        // 2. Repo with HEAD
        let repo = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: repo) }
        try initRepo(at: repo, withInitialCommit: true)

        try "modified\n".write(to: repo.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        try "new\n".write(to: repo.appendingPathComponent("new.txt"), atomically: true, encoding: .utf8)

        try await service.stageAll(in: repo)
        var status = try await service.status(in: repo)
        #expect(status.stagedEntries.count == 2)
        #expect(status.unstagedEntries.isEmpty)
        #expect(status.untrackedEntries.isEmpty)

        try await service.unstageAll(in: repo)
        status = try await service.status(in: repo)
        #expect(status.stagedEntries.isEmpty)
        #expect(status.unstagedEntries.count == 1)
        #expect(status.untrackedEntries.count == 1)
    }

    @Test("discard reverts tracked files, deletes untracked files/dirs, and blocks path traversal")
    func discardTrackedAndUntracked() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let repo = root.appendingPathComponent("repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try initRepo(at: repo, withInitialCommit: true)

        // Tracked modification
        let readmeURL = repo.appendingPathComponent("README.md")
        try "dirty\n".write(to: readmeURL, atomically: true, encoding: .utf8)
        try await service.discard(in: repo, path: "README.md", isUntracked: false)
        #expect(try String(contentsOf: readmeURL, encoding: .utf8) == "hello\n")

        // Untracked file and directory
        let untrackedFile = repo.appendingPathComponent("temp.txt")
        try "tmp".write(to: untrackedFile, atomically: true, encoding: .utf8)
        let untrackedDir = repo.appendingPathComponent("tempdir", isDirectory: true)
        try FileManager.default.createDirectory(at: untrackedDir, withIntermediateDirectories: true)
        try "nested".write(to: untrackedDir.appendingPathComponent("inner.txt"), atomically: true, encoding: .utf8)

        try await service.discard(in: repo, path: "temp.txt", isUntracked: true)
        #expect(!FileManager.default.fileExists(atPath: untrackedFile.path))

        try await service.discard(in: repo, path: "tempdir", isUntracked: true)
        #expect(!FileManager.default.fileExists(atPath: untrackedDir.path))

        // Path traversal outside repo must be rejected
        let outsideFile = root.appendingPathComponent("outside.txt")
        try "keep".write(to: outsideFile, atomically: true, encoding: .utf8)
        await #expect(throws: GitServiceError.self) {
            try await service.discard(in: repo, path: "../outside.txt", isUntracked: true)
        }
        #expect(FileManager.default.fileExists(atPath: outsideFile.path))
    }

    @Test("stash push, list, apply, pop, and drop")
    func stashLifecycle() async throws {
        let repo = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: repo) }
        try initRepo(at: repo, withInitialCommit: true)

        let readmeURL = repo.appendingPathComponent("README.md")
        let untrackedURL = repo.appendingPathComponent("untracked.txt")

        // Create first stash with message and untracked file
        try "stash-one\n".write(to: readmeURL, atomically: true, encoding: .utf8)
        try "u1".write(to: untrackedURL, atomically: true, encoding: .utf8)
        try await service.stashPush(in: repo, message: "first stash", includeUntracked: true)

        var status = try await service.status(in: repo)
        #expect(status.entries.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: untrackedURL.path))

        // Create second stash
        try "stash-two\n".write(to: readmeURL, atomically: true, encoding: .utf8)
        try await service.stashPush(in: repo, message: "second stash", includeUntracked: true)

        let stashes = try await service.stashList(in: repo)
        #expect(stashes.count == 2)
        #expect(stashes[0].reference == "stash@{0}")
        #expect(stashes[0].index == 0)
        #expect(stashes[0].branch == "main")
        #expect(stashes[0].message == "second stash")
        #expect(stashes[1].reference == "stash@{1}")
        #expect(stashes[1].index == 1)
        #expect(stashes[1].message == "first stash")

        // Apply stash@{1} (keeps stash in list)
        try await service.stashApply(in: repo, reference: "stash@{1}")
        #expect(try String(contentsOf: readmeURL, encoding: .utf8) == "stash-one\n")
        #expect(FileManager.default.fileExists(atPath: untrackedURL.path))
        #expect((try await service.stashList(in: repo)).count == 2)

        // Clean working tree before drop/pop
        try await service.discard(in: repo, path: "README.md", isUntracked: false)
        try await service.discard(in: repo, path: "untracked.txt", isUntracked: true)

        // Drop stash@{1}
        try await service.stashDrop(in: repo, reference: "stash@{1}")
        let afterDrop = try await service.stashList(in: repo)
        #expect(afterDrop.count == 1)
        #expect(afterDrop[0].message == "second stash")

        // Pop latest stash
        try await service.stashPop(in: repo)
        #expect(try String(contentsOf: readmeURL, encoding: .utf8) == "stash-two\n")
        status = try await service.status(in: repo)
        #expect(!status.entries.isEmpty)
        #expect((try await service.stashList(in: repo)).isEmpty)
    }
}
