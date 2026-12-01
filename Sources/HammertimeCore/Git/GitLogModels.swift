import Foundation

public enum GitLogRefKind: String, Sendable, Equatable, Hashable, Codable {
    case head
    case localBranch
    case remoteBranch
    case tag
    case worktree

    public var isBranch: Bool {
        switch self {
        case .head, .localBranch, .remoteBranch, .worktree:
            return true
        case .tag:
            return false
        }
    }

    public var sortPriority: Int {
        switch self {
        case .head: return 0
        case .worktree: return 1
        case .localBranch: return 2
        case .remoteBranch: return 3
        case .tag: return 4
        }
    }
}

public struct GitLogRef: Identifiable, Sendable, Equatable, Hashable, Codable {
    public var id: String { "\(kind.rawValue):\(fullName):\(commitHash)" }
    public let name: String
    public let fullName: String
    public let kind: GitLogRefKind
    public let commitHash: String
    public let isCurrentHead: Bool

    public init(
        name: String,
        fullName: String,
        kind: GitLogRefKind,
        commitHash: String,
        isCurrentHead: Bool = false
    ) {
        self.name = name
        self.fullName = fullName
        self.kind = kind
        self.commitHash = commitHash
        self.isCurrentHead = isCurrentHead
    }
}

public struct GitLogRefGroup: Identifiable, Sendable, Equatable, Hashable {
    public var id: String { "\(kind.rawValue):\(displayName):\(isCombinedLocalRemote)" }
    public let kind: GitLogRefKind
    public let displayName: String
    public let refs: [GitLogRef]
    public let isCombinedLocalRemote: Bool
    public let isCurrentHead: Bool

    public init(
        kind: GitLogRefKind,
        displayName: String,
        refs: [GitLogRef],
        isCombinedLocalRemote: Bool = false,
        isCurrentHead: Bool = false
    ) {
        self.kind = kind
        self.displayName = displayName
        self.refs = refs
        self.isCombinedLocalRemote = isCombinedLocalRemote
        self.isCurrentHead = isCurrentHead
    }
}

public struct GitLogCommit: Identifiable, Sendable, Equatable, Hashable {
    public var id: String { hash }
    public let hash: String
    public let parentHashes: [String]
    public let commitTimestamp: Int64
    public var authorTimestamp: Int64
    public var authorName: String
    public var authorEmail: String
    public var committerName: String
    public var committerEmail: String
    public var subject: String
    public var refs: [GitLogRef]
    public var isMetadataLoaded: Bool

    public var shortHash: String {
        String(hash.prefix(7))
    }

    public init(
        hash: String,
        parentHashes: [String],
        commitTimestamp: Int64,
        authorTimestamp: Int64 = 0,
        authorName: String = "",
        authorEmail: String = "",
        committerName: String = "",
        committerEmail: String = "",
        subject: String = "",
        refs: [GitLogRef] = [],
        isMetadataLoaded: Bool = true
    ) {
        self.hash = hash
        self.parentHashes = parentHashes
        self.commitTimestamp = commitTimestamp
        self.authorTimestamp = authorTimestamp > 0 ? authorTimestamp : commitTimestamp
        self.authorName = authorName
        self.authorEmail = authorEmail
        self.committerName = committerName.isEmpty ? authorName : committerName
        self.committerEmail = committerEmail.isEmpty ? authorEmail : committerEmail
        self.subject = subject
        self.refs = refs
        self.isMetadataLoaded = isMetadataLoaded
    }

    public func applying(metadata: GitLogCommitMetadata) -> GitLogCommit {
        var copy = self
        copy.authorTimestamp = metadata.authorTimestamp
        copy.authorName = metadata.authorName
        copy.authorEmail = metadata.authorEmail
        copy.committerName = metadata.committerName
        copy.committerEmail = metadata.committerEmail
        copy.subject = metadata.subject
        copy.isMetadataLoaded = true
        return copy
    }
}

public struct GitLogCommitMetadata: Sendable, Equatable, Hashable {
    public let hash: String
    public let authorTimestamp: Int64
    public let authorName: String
    public let authorEmail: String
    public let committerName: String
    public let committerEmail: String
    public let subject: String

    public init(
        hash: String,
        authorTimestamp: Int64,
        authorName: String,
        authorEmail: String,
        committerName: String,
        committerEmail: String,
        subject: String
    ) {
        self.hash = hash
        self.authorTimestamp = authorTimestamp
        self.authorName = authorName
        self.authorEmail = authorEmail
        self.committerName = committerName
        self.committerEmail = committerEmail
        self.subject = subject
    }
}

