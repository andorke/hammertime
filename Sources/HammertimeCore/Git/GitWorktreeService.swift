import Foundation

public struct GitWorktreeService: Sendable {
    public static let defaultRepoLocalDirectoryName = ".worktrees"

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

    public func resolveRepositoryRoot(for directory: URL) async -> URL? {
        let standardized = directory.standardizedFileURL
        guard FileManager.default.fileExists(atPath: standardized.path) else { return nil }
        guard let out = try? await gitService.runGit(["rev-parse", "--show-toplevel"], in: standardized) else {
            return nil
        }
        let raw = out.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        return URL(fileURLWithPath: raw, isDirectory: true).standardizedFileURL
    }

    public func resolveMainRepositoryRoot(for directory: URL) async -> URL? {
        guard let repoRoot = await resolveRepositoryRoot(for: directory) else { return nil }
        if let entries = try? await listWorktrees(in: repoRoot),
           let mainEntry = entries.first(where: \.isMainCheckout) {
            return mainEntry.path.standardizedFileURL
        }
        return repoRoot
    }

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

    /// Computes a containment-verified repo-local worktree path inside `<repoURL>/.worktrees/<branch-slug>`.
    public func resolveRepoLocalWorktreePath(repoURL: URL, branch: String) throws -> URL {
        let standardizedRepo = repoURL.standardizedFileURL
        let container = standardizedRepo
            .appendingPathComponent(Self.defaultRepoLocalDirectoryName, isDirectory: true)
            .standardizedFileURL
        let branchSlug = WorktreeSlugGenerator.slug(
            from: branch.replacingOccurrences(of: "/", with: "-"),
            fallback: "branch",
            maxLength: 56
        )
        let target = container.appendingPathComponent(branchSlug, isDirectory: true).standardizedFileURL
        guard FileTreeOperations.isContained(target, in: container) else {
            throw WorktreeServiceError.unsafePath("Target '\(target.path)' escapes repo worktrees directory '\(container.path)'")
        }
        return target
    }

    /// Resolves a user-entered worktree path (expanding `~` and resolving relative paths against `baseURL`).
    public func resolveCustomWorktreePath(_ rawPath: String, relativeTo baseURL: URL) throws -> URL {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\0") else {
            throw WorktreeServiceError.unsafePath("Worktree path cannot be empty")
        }
        let expanded: String
        if trimmed == "~" || trimmed.hasPrefix("~/") {
            expanded = (trimmed as NSString).expandingTildeInPath
        } else {
            expanded = trimmed
        }
        if expanded.hasPrefix("/") {
            return URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL
        }
        return baseURL.standardizedFileURL.appendingPathComponent(expanded, isDirectory: true).standardizedFileURL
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

    // MARK: - Path Validation & Local Exclude

    private func resolveCommonGitDirectory(in repoURL: URL) async -> URL {
        let standardizedRepo = repoURL.standardizedFileURL
        if let out = try? await gitService.runGit(["rev-parse", "--git-common-dir"], in: standardizedRepo) {
            let raw = out.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            if !raw.isEmpty {
                if raw.hasPrefix("/") {
                    return URL(fileURLWithPath: raw, isDirectory: true).standardizedFileURL
                }
                return standardizedRepo.appendingPathComponent(raw, isDirectory: true).standardizedFileURL
            }
        }
        return standardizedRepo.appendingPathComponent(".git", isDirectory: true).standardizedFileURL
    }

