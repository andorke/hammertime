import Foundation

public struct GitWorktreeService: Sendable {
    public static var defaultManagedRootURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".hammertime/wt", isDirectory: true)
            .standardizedFileURL
    }

    public let gitService: GitService
    public let managedRootURL: URL

    public init(
        gitService: GitService = GitService(),
        managedRootURL: URL = GitWorktreeService.defaultManagedRootURL
    ) {
        self.gitService = gitService
        self.managedRootURL = managedRootURL.standardizedFileURL
    }

    // MARK: - Inspection & Naming

    public func listWorktrees(in repoURL: URL) async throws -> [GitWorktreeEntry] {
        guard await gitService.isGitRepository(repoURL) else {
            return []
        }
        let out = try await gitService.runGit(["worktree", "list", "--porcelain"], in: repoURL)
        return GitWorktreePorcelainParser.parse(out.stdout)
    }

    public func validateBranchName(_ rawName: String, in repoURL: URL) async throws -> String {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.hasPrefix("-"),
              !trimmed.contains(".."),
              !trimmed.contains("\0"),
              !trimmed.contains(" "),
              !trimmed.contains("\t"),
              !trimmed.contains("\n"),
              !trimmed.contains("\r"),
              !trimmed.contains("\\"),
              !trimmed.hasPrefix("/"),
              !trimmed.hasSuffix("/"),
              !trimmed.hasSuffix(".lock") else {
            throw WorktreeServiceError.invalidBranchName(rawName)
        }
        do {
            _ = try await gitService.runGit(["check-ref-format", "--branch", trimmed], in: repoURL)
            return trimmed
        } catch {
            throw WorktreeServiceError.invalidBranchName(rawName)
        }
    }

    public func branchExists(_ branch: String, in repoURL: URL) async -> Bool {
        let result = try? await gitService.runGit(["show-ref", "--verify", "--quiet", "refs/heads/\(branch)"], in: repoURL)
        return result != nil
    }

    public func uniqueBranchName(base: String, in repoURL: URL) async -> String {
        let cleaned = base.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate = cleaned.isEmpty ? "wt/task" : cleaned
        if !(await branchExists(candidate, in: repoURL)) {
            return candidate
        }
        for idx in 2...99 {
            let suffixed = "\(candidate)-\(idx)"
            if !(await branchExists(suffixed, in: repoURL)) {
                return suffixed
            }
        }
        return "\(candidate)-\(UUID().uuidString.prefix(6).lowercased())"
    }

    /// Computes a containment-verified path strictly inside `managedRootURL/<repo-slug>/<branch-slug>`.
    public func resolveWorktreePath(repoURL: URL, branch: String) throws -> URL {
        let repoSlug = WorktreeSlugGenerator.slug(from: repoURL.lastPathComponent, fallback: "repo", maxLength: 40)
        let branchSlug = WorktreeSlugGenerator.slug(from: branch.replacingOccurrences(of: "/", with: "-"), fallback: "branch", maxLength: 56)

        let repoContainer = managedRootURL.appendingPathComponent(repoSlug, isDirectory: true).standardizedFileURL
        let target = repoContainer.appendingPathComponent(branchSlug, isDirectory: true).standardizedFileURL

        guard FileTreeOperations.isContained(target, in: managedRootURL) else {
            throw WorktreeServiceError.unsafePath("Target '\(target.path)' escapes managed root '\(managedRootURL.path)'")
        }
        return target
    }

    public func resolveCurrentBranch(in repoURL: URL) async -> String {
        if let out = try? await gitService.runGit(["rev-parse", "--abbrev-ref", "HEAD"], in: repoURL) {
            let name = out.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty && name != "HEAD" {
                return name
            }
        }
        return "HEAD"
    }

    // MARK: - Create / Remove / Prune

    public func createWorktree(
        in repoURL: URL,
        branch: String,
        baseRef: String? = nil
    ) async throws -> WorktreeSessionMetadata {
        let standardizedRepo = repoURL.standardizedFileURL
        guard await gitService.isGitRepository(standardizedRepo) else {
            throw WorktreeServiceError.notAGitRepository(standardizedRepo)
        }
        let validatedBranch = try await validateBranchName(branch, in: standardizedRepo)
        if await branchExists(validatedBranch, in: standardizedRepo) {
            throw WorktreeServiceError.branchAlreadyExists(validatedBranch)
        }

        let targetURL = try resolveWorktreePath(repoURL: standardizedRepo, branch: validatedBranch)
        if FileManager.default.fileExists(atPath: targetURL.path) {
            throw WorktreeServiceError.targetPathExists(targetURL)
        }

        let parentDir = targetURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)

        guard FileTreeOperations.isContained(targetURL, in: managedRootURL) else {
            throw WorktreeServiceError.unsafePath("Resolved path escaped managed root")
        }

        let currentBranch = await resolveCurrentBranch(in: standardizedRepo)
        let effectiveBase = baseRef?.trimmingCharacters(in: .whitespacesAndNewlines)
        let startPoint = (effectiveBase?.isEmpty == false) ? effectiveBase! : currentBranch

        var args = ["worktree", "add", "-b", validatedBranch, targetURL.path]
        if startPoint != "HEAD" {
            args.append(startPoint)
        }

        do {
            _ = try await gitService.runGit(args, in: standardizedRepo, logOutput: true)
        } catch {
            throw WorktreeServiceError.gitCommandFailed(error.localizedDescription)
        }

        return WorktreeSessionMetadata(
            worktreePath: targetURL,
            branch: validatedBranch,
            baseBranch: currentBranch,
            mainRepositoryURL: standardizedRepo
        )
    }

    public func removeWorktree(
        in repoURL: URL,
        worktreePath: URL,
        force: Bool = false,
        deleteBranch: String? = nil
    ) async throws {
        let standardizedRepo = repoURL.standardizedFileURL
        let standardizedWT = worktreePath.standardizedFileURL

        guard FileTreeOperations.isContained(standardizedWT, in: managedRootURL) else {
            throw WorktreeServiceError.unsafePath("Refusing to remove unmanaged path '\(standardizedWT.path)'")
        }

        if !force, FileManager.default.fileExists(atPath: standardizedWT.path) {
            if let wtStatus = try? await gitService.status(in: standardizedWT), wtStatus.totalChangesCount > 0 {
                throw WorktreeServiceError.dirtyWorktree(standardizedWT, wtStatus.totalChangesCount)
            }
        }

        var args = ["worktree", "remove"]
        if force {
            args.append("--force")
        }
        args.append(standardizedWT.path)

        do {
            _ = try await gitService.runGit(args, in: standardizedRepo, logOutput: true)
        } catch {
            throw WorktreeServiceError.gitCommandFailed(error.localizedDescription)
        }

        try? await pruneWorktrees(in: standardizedRepo)

        if let deleteBranch, !deleteBranch.isEmpty {
            let validated = try await validateBranchName(deleteBranch, in: standardizedRepo)
            _ = try? await gitService.runGit(["branch", "-D", validated], in: standardizedRepo, logOutput: true)
        }
    }

    public func pruneWorktrees(in repoURL: URL) async throws {
        guard await gitService.isGitRepository(repoURL) else { return }
        _ = try await gitService.runGit(["worktree", "prune"], in: repoURL, logOutput: false)
    }

    // MARK: - Safe One-Click Local -> Worktree Promotion (Rollback-Safe)

    public func promoteLocalToWorktree(
        in repoURL: URL,
        branch: String,
        baseRef: String? = nil
    ) async throws -> WorktreePromotionResult {
        let standardizedRepo = repoURL.standardizedFileURL
        guard await gitService.isGitRepository(standardizedRepo) else {
            throw WorktreeServiceError.notAGitRepository(standardizedRepo)
        }

        // 1. Validate branch & target path BEFORE touching working tree
        let validatedBranch = try await validateBranchName(branch, in: standardizedRepo)
        if await branchExists(validatedBranch, in: standardizedRepo) {
            throw WorktreeServiceError.branchAlreadyExists(validatedBranch)
        }
        let targetURL = try resolveWorktreePath(repoURL: standardizedRepo, branch: validatedBranch)
        if FileManager.default.fileExists(atPath: targetURL.path) {
            throw WorktreeServiceError.targetPathExists(targetURL)
        }

        // 2. Inspect dirty state
        let status = try await gitService.status(in: standardizedRepo)
        let hasChanges = status.totalChangesCount > 0

        // 3. Stash local changes atomically (including untracked)
        var createdStash = false
        if hasChanges {
            let message = "hammertime-promote-\(validatedBranch)"
            do {
                _ = try await gitService.runGit(["stash", "push", "--include-untracked", "-m", message], in: standardizedRepo, logOutput: true)
                createdStash = true
            } catch {
                throw WorktreeServiceError.gitCommandFailed("Failed to snapshot local changes before promotion: \(error.localizedDescription)")
            }
        }

        // 4. Create the worktree; rollback stash into main checkout on failure
        let metadata: WorktreeSessionMetadata
        do {
            metadata = try await createWorktree(in: standardizedRepo, branch: validatedBranch, baseRef: baseRef)
        } catch {
            if createdStash {
                _ = try? await gitService.runGit(["stash", "pop"], in: standardizedRepo, logOutput: true)
            }
            throw error
        }

        // 5. Apply stashed changes into the new worktree; rollback everything on failure
        if createdStash {
            var applied = (try? await gitService.runGit(["stash", "apply", "--index", "stash@{0}"], in: metadata.worktreePath, logOutput: true)) != nil
            if !applied {
                applied = (try? await gitService.runGit(["stash", "apply", "stash@{0}"], in: metadata.worktreePath, logOutput: true)) != nil
            }

            if !applied {
                // Full rollback: remove new worktree + delete new branch + pop stash back to main repo
                try? await removeWorktree(in: standardizedRepo, worktreePath: metadata.worktreePath, force: true, deleteBranch: validatedBranch)
                _ = try? await gitService.runGit(["stash", "pop"], in: standardizedRepo, logOutput: true)
                throw WorktreeServiceError.gitCommandFailed("Failed to apply local changes into new worktree; all local changes were restored.")
            }

            _ = try? await gitService.runGit(["stash", "drop", "stash@{0}"], in: standardizedRepo, logOutput: true)
        }

        return WorktreePromotionResult(metadata: metadata, transferredLocalChanges: createdStash)
    }

    // MARK: - Safe Squash & Merge Worktree with Cleanup

    public func squashAndMergeWorktree(
        metadata: WorktreeSessionMetadata,
        commitMessage: String,
        commitDirtyWorktreeFirst: Bool = false,
        deleteBranchAfterMerge: Bool = true
    ) async throws -> WorktreeSquashResult {
        let mainRepo = metadata.mainRepositoryURL.standardizedFileURL
        let wtPath = metadata.worktreePath.standardizedFileURL

        guard await gitService.isGitRepository(mainRepo) else {
            throw WorktreeServiceError.notAGitRepository(mainRepo)
        }
        guard FileTreeOperations.isContained(wtPath, in: managedRootURL) else {
            throw WorktreeServiceError.unsafePath("Worktree path '\(wtPath.path)' is outside managed root")
        }

        let trimmedMessage = commitMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedMessage.isEmpty else {
            throw WorktreeServiceError.gitCommandFailed("Squash commit message cannot be empty.")
        }

        // 1. Refuse if base checkout is dirty (never touch worktree)
        let baseStatus = try await gitService.status(in: mainRepo)
        if baseStatus.totalChangesCount > 0 {
            throw WorktreeServiceError.dirtyBaseCheckout(mainRepo)
        }

        // 2. Check worktree cleanliness
        let wtStatus = try await gitService.status(in: wtPath)
        if wtStatus.totalChangesCount > 0 {
            if commitDirtyWorktreeFirst {
                _ = try await gitService.runGit(["add", "-A"], in: wtPath, logOutput: true)
                _ = try await gitService.runGit(["commit", "-m", "WIP: \(trimmedMessage)"], in: wtPath, logOutput: true)
            } else {
                throw WorktreeServiceError.dirtyWorktree(wtPath, wtStatus.totalChangesCount)
            }
        }

        // 3. Ensure base checkout is on target baseBranch
        let targetBranch = metadata.baseBranch
        let currentBaseBranch = await resolveCurrentBranch(in: mainRepo)
        if !targetBranch.isEmpty && targetBranch != "HEAD" && currentBaseBranch != targetBranch {
            let validatedTarget = try await validateBranchName(targetBranch, in: mainRepo)
            do {
                _ = try await gitService.runGit(["switch", validatedTarget], in: mainRepo, logOutput: true)
            } catch {
                throw WorktreeServiceError.gitCommandFailed("Failed to switch base repo to '\(validatedTarget)': \(error.localizedDescription)")
            }
        }

        // 4. Perform `git merge --squash <wtBranch>`
        let validatedWTBranch = try await validateBranchName(metadata.branch, in: mainRepo)
        do {
            _ = try await gitService.runGit(["merge", "--squash", validatedWTBranch], in: mainRepo, logOutput: true)
        } catch {
            // Detect conflicted files; preserve worktree intact!
            let conflictOut = (try? await gitService.runGit(["diff", "--name-only", "--diff-filter=U"], in: mainRepo))?.stdout ?? ""
            let conflictedFiles = conflictOut
                .split(separator: "\n")
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if !conflictedFiles.isEmpty {
                throw WorktreeServiceError.mergeConflict(conflictedFiles)
            }
            throw WorktreeServiceError.gitCommandFailed(error.localizedDescription)
        }

        // Check if squash produced any staged diff
        let postSquashStatus = try await gitService.status(in: mainRepo)
        if postSquashStatus.stagedEntries.isEmpty {
            throw WorktreeServiceError.nothingToMerge(validatedWTBranch)
        }

        // 5. Commit squashed changes; only clean up worktree AFTER exit 0
        do {
            _ = try await gitService.runGit(["commit", "-m", trimmedMessage], in: mainRepo, logOutput: true)
        } catch {
            throw WorktreeServiceError.gitCommandFailed("Squash commit failed (worktree preserved): \(error.localizedDescription)")
        }

        let commitHash = (try? await gitService.runGit(["rev-parse", "HEAD"], in: mainRepo))?
            .stdout.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        // 6. Clean up worktree and optionally delete merged branch
        try await removeWorktree(
            in: mainRepo,
            worktreePath: wtPath,
            force: false,
            deleteBranch: deleteBranchAfterMerge ? validatedWTBranch : nil
        )

        return WorktreeSquashResult(
            targetBranch: targetBranch,
            commitHash: commitHash,
            removedWorktreePath: wtPath,
            deletedBranch: deleteBranchAfterMerge ? validatedWTBranch : nil
        )
    }
}
