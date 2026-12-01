import Foundation
import Testing
@testable import HammertimeCore

@Suite("GitService+Log")
struct GitServiceLogTests {
    private func makeTempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("hammertime-gitlog-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @discardableResult
    private func git(_ args: [String], in dir: URL) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = args
        p.currentDirectoryURL = dir
        var env = ProcessInfo.processInfo.environment
        env["GIT_AUTHOR_NAME"] = "Test User"
        env["GIT_AUTHOR_EMAIL"] = "test@hammertime.dev"
        env["GIT_COMMITTER_NAME"] = "Test User"
        env["GIT_COMMITTER_EMAIL"] = "test@hammertime.dev"
        p.environment = env
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        try p.run()
        let data = (try? pipe.fileHandleForReading.readToEnd()) ?? Data()
        p.waitUntilExit()
        let out = String(data: data, encoding: .utf8) ?? ""
        if p.terminationStatus != 0 {
            throw NSError(domain: "GitTest", code: Int(p.terminationStatus), userInfo: [NSLocalizedDescriptionKey: out])
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func makePopulatedRepo() throws -> (url: URL, hashes: [String]) {
        let dir = try makeTempDir()
        try git(["init", "-b", "main"], in: dir)
        try git(["config", "user.name", "Test User"], in: dir)
        try git(["config", "user.email", "test@hammertime.dev"], in: dir)

        try "hello\n".write(to: dir.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try git(["add", "a.txt"], in: dir)
        try git(["commit", "-m", "Initial commit"], in: dir)
        let h1 = try git(["rev-parse", "HEAD"], in: dir)

        try git(["checkout", "-b", "feature/demo"], in: dir)
        try "feature line\n".write(to: dir.appendingPathComponent("feature.txt"), atomically: true, encoding: .utf8)
        try git(["add", "feature.txt"], in: dir)
        try git(["commit", "-m", "Add feature file\n\nDetailed commit body"], in: dir)
        let h2 = try git(["rev-parse", "HEAD"], in: dir)

        try git(["checkout", "main"], in: dir)
        try "hello world\n".write(to: dir.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try git(["add", "a.txt"], in: dir)
        try git(["commit", "-m", "Update a.txt on main"], in: dir)
        let h3 = try git(["rev-parse", "HEAD"], in: dir)

        try git(["tag", "v1.0", h1], in: dir)
        return (dir, [h1, h2, h3])
    }

    @Test("Handles non-git directory and empty git repository cleanly without throwing")
    func handlesNonGitAndEmptyRepo() async throws {
        let service = GitService()
        let nonGit = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: nonGit) }

        let nonGitRes = try await service.readLogFirstBlock(in: nonGit)
        #expect(nonGitRes.commits.isEmpty)
        #expect(!nonGitRes.hasMore)

        let emptyRepo = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: emptyRepo) }
        try git(["init", "-b", "main"], in: emptyRepo)

        let emptyRes = try await service.readLogFirstBlock(in: emptyRepo)
        #expect(emptyRes.commits.isEmpty)
        let fullSkeleton = try await service.readLogFullGraph(in: emptyRepo)
        #expect(fullSkeleton.isEmpty)
    }