public struct GitLogChangedFile: Identifiable, Sendable, Equatable, Hashable {
    public var id: String { "\(path)|\(originalPath ?? "")|\(kind.rawValue)" }
    public let path: String
    public let originalPath: String?
    public let kind: GitFileChangeKind
    public let additions: Int?
    public let deletions: Int?
    public let sourceCommitHashes: [String]

    public init(
        path: String,
        originalPath: String? = nil,
        kind: GitFileChangeKind,
        additions: Int? = nil,
        deletions: Int? = nil,
        sourceCommitHashes: [String] = []
    ) {
        self.path = path
        self.originalPath = originalPath
        self.kind = kind
        self.additions = additions
        self.deletions = deletions
        self.sourceCommitHashes = sourceCommitHashes
    }

    public var statusCode: String {
        switch kind {
        case .added: return "A"
        case .modified: return "M"
        case .deleted: return "D"
        case .renamed: return "R"
        case .copied: return "C"
        case .typeChanged: return "T"
        case .unmerged: return "U"
        case .untracked: return "?"
        }
    }
}

public struct GitLogCommitDetails: Sendable, Equatable {
    public let hash: String
    public let parentHashes: [String]
    public let subject: String
    public let body: String
    public let authorName: String
    public let authorEmail: String
    public let authorTimestamp: Int64
    public let committerName: String
    public let committerEmail: String
    public let commitTimestamp: Int64
    public let files: [GitLogChangedFile]
    public let parentFileDiffs: [[GitLogChangedFile]]

    public var shortHash: String {
        String(hash.prefix(7))
    }

    public init(
        hash: String,
        parentHashes: [String],
        subject: String,
        body: String,
        authorName: String,
        authorEmail: String,
        authorTimestamp: Int64,
        committerName: String,
        committerEmail: String,
        commitTimestamp: Int64,
        files: [GitLogChangedFile],
        parentFileDiffs: [[GitLogChangedFile]] = []
    ) {
        self.hash = hash
        self.parentHashes = parentHashes
        self.subject = subject
        self.body = body
        self.authorName = authorName
        self.authorEmail = authorEmail
        self.authorTimestamp = authorTimestamp
        self.committerName = committerName
        self.committerEmail = committerEmail
        self.commitTimestamp = commitTimestamp
        self.files = files
        self.parentFileDiffs = parentFileDiffs
    }
}

public struct GitLogFirstBlockResult: Sendable, Equatable {
    public let commits: [GitLogCommit]
    public let hasMore: Bool

    public init(commits: [GitLogCommit], hasMore: Bool) {
        self.commits = commits
        self.hasMore = hasMore
    }
}

public struct GitLogBranchItem: Identifiable, Sendable, Equatable, Hashable {
    public var id: String { "\(kind.rawValue):\(fullName)" }
    public let name: String
    public let fullName: String
    public let kind: GitLogRefKind
    public let commitHash: String
    public let isCurrent: Bool

    public init(
        name: String,
        fullName: String,
        kind: GitLogRefKind,
        commitHash: String,
        isCurrent: Bool = false
    ) {
        self.name = name
        self.fullName = fullName
        self.kind = kind
        self.commitHash = commitHash
        self.isCurrent = isCurrent
    }
}

public struct GitLogBranchInventory: Sendable, Equatable {
    public let headRef: String?
    public let headHash: String?
    public let isDetachedHead: Bool
    public let localBranches: [GitLogBranchItem]
    public let remoteBranches: [GitLogBranchItem]
    public let tags: [GitLogBranchItem]

    public init(
        headRef: String? = nil,
        headHash: String? = nil,
        isDetachedHead: Bool = false,
        localBranches: [GitLogBranchItem] = [],
        remoteBranches: [GitLogBranchItem] = [],
        tags: [GitLogBranchItem] = []
    ) {
        self.headRef = headRef
        self.headHash = headHash
        self.isDetachedHead = isDetachedHead
        self.localBranches = localBranches
        self.remoteBranches = remoteBranches
        self.tags = tags
    }

    public static let empty = GitLogBranchInventory()
}

public struct GitLogBranchTreeNode: Identifiable, Sendable, Equatable, Hashable {
    public let id: String
    public let title: String
    public let fullPath: String
    public let item: GitLogBranchItem?
    public let children: [GitLogBranchTreeNode]

    public var isFolder: Bool { item == nil }

