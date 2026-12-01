import Foundation

extension GitService {
    /// Phase 1: fast initial block of commits across HEAD, local and remote branches (intentionally excludes `--tags` for speed).
    public func readLogFirstBlock(
        in repoURL: URL,
        limit: Int = 1000
    ) async throws -> GitLogFirstBlockResult {
        guard await hasCommitsInRepository(repoURL) else {
            return GitLogFirstBlockResult(commits: [], hasMore: false)
        }
        let clampedLimit = max(1, limit)
        let args = [
            "log",
            "HEAD",
            "--branches",
            "--remotes",
            "--date-order",
            "--max-count=\(clampedLimit + 1)",
            "--decorate=full",
            "--format=\(GitLogParser.firstBlockFormat)",
        ]
        let output = try await runGit(args, in: repoURL)
        let parsed = GitLogParser.parseFirstBlock(output.stdout)
        let hasMore = parsed.count > clampedLimit
        let commits = hasMore ? Array(parsed.prefix(clampedLimit)) : parsed
        return GitLogFirstBlockResult(commits: commits, hasMore: hasMore)
    }

    /// Phase 2: lightweight full DAG skeleton across HEAD, branches, remotes, and tags.
    public func readLogFullGraph(in repoURL: URL) async throws -> [GitLogCommit] {
        guard await hasCommitsInRepository(repoURL) else {
            return []
        }
        let args = [
            "log",
            "HEAD",
            "--branches",
            "--remotes",
            "--tags",
            "--date-order",
            "--decorate=full",
            "--format=\(GitLogParser.skeletonFormat)",
        ]
        let output = try await runGit(args, in: repoURL)
        return GitLogParser.parseFullGraphSkeleton(output.stdout)
    }

    /// Lazy windowed metadata load via `git log --no-walk=unsorted --stdin`.
    public func readCommitMetadata(
        in repoURL: URL,
        hashes: [String]
    ) async throws -> [GitLogCommitMetadata] {
        let validHashes = hashes.compactMap { try? validateRevision($0) }
        guard !validHashes.isEmpty else { return [] }
        let stdinText = validHashes.joined(separator: "\n") + "\n"
        let output = try await runGit(
            [
                "log",
                "--no-walk=unsorted",
                "--stdin",
                "--format=\(GitLogParser.metadataBatchFormat)",
            ],
            in: repoURL,
            stdinData: Data(stdinText.utf8)
        )
        return GitLogParser.parseMetadataBatch(output.stdout)
    }

    /// Loads full message, metadata, and changed files for a single commit (plus per-parent diffs for merge commits).
    public func readCommitDetails(
        in repoURL: URL,
        hash: String
    ) async throws -> GitLogCommitDetails? {
        let validated = try validateRevision(hash)
        let headerOutput = try await runGit(
            [
                "show",
                "--no-patch",
                "--format=\(GitLogParser.commitDetailsHeaderFormat)",
                validated,
            ],
            in: repoURL
        )
        let nameStatusOutput = try await runGit(
            [
                "diff-tree",
                "--no-commit-id",
                "--name-status",
                "-r",
                "-M",
                "-m",
                "--first-parent",
                "--root",
                validated,
            ],
            in: repoURL
        )

        guard let baseDetails = GitLogParser.parseCommitDetails(
            headerOutput: headerOutput.stdout,
            nameStatusOutput: nameStatusOutput.stdout
        ) else {
            return nil
        }

        var parentFileDiffs: [[GitLogChangedFile]] = []
        if baseDetails.parentHashes.count > 1 {
            for parentHash in baseDetails.parentHashes {
                if let validParent = try? validateRevision(parentHash),
                   let diffOut = try? await runGit(
                    ["diff", "--name-status", "-M", validParent, validated],
                    in: repoURL
                   ) {
                    parentFileDiffs.append(GitLogParser.parseNameStatus(diffOut.stdout, commitHash: validated))
                }
            }
        }

        return GitLogCommitDetails(
            hash: baseDetails.hash,
            parentHashes: baseDetails.parentHashes,
            subject: baseDetails.subject,
            body: baseDetails.body,
            authorName: baseDetails.authorName,
            authorEmail: baseDetails.authorEmail,
            authorTimestamp: baseDetails.authorTimestamp,
            committerName: baseDetails.committerName,
            committerEmail: baseDetails.committerEmail,
            commitTimestamp: baseDetails.commitTimestamp,
            files: baseDetails.files,
            parentFileDiffs: parentFileDiffs
        )
    }