    @Test("Two-phase loading, lazy metadata, commit details, multi-commit diff, branches, and path filter work end-to-end")
    func twoPhaseLoadingAndDetails() async throws {
        let (repo, hashes) = try makePopulatedRepo()
        defer { try? FileManager.default.removeItem(at: repo) }
        let service = GitService()

        // Phase 1 with limit 2 -> hasMore = true
        let first = try await service.readLogFirstBlock(in: repo, limit: 2)
        #expect(first.commits.count == 2)
        #expect(first.hasMore)

        // Phase 2 loads all 3 commits + tag v1.0
        let full = try await service.readLogFullGraph(in: repo)
        #expect(full.count == 3)
        let initialCommit = full.first { $0.hash == hashes[0] }
        #expect(initialCommit?.refs.contains(where: { $0.kind == .tag && $0.name == "v1.0" }) == true)
        #expect(initialCommit?.isMetadataLoaded == false)

        // Lazy metadata batch load
        let meta = try await service.readCommitMetadata(in: repo, hashes: [hashes[0], hashes[1]])
        #expect(meta.count == 2)
        #expect(meta.first(where: { $0.hash == hashes[1] })?.subject == "Add feature file")

        // Single commit details & file diff
        let details = try await service.readCommitDetails(in: repo, hash: hashes[1])
        #expect(details?.body == "Detailed commit body")
        #expect(details?.files.map(\.path) == ["feature.txt"])
        let fileDiff = try await service.readCommitFileDiff(in: repo, hash: hashes[1], path: "feature.txt")
        #expect(fileDiff.contains("+feature line"))

        // Multi-commit changes aggregation
        let multi = try await service.readMultiCommitChanges(in: repo, hashes: [hashes[1], hashes[2]])
        #expect(Set(multi.map(\.path)) == Set(["feature.txt", "a.txt"]))

        // Branch inventory
        let inventory = try await service.readBranchInventory(in: repo)
        #expect(inventory.headRef == "main")
        #expect(inventory.localBranches.map(\.name) == ["feature/demo", "main"])
        #expect(inventory.tags.map(\.name) == ["v1.0"])

        // Path filter
        let matched = try await service.matchingCommitHashes(in: repo, paths: ["feature.txt"])
        #expect(matched == Set([hashes[1]]))
    }

    @Test("Revision context actions: createBranch, createTag, cherryPick, revert, reset, compare, and validation")
    func revisionActionsAndValidation() async throws {
        let (repo, hashes) = try makePopulatedRepo()
        defer { try? FileManager.default.removeItem(at: repo) }
        let service = GitService()

        // Invalid names rejected
        await #expect(throws: GitServiceError.self) {
            try await service.createBranchFromCommit(in: repo, name: "-bad", commitHash: hashes[0])
        }
        await #expect(throws: GitServiceError.self) {
            try await service.createTag(in: repo, name: "bad..tag", commitHash: hashes[0])
        }
        await #expect(throws: GitServiceError.self) {
            try await service.checkoutRevision(in: repo, revision: "--exec")
        }

        // Create tag & branch from commit
        try await service.createTag(in: repo, name: "v2.0", commitHash: hashes[2], message: "Release 2")
        try await service.createBranchFromCommit(in: repo, name: "release/2", commitHash: hashes[2], checkout: true)
        let invAfter = try await service.readBranchInventory(in: repo)
        #expect(invAfter.headRef == "release/2")
        #expect(invAfter.tags.contains(where: { $0.name == "v2.0" }))

        // Cherry-pick feature commit onto release/2
        try await service.cherryPick(in: repo, commitHash: hashes[1])
        #expect(FileManager.default.fileExists(atPath: repo.appendingPathComponent("feature.txt").path))

        // Revert the cherry-picked commit
        let cherryHead = try git(["rev-parse", "HEAD"], in: repo)
        try await service.revertCommit(in: repo, commitHash: cherryHead)
        #expect(!FileManager.default.fileExists(atPath: repo.appendingPathComponent("feature.txt").path))

        // Reset soft back to hashes[2]
        try await service.resetBranch(in: repo, to: hashes[2], mode: .soft)
        #expect(try git(["rev-parse", "HEAD"], in: repo) == hashes[2])

        // Diff between commits & diff commit with local
        let cmpDiff = try await service.diffBetweenCommits(in: repo, olderHash: hashes[0], newerHash: hashes[2])
        #expect(cmpDiff.contains("+hello world"))
        let localDiff = try await service.diffCommitWithLocal(in: repo, commitHash: hashes[0])
        #expect(localDiff.contains("+hello world"))
    }
}