    public init(
        id: String,
        title: String,
        fullPath: String,
        item: GitLogBranchItem? = nil,
        children: [GitLogBranchTreeNode] = []
    ) {
        self.id = id
        self.title = title
        self.fullPath = fullPath
        self.item = item
        self.children = children
    }
}

public enum GitLogGraphMode: String, Sendable, Equatable, CaseIterable, Codable {
    case normal
    case intelliSort
    case firstParent

    public var displayName: String {
        switch self {
        case .normal: return "Standard"
        case .intelliSort: return "IntelliSort"
        case .firstParent: return "First Parent"
        }
    }
}

public enum GitLogDateRange: Sendable, Equatable, Hashable {
    case all
    case last24Hours
    case last7Days
    case last30Days
    case custom(after: Date?, before: Date?)

    public var displayName: String {
        switch self {
        case .all: return "Date"
        case .last24Hours: return "Last 24h"
        case .last7Days: return "Last 7d"
        case .last30Days: return "Last 30d"
        case .custom: return "Custom"
        }
    }

    public func bounds(relativeTo now: Date = Date()) -> (after: Int64?, before: Int64?) {
        switch self {
        case .all:
            return (nil, nil)
        case .last24Hours:
            return (Int64(now.timeIntervalSince1970) - 86_400, nil)
        case .last7Days:
            return (Int64(now.timeIntervalSince1970) - 7 * 86_400, nil)
        case .last30Days:
            return (Int64(now.timeIntervalSince1970) - 30 * 86_400, nil)
        case .custom(let after, let before):
            return (after.map { Int64($0.timeIntervalSince1970) }, before.map { Int64($0.timeIntervalSince1970) })
        }
    }
}

public enum GitLogIsolationScope: String, Sendable, Equatable, CaseIterable, Codable {
    case all
    case worktreesOnly
    case localOnly
}

public struct GitLogFilter: Sendable, Equatable {
    public var text: String
    public var isRegex: Bool
    public var matchCase: Bool
    public var branch: String?
    public var user: String?
    public var currentUserAliases: [String]
    public var dateRange: GitLogDateRange
    public var paths: [String]
    public var graphMode: GitLogGraphMode
    public var isolationScope: GitLogIsolationScope

    public init(
        text: String = "",
        isRegex: Bool = false,
        matchCase: Bool = false,
        branch: String? = nil,
        user: String? = nil,
        currentUserAliases: [String] = [],
        dateRange: GitLogDateRange = .all,
        paths: [String] = [],
        graphMode: GitLogGraphMode = .normal,
        isolationScope: GitLogIsolationScope = .all
    ) {
        self.text = text
        self.isRegex = isRegex
        self.matchCase = matchCase
        self.branch = branch
        self.user = user
        self.currentUserAliases = currentUserAliases
        self.dateRange = dateRange
        self.paths = paths
        self.graphMode = graphMode
        self.isolationScope = isolationScope
    }

    public var isEmpty: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && branch == nil
            && user == nil
            && dateRange == .all
            && paths.isEmpty
            && isolationScope == .all
    }
}

public struct GitLogOverlayNode: Identifiable, Sendable, Equatable, Hashable {
    public let id: String
    public let parentCommitHash: String
    public let branchName: String
    public let title: String
    public let isWorktree: Bool
    public let agentName: String?
    public let agentStatus: AgentSessionStatus?
    public let terminalTabID: UUID?
    public let workspaceID: UUID?
    public let changedFilesCount: Int

    public init(
        id: String,
        parentCommitHash: String,
        branchName: String,
        title: String,
        isWorktree: Bool,
        agentName: String? = nil,
        agentStatus: AgentSessionStatus? = nil,
        terminalTabID: UUID? = nil,
        workspaceID: UUID? = nil,
        changedFilesCount: Int = 0
    ) {
        self.id = id
        self.parentCommitHash = parentCommitHash
        self.branchName = branchName
        self.title = title
        self.isWorktree = isWorktree
        self.agentName = agentName
        self.agentStatus = agentStatus
        self.terminalTabID = terminalTabID
        self.workspaceID = workspaceID
        self.changedFilesCount = changedFilesCount
    }
}

public struct GitLogBranchAnnotation: Sendable, Equatable, Hashable {
    public let branchName: String
    public let isWorktree: Bool
    public let agentName: String?
    public let agentStatus: AgentSessionStatus?
    public let terminalTabID: UUID?
    public let workspaceID: UUID?