    /// Aggregates changed files across multiple selected commits.
    public func readMultiCommitChanges(
        in repoURL: URL,
        hashes: [String]
    ) async throws -> [GitLogChangedFile] {
        let validHashes = hashes.compactMap { try? validateRevision($0) }
        guard !validHashes.isEmpty else { return [] }
        if validHashes.count == 1, let single = try await readCommitDetails(in: repoURL, hash: validHashes[0]) {
            return single.files
        }

        var aggregatedOrder: [String] = []
        var byPath: [String: (kind: GitFileChangeKind, originalPath: String?, commits: [String])] = [:]

        for hash in validHashes {
            let output = try await runGit(
                [
                    "diff-tree",
                    "--no-commit-id",
                    "--name-status",
                    "-r",
                    "-M",
                    "-m",
                    "--first-parent",
                    "--root",
                    hash,
                ],
                in: repoURL
            )
            let files = GitLogParser.parseNameStatus(output.stdout, commitHash: hash)
            for file in files {
                if var existing = byPath[file.path] {
                    if !existing.commits.contains(hash) {
                        existing.commits.append(hash)
                    }
                    if existing.kind == .added && file.kind == .modified {
                        existing.kind = .added
                    } else if file.kind == .deleted {
                        existing.kind = .deleted
                    }
                    byPath[file.path] = existing
                } else {
                    aggregatedOrder.append(file.path)
                    byPath[file.path] = (file.kind, file.originalPath, [hash])
                }
            }
        }

        return aggregatedOrder.compactMap { path in
            guard let item = byPath[path] else { return nil }
            return GitLogChangedFile(
                path: path,
                originalPath: item.originalPath,
                kind: item.kind,
                sourceCommitHashes: item.commits
            )
        }
    }

    /// Loads unified diff for a specific file in a commit (or across oldest..newest when multiple hashes touch the file).
    public func readCommitFileDiff(
        in repoURL: URL,
        hash: String,
        path: String,
        parentHash: String? = nil
    ) async throws -> String {
        let validatedHash = try validateRevision(hash)
        let validatedPath = try validateFilePath(path)

        if let parentHash, let validatedParent = try? validateRevision(parentHash) {
            let out = try await runGit(
                ["diff", "--no-color", "-M", validatedParent, validatedHash, "--", validatedPath],
                in: repoURL
            )
            return out.stdout
        }

        let out = try await runGit(
            ["diff-tree", "-p", "--no-color", "-M", "-m", "--first-parent", "--root", validatedHash, "--", validatedPath],
            in: repoURL
        )
        return out.stdout
    }

    /// Reads local branches, remote branches, tags, and HEAD state for the Branches panel.
    public func readBranchInventory(in repoURL: URL) async throws -> GitLogBranchInventory {
        guard await isGitRepository(repoURL) else {
            return .empty
        }
        let refOutput = try await runGit(
            [
                "for-each-ref",
                "--format=%(HEAD)%1f%(refname)%1f%(refname:short)%1f%(objectname)",
                "refs/heads",
                "refs/remotes",
                "refs/tags",
            ],
            in: repoURL
        )
        let headRefOut = try? await runGit(["rev-parse", "--abbrev-ref", "HEAD"], in: repoURL)
        let headHashOut = try? await runGit(["rev-parse", "HEAD"], in: repoURL)
        let headRef = headRefOut?.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let headHash = headHashOut?.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return GitLogParser.parseBranchInventory(
            forEachRefOutput: refOutput.stdout,
            headRef: (headRef?.isEmpty == false) ? headRef : nil,
            headHash: (headHash?.isEmpty == false) ? headHash : nil
        )
    }

    /// Delegates path-filtered (and optional grep) commit matching directly to `git log --format=%H -- <paths>`.
    public func matchingCommitHashes(
        in repoURL: URL,
        paths: [String],
        branch: String? = nil
    ) async throws -> Set<String> {
        guard await hasCommitsInRepository(repoURL) else { return [] }
        let cleanedPaths = try paths
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .map { try validateFilePath($0) }
        guard !cleanedPaths.isEmpty else { return [] }

        var args = ["log", "--format=%H"]
        if let branch = branch?.trimmingCharacters(in: .whitespacesAndNewlines), !branch.isEmpty {
            if branch.contains("..") {
                guard !branch.hasPrefix("-"), branch.rangeOfCharacter(from: .controlCharacters) == nil else {
                    throw GitServiceError.invalidOutput("Invalid revision range: \(branch)")
                }
                args.append(branch)
            } else {
                args.append(try validateRevision(branch))
            }
        } else {
            args.append("--all")
        }
        args.append("--")
        args.append(contentsOf: cleanedPaths)

        let output = try await runGit(args, in: repoURL)
        let hashes = output.stdout.split(whereSeparator: \.isNewline).map(String.init)
        return Set(hashes)
    }