    private func validateTargetWorktreePath(_ targetURL: URL, in repoURL: URL) async throws -> URL {
        let standardizedTarget = targetURL.standardizedFileURL
        let standardizedRepo = repoURL.standardizedFileURL

        let resolvedTarget = FileTreeOperations.resolvedPathForContainment(standardizedTarget)
        let resolvedRepo = FileTreeOperations.resolvedPathForContainment(standardizedRepo)
        let resolvedHome = FileTreeOperations.resolvedPathForContainment(FileManager.default.homeDirectoryForCurrentUser)
        let resolvedManagedRoot = FileTreeOperations.resolvedPathForContainment(managedRootURL)
        let repoLocalContainer = standardizedRepo
            .appendingPathComponent(Self.defaultRepoLocalDirectoryName, isDirectory: true)
            .standardizedFileURL
        let resolvedRepoLocalContainer = FileTreeOperations.resolvedPathForContainment(repoLocalContainer)

        guard resolvedTarget != "/",
              resolvedTarget != resolvedHome,
              resolvedTarget != resolvedManagedRoot,
              resolvedTarget != resolvedRepoLocalContainer else {
            throw WorktreeServiceError.unsafePath("Target '\(standardizedTarget.path)' cannot be a root or container directory")
        }
        guard resolvedTarget != resolvedRepo,
              !FileTreeOperations.isContained(standardizedRepo, in: standardizedTarget) else {
            throw WorktreeServiceError.unsafePath("Target '\(standardizedTarget.path)' cannot be the repository itself or its parent")
        }

        let commonGitDir = await resolveCommonGitDirectory(in: standardizedRepo)
        let resolvedCommonGitDir = FileTreeOperations.resolvedPathForContainment(commonGitDir)
        let localDotGit = standardizedRepo.appendingPathComponent(".git", isDirectory: true).standardizedFileURL
        let resolvedLocalDotGit = FileTreeOperations.resolvedPathForContainment(localDotGit)

        guard resolvedTarget != resolvedCommonGitDir,
              !FileTreeOperations.isContained(standardizedTarget, in: commonGitDir),
              resolvedTarget != resolvedLocalDotGit,
              !FileTreeOperations.isContained(standardizedTarget, in: localDotGit) else {
            throw WorktreeServiceError.unsafePath("Target '\(standardizedTarget.path)' cannot reside inside Git metadata (.git)")
        }

        return standardizedTarget
    }

    private func ensureLocalGitExclude(for targetURL: URL, in repoURL: URL) async throws {
        let standardizedRepo = repoURL.standardizedFileURL
        let standardizedTarget = targetURL.standardizedFileURL
        guard FileTreeOperations.isContained(standardizedTarget, in: standardizedRepo) else {
            return
        }

        let resolvedRepo = FileTreeOperations.resolvedPathForContainment(standardizedRepo)
        let resolvedTarget = FileTreeOperations.resolvedPathForContainment(standardizedTarget)
        let repoPrefix = resolvedRepo.hasSuffix("/") ? resolvedRepo : resolvedRepo + "/"
        guard resolvedTarget.hasPrefix(repoPrefix) else { return }

        let relativePath = String(resolvedTarget.dropFirst(repoPrefix.count))
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !relativePath.isEmpty else { return }

        let components = relativePath.split(separator: "/").map(String.init)
        let excludePattern: String
        if components.first == Self.defaultRepoLocalDirectoryName {
            excludePattern = "/\(Self.defaultRepoLocalDirectoryName)/"
        } else {
            excludePattern = "/\(relativePath)/"
        }

        let commonGitDir = await resolveCommonGitDirectory(in: standardizedRepo)
        let infoDir = commonGitDir.appendingPathComponent("info", isDirectory: true)
        let excludeFile = infoDir.appendingPathComponent("exclude", isDirectory: false)
        try FileManager.default.createDirectory(at: infoDir, withIntermediateDirectories: true)

        let existingContent = (try? String(contentsOf: excludeFile, encoding: .utf8)) ?? ""
        let normalized = excludePattern.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let existingLines = existingContent.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n")
        let alreadyPresent = existingLines.contains { rawLine in
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !line.hasPrefix("#") else { return false }
            return line == excludePattern
                || line == "/\(normalized)"
                || line == "\(normalized)/"
                || line == normalized
        }
        guard !alreadyPresent else { return }

        var updated = existingContent
        if !updated.isEmpty && !updated.hasSuffix("\n") {
            updated.append("\n")
        }
        updated.append(excludePattern)
        updated.append("\n")
        try updated.write(to: excludeFile, atomically: true, encoding: .utf8)
    }