    public init(
        branchName: String,
        isWorktree: Bool,
        agentName: String? = nil,
        agentStatus: AgentSessionStatus? = nil,
        terminalTabID: UUID? = nil,
        workspaceID: UUID? = nil
    ) {
        self.branchName = branchName
        self.isWorktree = isWorktree
        self.agentName = agentName
        self.agentStatus = agentStatus
        self.terminalTabID = terminalTabID
        self.workspaceID = workspaceID
    }
}

public enum GitResetMode: String, Sendable, Equatable, CaseIterable {
    case soft
    case mixed
    case hard

    public var gitFlag: String { "--\(rawValue)" }

    public var displayName: String {
        switch self {
        case .soft: return "Soft (keep staged & working tree)"
        case .mixed: return "Mixed (unstage, keep working tree)"
        case .hard: return "Hard (discard all local changes)"
        }
    }
}

public enum GitLogNodePrintType: Sendable, Equatable, Hashable {
    case fill
    case headOutlineAndFill
    case outline
    case wip
}

public enum GitLogEdgeLineStyle: Sendable, Equatable, Hashable {
    case solid
    case dashed
}

public enum GitLogEdgeDirection: Sendable, Equatable, Hashable {
    case up
    case down
}

public struct GitLogNodePrintElement: Sendable, Equatable, Hashable {
    public let rowIndex: Int
    public let positionInCurrentRow: Int
    public let colorId: Int
    public let nodeType: GitLogNodePrintType
    public let isSelected: Bool

    public init(
        rowIndex: Int,
        positionInCurrentRow: Int,
        colorId: Int,
        nodeType: GitLogNodePrintType,
        isSelected: Bool = false
    ) {
        self.rowIndex = rowIndex
        self.positionInCurrentRow = positionInCurrentRow
        self.colorId = colorId
        self.nodeType = nodeType
        self.isSelected = isSelected
    }
}

public struct GitLogEdgePrintElement: Sendable, Equatable, Hashable {
    public let rowIndex: Int
    public let positionInCurrentRow: Int
    public let positionInOtherRow: Int
    public let direction: GitLogEdgeDirection
    public let lineStyle: GitLogEdgeLineStyle
    public let colorId: Int
    public let hasArrow: Bool
    public let isTerminal: Bool
    public let targetRowIndex: Int?
    public let edgeUpNodeIndex: Int
    public let edgeDownNodeIndex: Int
    public let isSelected: Bool

    public init(
        rowIndex: Int,
        positionInCurrentRow: Int,
        positionInOtherRow: Int,
        direction: GitLogEdgeDirection,
        lineStyle: GitLogEdgeLineStyle,
        colorId: Int,
        hasArrow: Bool = false,
        isTerminal: Bool = false,
        targetRowIndex: Int? = nil,
        edgeUpNodeIndex: Int,
        edgeDownNodeIndex: Int,
        isSelected: Bool = false
    ) {
        self.rowIndex = rowIndex
        self.positionInCurrentRow = positionInCurrentRow
        self.positionInOtherRow = positionInOtherRow
        self.direction = direction
        self.lineStyle = lineStyle
        self.colorId = colorId
        self.hasArrow = hasArrow
        self.isTerminal = isTerminal
        self.targetRowIndex = targetRowIndex
        self.edgeUpNodeIndex = edgeUpNodeIndex
        self.edgeDownNodeIndex = edgeDownNodeIndex
        self.isSelected = isSelected
    }
}

public struct GitLogGraphRow: Sendable, Equatable {
    public let rowIndex: Int
    public let commit: GitLogCommit?
    public let overlayNode: GitLogOverlayNode?
    public let nodes: [GitLogNodePrintElement]
    public let edges: [GitLogEdgePrintElement]
    public let maxLaneIndex: Int
    public let isCollapsedFragment: Bool

    public var isOverlayWIP: Bool { overlayNode != nil }
    public var displayHash: String { commit?.hash ?? overlayNode?.id ?? "" }

    public init(
        rowIndex: Int,
        commit: GitLogCommit?,
        overlayNode: GitLogOverlayNode? = nil,
        nodes: [GitLogNodePrintElement],
        edges: [GitLogEdgePrintElement],
        maxLaneIndex: Int,
        isCollapsedFragment: Bool = false
    ) {
        self.rowIndex = rowIndex
        self.commit = commit
        self.overlayNode = overlayNode
        self.nodes = nodes
        self.edges = edges
        self.maxLaneIndex = maxLaneIndex
        self.isCollapsedFragment = isCollapsedFragment
    }
}
