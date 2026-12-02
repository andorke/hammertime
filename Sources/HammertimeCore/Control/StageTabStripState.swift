import Foundation

public enum StageTabSubMode: String, Sendable, Equatable, Codable {
    case diff
    case source
}

public enum StageTabEntryKind: Sendable, Equatable {
    case diffSource(
        fileURL: URL,
        staged: Bool,
        isUntracked: Bool,
        isReadOnly: Bool,
        subMode: StageTabSubMode
    )
    case projectTree(workspaceID: UUID?, rootURL: URL)
    case preview(target: StageTarget)
}

public struct StageTabEntry: Identifiable, Sendable, Equatable {
    public let id: UUID
    public var title: String
    public var kind: StageTabEntryKind

    public init(id: UUID = UUID(), title: String, kind: StageTabEntryKind) {
        self.id = id
        self.title = title
        self.kind = kind
    }

    public var fileURL: URL? {
        switch kind {
        case .diffSource(let fileURL, _, _, _, _):
            return fileURL
        case .projectTree(_, let rootURL):
            return rootURL
        case .preview(.localFile(let fileURL)):
            return fileURL
        case .preview(.webURL):
            return nil
        }
    }

    public var isPreview: Bool {
        if case .preview = kind { return true }
        return false
    }

    var deduplicationKey: String {
        switch kind {
        case .diffSource(let fileURL, let staged, _, let isReadOnly, _):
            let resolved = fileURL.standardizedFileURL.resolvingSymlinksInPath().path
            if isReadOnly && title.contains("@") {
                return "commit-diff::\(resolved)::\(title)"
            }
            return "file::\(resolved)::\(staged ? "staged" : "worktree")"
        case .projectTree(let workspaceID, let rootURL):
            if let workspaceID {
                return "tree::\(workspaceID.uuidString)"
            }
            return "tree::\(rootURL.standardizedFileURL.resolvingSymlinksInPath().path)"
        case .preview(let target):
            switch target {
            case .webURL(let url):
                return "preview-web::\(url.absoluteString)"
            case .localFile(let url):
                return "preview-file::\(url.standardizedFileURL.resolvingSymlinksInPath().path)"
            }
        }
    }
}

public struct StageTabStripState: Sendable, Equatable {
    public private(set) var tabs: [StageTabEntry]
    public private(set) var activeTabID: UUID?

    public init(tabs: [StageTabEntry] = [], activeTabID: UUID? = nil) {
        self.tabs = tabs
        if let activeTabID, tabs.contains(where: { $0.id == activeTabID }) {
            self.activeTabID = activeTabID
        } else {
            self.activeTabID = tabs.first?.id
        }
    }

    public var activeTab: StageTabEntry? {
        guard let activeTabID else { return nil }
        return tabs.first { $0.id == activeTabID }
    }

    public var hasPreviewTab: Bool {
        tabs.contains { $0.isPreview }
    }

    @discardableResult
    public mutating func openOrUpdate(title: String, kind: StageTabEntryKind) -> StageTabEntry {
        let candidate = StageTabEntry(title: title, kind: kind)
        let key = candidate.deduplicationKey

        if let index = tabs.firstIndex(where: { $0.deduplicationKey == key }) {
            let existingID = tabs[index].id
            let updated = StageTabEntry(id: existingID, title: title, kind: kind)
            tabs[index] = updated
            activeTabID = existingID
            return updated
        }

        tabs.append(candidate)
        activeTabID = candidate.id
        return candidate
    }

    @discardableResult
    public mutating func select(id: UUID) -> Bool {
        guard tabs.contains(where: { $0.id == id }) else { return false }
        activeTabID = id
        return true
    }

    @discardableResult
    public mutating func setSubMode(_ subMode: StageTabSubMode, forTabID id: UUID) -> Bool {
        guard let index = tabs.firstIndex(where: { $0.id == id }),
              case .diffSource(let fileURL, let staged, let isUntracked, let isReadOnly, _) = tabs[index].kind else {
            return false
        }
        tabs[index].kind = .diffSource(
            fileURL: fileURL,
            staged: staged,
            isUntracked: isUntracked,
            isReadOnly: isReadOnly,
            subMode: subMode
        )
        return true
    }

    @discardableResult
    public mutating func close(id: UUID) -> Bool {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return false }
        tabs.remove(at: index)
        if activeTabID == id {
            if tabs.isEmpty {
                activeTabID = nil
            } else {
                let nextIndex = min(index, tabs.count - 1)
                activeTabID = tabs[nextIndex].id
            }
        }
        return true
    }

    public mutating func closeOthers(keeping id: UUID) {
        guard let kept = tabs.first(where: { $0.id == id }) else { return }
        tabs = [kept]
        activeTabID = kept.id
    }

    public mutating func closeAll() {
        tabs.removeAll()
        activeTabID = nil
    }
}
