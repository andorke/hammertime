import Foundation

public struct GitWorktreeEntry: Identifiable, Codable, Sendable, Equatable, Hashable {
    public var id: String { path.path }
    public let path: URL
    public let headSHA: String?
    public let branch: String?
    public let isBare: Bool
    public let isDetached: Bool
    public let isLocked: Bool
    public let isPrunable: Bool
    public let isMainCheckout: Bool

    public init(
        path: URL,
        headSHA: String? = nil,
        branch: String? = nil,
        isBare: Bool = false,
        isDetached: Bool = false,
        isLocked: Bool = false,
        isPrunable: Bool = false,
        isMainCheckout: Bool = false
    ) {
        self.path = path.standardizedFileURL
        self.headSHA = headSHA
        self.branch = branch
        self.isBare = isBare
        self.isDetached = isDetached
        self.isLocked = isLocked
        self.isPrunable = isPrunable
        self.isMainCheckout = isMainCheckout
    }
}

public struct WorktreeSessionMetadata: Codable, Sendable, Equatable, Hashable {
    public let worktreePath: URL
    public let branch: String
    public let baseBranch: String
    public let mainRepositoryURL: URL

    public init(
        worktreePath: URL,
        branch: String,
        baseBranch: String,
        mainRepositoryURL: URL
    ) {
        self.worktreePath = worktreePath.standardizedFileURL
        self.branch = branch
        self.baseBranch = baseBranch
        self.mainRepositoryURL = mainRepositoryURL.standardizedFileURL
    }
}

public enum TerminalIsolationMode: Codable, Sendable, Equatable, Hashable {
    case local
    case worktree(WorktreeSessionMetadata)

    public var isWorktree: Bool {
        if case .worktree = self { return true }
        return false
    }

    public var worktreeMetadata: WorktreeSessionMetadata? {
        if case .worktree(let meta) = self { return meta }
        return nil
    }

    public var envValue: String {
        isWorktree ? "worktree" : "local"
    }
}

public enum SidebarIsolationFilter: String, Sendable, Equatable, CaseIterable {
    case all
    case worktree
    case local

    public var displayName: String {
        switch self {
        case .all: return "Все"
        case .worktree: return "WT"
        case .local: return "Local"
        }
    }
}

public struct WorktreePromotionResult: Sendable, Equatable {
    public let metadata: WorktreeSessionMetadata
    public let transferredLocalChanges: Bool

    public init(metadata: WorktreeSessionMetadata, transferredLocalChanges: Bool) {
        self.metadata = metadata
        self.transferredLocalChanges = transferredLocalChanges
    }
}

public struct WorktreeSquashResult: Sendable, Equatable {
    public let targetBranch: String
    public let commitHash: String
    public let removedWorktreePath: URL
    public let deletedBranch: String?

    public init(
        targetBranch: String,
        commitHash: String,
        removedWorktreePath: URL,
        deletedBranch: String?
    ) {
        self.targetBranch = targetBranch
        self.commitHash = commitHash
        self.removedWorktreePath = removedWorktreePath.standardizedFileURL
        self.deletedBranch = deletedBranch
    }
}

public enum WorktreeServiceError: Error, LocalizedError, Sendable, Equatable {
    case notAGitRepository(URL)
    case invalidBranchName(String)
    case unsafePath(String)
    case targetPathExists(URL)
    case branchAlreadyExists(String)
    case dirtyBaseCheckout(URL)
    case dirtyWorktree(URL, Int)
    case mergeConflict([String])
    case nothingToMerge(String)
    case gitCommandFailed(String)