    public func currentUserAliases(in repoURL: URL) async -> [String] {
        var aliases: [String] = []
        if let nameOut = try? await runGit(["config", "user.name"], in: repoURL) {
            let trimmed = nameOut.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { aliases.append(trimmed) }
        }
        if let emailOut = try? await runGit(["config", "user.email"], in: repoURL) {
            let trimmed = emailOut.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { aliases.append(trimmed) }
        }
        return aliases
    }

    // MARK: - Revision Context Actions

    public func checkoutRevision(in repoURL: URL, revision: String) async throws {
        let validated = try validateRevision(revision)
        _ = try await runGit(["checkout", validated], in: repoURL, logOutput: true)
    }

    public func createBranchFromCommit(
        in repoURL: URL,
        name: String,
        commitHash: String,
        checkout: Bool = true
    ) async throws {
        let validatedBranch = try validateBranchName(name)
        let validatedHash = try validateRevision(commitHash)
        if checkout {
            _ = try await runGit(["switch", "-c", validatedBranch, validatedHash], in: repoURL, logOutput: true)
        } else {
            _ = try await runGit(["branch", validatedBranch, validatedHash], in: repoURL, logOutput: true)
        }
    }

    public func createTag(
        in repoURL: URL,
        name: String,
        commitHash: String,
        message: String? = nil
    ) async throws {
        let validatedTag = try validateBranchName(name)
        let validatedHash = try validateRevision(commitHash)
        let trimmedMsg = message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmedMsg.isEmpty {
            _ = try await runGit(["tag", validatedTag, validatedHash], in: repoURL, logOutput: true)
        } else {
            _ = try await runGit(["tag", "-a", validatedTag, validatedHash, "-m", trimmedMsg], in: repoURL, logOutput: true)
        }
    }

    public func cherryPick(in repoURL: URL, commitHash: String) async throws {
        let validated = try validateRevision(commitHash)
        _ = try await runGit(["cherry-pick", validated], in: repoURL, logOutput: true)
    }

    public func revertCommit(in repoURL: URL, commitHash: String) async throws {
        let validated = try validateRevision(commitHash)
        _ = try await runGit(["revert", "--no-edit", validated], in: repoURL, logOutput: true)
    }

    public func resetBranch(
        in repoURL: URL,
        to commitHash: String,
        mode: GitResetMode
    ) async throws {
        let validated = try validateRevision(commitHash)
        _ = try await runGit(["reset", mode.gitFlag, validated], in: repoURL, logOutput: true)
    }

    public func diffBetweenCommits(
        in repoURL: URL,
        olderHash: String,
        newerHash: String,
        path: String? = nil
    ) async throws -> String {
        let older = try validateRevision(olderHash)
        let newer = try validateRevision(newerHash)
        var args = ["diff", "--no-color", "-M", older, newer]
        if let path, !path.isEmpty {
            args.append("--")
            args.append(try validateFilePath(path))
        }
        let out = try await runGit(args, in: repoURL)
        return out.stdout
    }

    public func diffCommitWithLocal(
        in repoURL: URL,
        commitHash: String,
        path: String? = nil
    ) async throws -> String {
        let validated = try validateRevision(commitHash)
        var args = ["diff", "--no-color", "-M", validated]
        if let path, !path.isEmpty {
            args.append("--")
            args.append(try validateFilePath(path))
        }
        let out = try await runGit(args, in: repoURL)
        return out.stdout
    }

    // MARK: - Helpers & Validation

    internal func isGitRepository(_ repoURL: URL) async -> Bool {
        guard let out = try? await runGit(["rev-parse", "--is-inside-work-tree"], in: repoURL, acceptedExitCodes: [0, 128]) else {
            return false
        }
        return out.exitCode == 0 && out.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "true"
    }

    private func hasCommitsInRepository(_ repoURL: URL) async -> Bool {
        guard await isGitRepository(repoURL) else { return false }
        guard let out = try? await runGit(["rev-parse", "--verify", "HEAD"], in: repoURL, acceptedExitCodes: [0, 128]) else {
            return false
        }
        return out.exitCode == 0
    }

    func validateRevision(_ revision: String) throws -> String {
        let trimmed = revision.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.hasPrefix("-"),
              !trimmed.contains("\0"),
              trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              trimmed.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw GitServiceError.invalidOutput("Invalid git revision: \(revision)")
        }
        return trimmed
    }

    func validateFilePath(_ path: String) throws -> String {
        guard !path.isEmpty,
              !path.contains("\0"),
              !path.hasPrefix("/") else {
            throw GitServiceError.invalidOutput("Invalid repository file path: \(path)")
        }
        return path
    }
}