    private func isAllowedWorktreePath(_ wtPath: URL, in repoURL: URL) async -> Bool {
        let standardizedWT = wtPath.standardizedFileURL
        let standardizedRepo = repoURL.standardizedFileURL
        let resolvedWT = FileTreeOperations.resolvedPathForContainment(standardizedWT)
        let resolvedRepo = FileTreeOperations.resolvedPathForContainment(standardizedRepo)
        let resolvedHome = FileTreeOperations.resolvedPathForContainment(FileManager.default.homeDirectoryForCurrentUser)

        guard resolvedWT != "/",
              resolvedWT != resolvedHome,
              resolvedWT != resolvedRepo,
              !FileTreeOperations.isContained(standardizedRepo, in: standardizedWT) else {
            return false
        }

        if FileTreeOperations.isContained(standardizedWT, in: managedRootURL) {
            return true
        }

        let repoLocalContainer = standardizedRepo
            .appendingPathComponent(Self.defaultRepoLocalDirectoryName, isDirectory: true)
            .standardizedFileURL
        if FileTreeOperations.isContained(standardizedWT, in: repoLocalContainer) {
            return true
        }

        if let entries = try? await listWorktrees(in: standardizedRepo) {
            return entries.contains { entry in
                !entry.isMainCheckout
                    && FileTreeOperations.resolvedPathForContainment(entry.path) == resolvedWT
            }
        }
        return false
    }

    // MARK: - Create / Remove / Prune

    public func createWorktree(
        in repoURL: URL,
        branch: String,
        baseRef: String? = nil,
        targetPath: URL? = nil
    ) async throws -> WorktreeSessionMetadata {
        let standardizedRepo = repoURL.standardizedFileURL
        guard await gitService.isGitRepository(standardizedRepo) else {
            throw WorktreeServiceError.notAGitRepository(standardizedRepo)
        }
        let validatedBranch = try await validateBranchName(branch, in: standardizedRepo)
        if await branchExists(validatedBranch, in: standardizedRepo) {
            throw WorktreeServiceError.branchAlreadyExists(validatedBranch)
        }

        let targetURL: URL
        if let targetPath {
            targetURL = try await validateTargetWorktreePath(targetPath, in: standardizedRepo)
        } else {
            let managedTarget = try resolveWorktreePath(repoURL: standardizedRepo, branch: validatedBranch)
            guard FileTreeOperations.isContained(managedTarget, in: managedRootURL) else {
                throw WorktreeServiceError.unsafePath("Resolved path escaped managed root")
            }
            targetURL = managedTarget
        }

        if FileManager.default.fileExists(atPath: targetURL.path) {
            throw WorktreeServiceError.targetPathExists(targetURL)
        }

        // Record local git exclude BEFORE creating directories inside the repo so git status stays clean
        try await ensureLocalGitExclude(for: targetURL, in: standardizedRepo)

        let parentDir = targetURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)

        if targetPath == nil {
            guard FileTreeOperations.isContained(targetURL, in: managedRootURL) else {
                throw WorktreeServiceError.unsafePath("Resolved path escaped managed root")
            }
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

        guard await isAllowedWorktreePath(standardizedWT, in: standardizedRepo) else {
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
        baseRef: String? = nil,
        targetPath: URL? = nil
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
        let targetURL: URL
        if let targetPath {
            targetURL = try await validateTargetWorktreePath(targetPath, in: standardizedRepo)
        } else {
            targetURL = try resolveWorktreePath(repoURL: standardizedRepo, branch: validatedBranch)
        }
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
            metadata = try await createWorktree(in: standardizedRepo, branch: validatedBranch, baseRef: baseRef, targetPath: targetPath)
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
        guard await isAllowedWorktreePath(wtPath, in: mainRepo) else {
            throw WorktreeServiceError.unsafePath("Worktree path '\(wtPath.path)' is not a managed or linked worktree of '\(mainRepo.path)'")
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