    public var errorDescription: String? {
        switch self {
        case .notAGitRepository(let url):
            return "Directory is not a Git repository: \(url.path)"
        case .invalidBranchName(let name):
            return "Invalid Git branch name: '\(name)'"
        case .unsafePath(let detail):
            return "Refused unsafe worktree path: \(detail)"
        case .targetPathExists(let url):
            return "Target worktree directory already exists: \(url.path)"
        case .branchAlreadyExists(let branch):
            return "Branch '\(branch)' already exists"
        case .dirtyBaseCheckout(let url):
            return "Base repository has uncommitted changes (\(url.lastPathComponent)). Commit or stash them before merging."
        case .dirtyWorktree(let url, let count):
            return "Worktree '\(url.lastPathComponent)' has \(count) uncommitted change(s). Commit them first or enable auto-commit."
        case .mergeConflict(let files):
            let sample = files.prefix(5).joined(separator: ", ")
            return "Squash merge conflicted in \(files.count) file(s): \(sample). Worktree was preserved."
        case .nothingToMerge(let branch):
            return "Branch '\(branch)' has no new changes relative to the base branch."
        case .gitCommandFailed(let message):
            return message
        }
    }
}

public enum GitWorktreePorcelainParser {
    /// Parses `git worktree list --porcelain` output into structured entries.
    public static func parse(_ output: String) -> [GitWorktreeEntry] {
        var entries: [GitWorktreeEntry] = []
        var currentPath: String?
        var headSHA: String?
        var branch: String?
        var isBare = false
        var isDetached = false
        var isLocked = false
        var isPrunable = false

        func flush() {
            guard let path = currentPath, !path.isEmpty else { return }
            entries.append(
                GitWorktreeEntry(
                    path: URL(fileURLWithPath: path),
                    headSHA: headSHA,
                    branch: branch,
                    isBare: isBare,
                    isDetached: isDetached,
                    isLocked: isLocked,
                    isPrunable: isPrunable,
                    isMainCheckout: entries.isEmpty
                )
            )
            currentPath = nil
            headSHA = nil
            branch = nil
            isBare = false
            isDetached = false
            isLocked = false
            isPrunable = false
        }

        let lines = output.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
        for rawLine in lines {
            let line = String(rawLine)
            if line.isEmpty {
                flush()
                continue
            }
            if line.hasPrefix("worktree ") {
                flush()
                currentPath = String(line.dropFirst("worktree ".count))
            } else if line.hasPrefix("HEAD ") {
                headSHA = String(line.dropFirst("HEAD ".count))
            } else if line.hasPrefix("branch ") {
                let rawRef = String(line.dropFirst("branch ".count))
                if rawRef.hasPrefix("refs/heads/") {
                    branch = String(rawRef.dropFirst("refs/heads/".count))
                } else {
                    branch = rawRef
                }
            } else if line == "bare" {
                isBare = true
            } else if line == "detached" {
                isDetached = true
            } else if line == "locked" || line.hasPrefix("locked ") {
                isLocked = true
            } else if line == "prunable" || line.hasPrefix("prunable ") {
                isPrunable = true
            }
        }
        flush()
        return entries
    }
}

public enum WorktreeSlugGenerator {
    /// Converts arbitrary text (repo name, task title, branch) into a safe path slug `[a-z0-9._-]`.
    public static func slug(from raw: String, fallback: String = "session", maxLength: Int = 48) -> String {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var result = ""
        var previousWasDash = false
        for scalar in lower.unicodeScalars {
            let isAllowed = (scalar.value >= 97 && scalar.value <= 122) // a-z
                || (scalar.value >= 48 && scalar.value <= 57) // 0-9
                || scalar == "_" || scalar == "-"
            if isAllowed {
                if scalar == "-" {
                    if !previousWasDash && !result.isEmpty {
                        result.append("-")
                        previousWasDash = true
                    }
                } else {
                    result.unicodeScalars.append(scalar)
                    previousWasDash = false
                }
            } else if !previousWasDash && !result.isEmpty {
                result.append("-")
                previousWasDash = true
            }
            if result.count >= maxLength { break }
        }
        while result.hasSuffix("-") || result.hasPrefix("-") || result.hasPrefix(".") {
            if result.hasSuffix("-") { result.removeLast() }
            if result.hasPrefix("-") || result.hasPrefix(".") { result.removeFirst() }
        }
        if result.isEmpty || result == "." || result == ".." {
            return fallback
        }
        return result
    }

    public static func suggestedBranchName(fromTitle title: String) -> String {
        let s = slug(from: title, fallback: "task", maxLength: 36)
        return "wt/\(s)"
    }
}
