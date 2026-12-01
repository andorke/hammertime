import Foundation
import Testing
@testable import HammertimeCore

@Suite("GitWorktreeService")
struct GitWorktreeServiceTests {
    private func runShellGit(_ args: [String], in dir: URL) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = args
        process.currentDirectoryURL = dir
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        try process.run()
        process.waitUntilExit()
        let stdout = String(data: (try? out.fileHandleForReading.readToEnd()) ?? Data(), encoding: .utf8) ?? ""
        let stderr = String(data: (try? err.fileHandleForReading.readToEnd()) ?? Data(), encoding: .utf8) ?? ""
        if process.terminationStatus != 0 {
            throw WorktreeServiceError.gitCommandFailed("git \(args.joined(separator: " ")) failed: \(stderr)")
        }
        return stdout
    }

    private func makeTempRepo() throws -> (root: URL, repo: URL, managedWT: URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("hammertime-wt-test-\(UUID().uuidString)", isDirectory: true)
        let repo = root.appendingPathComponent("demo-repo", isDirectory: true)
        let managedWT = root.appendingPathComponent("managed-wt", isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: managedWT, withIntermediateDirectories: true)

        _ = try runShellGit(["init", "-b", "main"], in: repo)
        _ = try runShellGit(["config", "user.name", "Test User"], in: repo)
        _ = try runShellGit(["config", "user.email", "test@example.com"], in: repo)
        try "hello\nline2\n".write(to: repo.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        _ = try runShellGit(["add", "README.md"], in: repo)
        _ = try runShellGit(["commit", "-m", "initial commit"], in: repo)
        return (root, repo, managedWT)
    }

    @Test("Porcelain parser extracts main, linked, detached, locked, and prunable entries")
    func porcelainParser() {
        let raw = """
        worktree /tmp/repo
        HEAD aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
        branch refs/heads/main

        worktree /tmp/wt/feat-auth
        HEAD bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
        branch refs/heads/wt/feat-auth
        locked reason

        worktree /tmp/wt/detached
        HEAD cccccccccccccccccccccccccccccccccccccccc
        detached
        prunable gitdir file points to non-existent location
        """
        let entries = GitWorktreePorcelainParser.parse(raw)
        #expect(entries.count == 3)
        #expect(entries[0].isMainCheckout == true)
        #expect(entries[0].branch == "main")
        #expect(entries[1].isMainCheckout == false)
        #expect(entries[1].branch == "wt/feat-auth")
        #expect(entries[1].isLocked == true)
        #expect(entries[2].isDetached == true)
        #expect(entries[2].isPrunable == true)
    }

    @Test("Create, list, remove worktree and enforce branch validation + path containment")
    func createListRemoveAndValidation() async throws {
        let (root, repo, managedWT) = try makeTempRepo()
        defer { try? FileManager.default.removeItem(at: root) }

        let service = GitWorktreeService(managedRootURL: managedWT)

        // Reject invalid branch names
        for bad in ["", "-leading", "a..b", "has space", "bad.lock"] {
            await #expect(throws: WorktreeServiceError.self) {
                _ = try await service.validateBranchName(bad, in: repo)
            }
        }

        // Create valid worktree strictly inside managedWT
        let meta = try await service.createWorktree(in: repo, branch: "wt/feature-alpha")
        #expect(FileTreeOperations.isContained(meta.worktreePath, in: managedWT))
        #expect(FileManager.default.fileExists(atPath: meta.worktreePath.appendingPathComponent("README.md").path))
        #expect(meta.branch == "wt/feature-alpha")
        #expect(meta.baseBranch == "main")

        // List sees both main checkout and new worktree
        let listed = try await service.listWorktrees(in: repo)
        #expect(listed.count == 2)
        #expect(listed.contains { $0.branch == "wt/feature-alpha" })

        // Unique branch suffix on collision
        let unique = await service.uniqueBranchName(base: "wt/feature-alpha", in: repo)
        #expect(unique == "wt/feature-alpha-2")

        // Removing unmanaged path is rejected
        await #expect(throws: WorktreeServiceError.self) {
            try await service.removeWorktree(in: repo, worktreePath: repo, force: true)
        }

        // Remove managed worktree cleanly
        try await service.removeWorktree(in: repo, worktreePath: meta.worktreePath, force: false, deleteBranch: "wt/feature-alpha")
        let afterRemove = try await service.listWorktrees(in: repo)
        #expect(afterRemove.count == 1)
        #expect(await service.branchExists("wt/feature-alpha", in: repo) == false)
    }

    @Test("promoteLocalToWorktree moves dirty + untracked edits cleanly and rolls back on failure")
    func promoteLocalToWorktreeAndRollback() async throws {
        let (root, repo, managedWT) = try makeTempRepo()
        defer { try? FileManager.default.removeItem(at: root) }

        let service = GitWorktreeService(managedRootURL: managedWT)

        // Create both modified tracked file and untracked file in main repo
        try "hello\nmodified line\n".write(to: repo.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        try "new untracked content\n".write(to: repo.appendingPathComponent("draft.txt"), atomically: true, encoding: .utf8)

        // Failure case: existing branch name must fail WITHOUT losing dirty files
        await #expect(throws: WorktreeServiceError.branchAlreadyExists("main")) {
            _ = try await service.promoteLocalToWorktree(in: repo, branch: "main")
        }
        #expect(FileManager.default.fileExists(atPath: repo.appendingPathComponent("draft.txt").path))
        let intact = try String(contentsOf: repo.appendingPathComponent("README.md"), encoding: .utf8)
        #expect(intact.contains("modified line"))

        // Happy path: promote moves both tracked & untracked changes into worktree and cleans main checkout
        let promoted = try await service.promoteLocalToWorktree(in: repo, branch: "wt/promoted-wip")
        #expect(promoted.transferredLocalChanges == true)
        #expect(FileManager.default.fileExists(atPath: promoted.metadata.worktreePath.appendingPathComponent("draft.txt").path))
        let wtReadme = try String(contentsOf: promoted.metadata.worktreePath.appendingPathComponent("README.md"), encoding: .utf8)
        #expect(wtReadme.contains("modified line"))

        // Main checkout is clean again
        let mainStatus = try await service.gitService.status(in: repo)
        #expect(mainStatus.totalChangesCount == 0)
        #expect(!FileManager.default.fileExists(atPath: repo.appendingPathComponent("draft.txt").path))
    }

    @Test("squashAndMergeWorktree succeeds cleanly, blocks dirty base, and preserves worktree on merge conflict")
    func squashAndMergeAndGuards() async throws {
        let (root, repo, managedWT) = try makeTempRepo()
        defer { try? FileManager.default.removeItem(at: root) }

        let service = GitWorktreeService(managedRootURL: managedWT)
        let meta = try await service.createWorktree(in: repo, branch: "wt/add-feature")

        // Make 2 commits inside the worktree
        try "feature part 1\n".write(to: meta.worktreePath.appendingPathComponent("feature.txt"), atomically: true, encoding: .utf8)
        _ = try runShellGit(["add", "feature.txt"], in: meta.worktreePath)
        _ = try runShellGit(["commit", "-m", "wip 1"], in: meta.worktreePath)

        try "feature part 1\nfeature part 2\n".write(to: meta.worktreePath.appendingPathComponent("feature.txt"), atomically: true, encoding: .utf8)
        _ = try runShellGit(["add", "feature.txt"], in: meta.worktreePath)
        _ = try runShellGit(["commit", "-m", "wip 2"], in: meta.worktreePath)

        // Guard 1: dirty base checkout halts without deleting worktree
        try "dirty\n".write(to: repo.appendingPathComponent("dirty.tmp"), atomically: true, encoding: .utf8)
        await #expect(throws: WorktreeServiceError.self) {
            _ = try await service.squashAndMergeWorktree(metadata: meta, commitMessage: "feat: add feature")
        }
        #expect(FileManager.default.fileExists(atPath: meta.worktreePath.path))
        try FileManager.default.removeItem(at: repo.appendingPathComponent("dirty.tmp"))

        // Happy path: squash & merge commits and removes worktree + branch
        let result = try await service.squashAndMergeWorktree(
            metadata: meta,
            commitMessage: "feat: add feature",
            deleteBranchAfterMerge: true
        )
        #expect(result.targetBranch == "main")
        #expect(!result.commitHash.isEmpty)
        #expect(result.deletedBranch == "wt/add-feature")
        #expect(!FileManager.default.fileExists(atPath: meta.worktreePath.path))
        #expect(FileManager.default.fileExists(atPath: repo.appendingPathComponent("feature.txt").path))

        // Guard 2: merge conflict preserves worktree
        let meta2 = try await service.createWorktree(in: repo, branch: "wt/conflict-branch")
        try "from worktree\n".write(to: meta2.worktreePath.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        _ = try runShellGit(["add", "README.md"], in: meta2.worktreePath)
        _ = try runShellGit(["commit", "-m", "wt edit"], in: meta2.worktreePath)

        try "from main\n".write(to: repo.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        _ = try runShellGit(["add", "README.md"], in: repo)
        _ = try runShellGit(["commit", "-m", "main edit"], in: repo)

        var gotConflict = false
        do {
            _ = try await service.squashAndMergeWorktree(metadata: meta2, commitMessage: "should conflict")
        } catch WorktreeServiceError.mergeConflict(let files) {
            gotConflict = files.contains("README.md")
        }
        #expect(gotConflict == true)
        #expect(FileManager.default.fileExists(atPath: meta2.worktreePath.path))
    }

    @Test("AppWorkspaceState detects conflicting local sessions accurately")
    func conflictingLocalDetection() {
        let repo = URL(fileURLWithPath: "/tmp/app")
        var ws = WorkspaceContext(rootURL: repo, name: "app")
        let localTab = ws.openTerminal(TerminalSession(title: "Claude", workingDirectory: repo, isolationMode: .local))
        let wtMeta = WorktreeSessionMetadata(
            worktreePath: URL(fileURLWithPath: "/tmp/wt/app/feat"),
            branch: "wt/feat",
            baseBranch: "main",
            mainRepositoryURL: repo
        )
        _ = ws.openTerminal(TerminalSession(title: "Codex", workingDirectory: wtMeta.worktreePath, isolationMode: .worktree(wtMeta)))

        let state = AppWorkspaceState(workspaces: [ws], activeWorkspaceID: ws.id)
        let conflicts = state.conflictingLocalSessions(in: ws.id)
        #expect(conflicts.count == 1)
        #expect(conflicts[0].tabID == localTab.id)
        #expect(state.worktreeSessions(forRepository: repo).count == 1)
    }

    @Test("Repo-local worktree creates inside .worktrees, adds .git/info/exclude once, keeps main clean and supports remove")
    func repoLocalWorktreeAndGitExclude() async throws {
        let (root, repo, managedWT) = try makeTempRepo()
        defer { try? FileManager.default.removeItem(at: root) }

        let service = GitWorktreeService(managedRootURL: managedWT)
        let target1 = try service.resolveRepoLocalWorktreePath(repoURL: repo, branch: "wt/local-one")
        #expect(target1.path.hasSuffix("/demo-repo/.worktrees/wt-local-one"))

        let meta1 = try await service.createWorktree(in: repo, branch: "wt/local-one", targetPath: target1)
        #expect(FileManager.default.fileExists(atPath: meta1.worktreePath.appendingPathComponent("README.md").path))

        // .git/info/exclude has /.worktrees/ and .gitignore is untouched
        let excludeURL = repo.appendingPathComponent(".git/info/exclude")
        let excludeContent1 = try String(contentsOf: excludeURL, encoding: .utf8)
        #expect(excludeContent1.contains("/.worktrees/"))
        #expect(!FileManager.default.fileExists(atPath: repo.appendingPathComponent(".gitignore").path))

        // Main checkout stays completely clean
        let statusAfter1 = try await service.gitService.status(in: repo)
        #expect(statusAfter1.totalChangesCount == 0)

        // Second worktree inside .worktrees does not duplicate exclude entry
        let target2 = try service.resolveRepoLocalWorktreePath(repoURL: repo, branch: "wt/local-two")
        let meta2 = try await service.createWorktree(in: repo, branch: "wt/local-two", targetPath: target2)
        let excludeContent2 = try String(contentsOf: excludeURL, encoding: .utf8)
        let occurrences = excludeContent2.components(separatedBy: "/.worktrees/").count - 1
        #expect(occurrences == 1)

        // Removing repo-local worktrees succeeds, while unrelated directory is rejected
        try await service.removeWorktree(in: repo, worktreePath: meta1.worktreePath, force: false, deleteBranch: "wt/local-one")
        try await service.removeWorktree(in: repo, worktreePath: meta2.worktreePath, force: false, deleteBranch: "wt/local-two")
        let afterRemove = try await service.listWorktrees(in: repo)
        #expect(afterRemove.count == 1)

        let unrelatedDir = root.appendingPathComponent("unrelated-dir", isDirectory: true)
        try FileManager.default.createDirectory(at: unrelatedDir, withIntermediateDirectories: true)
        await #expect(throws: WorktreeServiceError.self) {
            try await service.removeWorktree(in: repo, worktreePath: unrelatedDir, force: true)
        }
    }

    @Test("Custom target path inside repo subdir excludes exact path only without hiding sibling files")
    func customPathInsideSubdirExcludesExactPathOnly() async throws {
        let (root, repo, managedWT) = try makeTempRepo()
        defer { try? FileManager.default.removeItem(at: root) }

        let service = GitWorktreeService(managedRootURL: managedWT)
        let customTarget = try service.resolveCustomWorktreePath("nested/my-wt", relativeTo: repo)
        let meta = try await service.createWorktree(in: repo, branch: "wt/nested", targetPath: customTarget)
        #expect(FileManager.default.fileExists(atPath: meta.worktreePath.appendingPathComponent("README.md").path))

        let excludeContent = try String(contentsOf: repo.appendingPathComponent(".git/info/exclude"), encoding: .utf8)
        #expect(excludeContent.contains("/nested/my-wt/"))
        #expect(!excludeContent.split(separator: "\n").contains("/nested/"))

        // Sibling untracked file inside nested/ must still be visible in git status
        try "visible\n".write(to: repo.appendingPathComponent("nested/keep.txt"), atomically: true, encoding: .utf8)
        let status = try await service.gitService.status(in: repo)
        #expect(status.untrackedEntries.contains { $0.path == "nested/keep.txt" })
    }

    @Test("promoteLocalToWorktree and squashAndMergeWorktree work end-to-end with repo-local target path")
    func promoteAndSquashWithRepoLocalTarget() async throws {
        let (root, repo, managedWT) = try makeTempRepo()
        defer { try? FileManager.default.removeItem(at: root) }

        let service = GitWorktreeService(managedRootURL: managedWT)
        try "hello\nrepo-local edit\n".write(to: repo.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        try "scratch\n".write(to: repo.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)

        let target = try service.resolveRepoLocalWorktreePath(repoURL: repo, branch: "wt/local-promote")
        let promoted = try await service.promoteLocalToWorktree(in: repo, branch: "wt/local-promote", targetPath: target)
        #expect(promoted.transferredLocalChanges == true)
        #expect(promoted.metadata.worktreePath.resolvingSymlinksInPath().path == target.resolvingSymlinksInPath().path)
        #expect(FileManager.default.fileExists(atPath: promoted.metadata.worktreePath.appendingPathComponent("notes.txt").path))

        // Main checkout is clean (and .worktrees/ is excluded)
        let mainStatus = try await service.gitService.status(in: repo)
        #expect(mainStatus.totalChangesCount == 0)

        // Commit inside worktree and squash-merge back into main
        let squashResult = try await service.squashAndMergeWorktree(
            metadata: promoted.metadata,
            commitMessage: "feat: promote local worktree",
            commitDirtyWorktreeFirst: true,
            deleteBranchAfterMerge: true
        )
        #expect(squashResult.targetBranch == "main")
        #expect(!squashResult.commitHash.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: promoted.metadata.worktreePath.path))
        #expect(FileManager.default.fileExists(atPath: repo.appendingPathComponent("notes.txt").path))
    }

    @Test("Unsafe custom worktree targets are rejected and repository root resolves from subdirectory")
    func unsafeTargetsAndRepoRootResolution() async throws {
        let (root, repo, managedWT) = try makeTempRepo()
        defer { try? FileManager.default.removeItem(at: root) }

        let service = GitWorktreeService(managedRootURL: managedWT)
        let subdir = repo.appendingPathComponent("Sources/Sub", isDirectory: true)
        try FileManager.default.createDirectory(at: subdir, withIntermediateDirectories: true)

        let resolvedRoot = await service.resolveRepositoryRoot(for: subdir)
        #expect(resolvedRoot?.resolvingSymlinksInPath().path == repo.resolvingSymlinksInPath().path)

        let unsafeTargets: [URL] = [
            repo,
            root,
            repo.appendingPathComponent(".git/bad-wt", isDirectory: true),
            FileManager.default.homeDirectoryForCurrentUser,
        ]
        for badTarget in unsafeTargets {
            await #expect(throws: WorktreeServiceError.self) {
                _ = try await service.createWorktree(in: repo, branch: "wt/unsafe-\(UUID().uuidString.prefix(4))", targetPath: badTarget)
            }
        }
    }
}
