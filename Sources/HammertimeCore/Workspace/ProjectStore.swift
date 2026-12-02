import Foundation

public struct HammertimeProject: Codable, Identifiable, Equatable, Sendable {
    public static let defaultSectionHeightRatios: [String: Double] = [
        SidebarSection.workspaces.rawValue: 0.56,
        SidebarSection.git.rawValue: 0.44,
    ]

    public let id: UUID
    public var name: String
    public var updatedAt: Date
    public var workspaces: [SavedWorkspaceSnapshot]
    public var activeWorkspaceID: UUID?
    public var isSidebarVisible: Bool
    public var visibleSections: [SidebarSection]
    public var sidebarWidth: Double
    public var sectionHeightRatios: [String: Double]
    public var collapsedWorkspaceIDs: [UUID]
    public var stageLayoutMode: MainStageLayoutMode
    public var primarySplitTerminalID: UUID?
    public var secondarySplitTerminalID: UUID?

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case updatedAt
        case workspaces
        case activeWorkspaceID
        case isSidebarVisible
        case visibleSections
        case sidebarWidth
        case sectionHeightRatios
        case collapsedWorkspaceIDs
        case stageLayoutMode
        case primarySplitTerminalID
        case secondarySplitTerminalID
    }

    public init(
        id: UUID = UUID(),
        name: String,
        updatedAt: Date = Date(),
        workspaces: [SavedWorkspaceSnapshot] = [],
        activeWorkspaceID: UUID? = nil,
        isSidebarVisible: Bool = true,
        visibleSections: [SidebarSection] = SidebarSection.activeCases,
        sidebarWidth: Double = 260,
        sectionHeightRatios: [String: Double] = HammertimeProject.defaultSectionHeightRatios,
        collapsedWorkspaceIDs: [UUID] = [],
        stageLayoutMode: MainStageLayoutMode = .terminal,
        primarySplitTerminalID: UUID? = nil,
        secondarySplitTerminalID: UUID? = nil
    ) {
        self.id = id
        self.name = name
        self.updatedAt = updatedAt
        self.workspaces = workspaces
        self.activeWorkspaceID = activeWorkspaceID
        self.isSidebarVisible = isSidebarVisible
        self.visibleSections = visibleSections
        self.sidebarWidth = sidebarWidth
        self.sectionHeightRatios = sectionHeightRatios
        self.collapsedWorkspaceIDs = collapsedWorkspaceIDs
        self.stageLayoutMode = stageLayoutMode
        self.primarySplitTerminalID = primarySplitTerminalID
        self.secondarySplitTerminalID = secondarySplitTerminalID
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        workspaces = try container.decode([SavedWorkspaceSnapshot].self, forKey: .workspaces)
        activeWorkspaceID = try container.decodeIfPresent(UUID.self, forKey: .activeWorkspaceID)
        isSidebarVisible = try container.decode(Bool.self, forKey: .isSidebarVisible)
        visibleSections = try container.decode([SidebarSection].self, forKey: .visibleSections)
        sidebarWidth = try container.decode(Double.self, forKey: .sidebarWidth)
        sectionHeightRatios = try container.decode([String: Double].self, forKey: .sectionHeightRatios)
        collapsedWorkspaceIDs = try container.decodeIfPresent([UUID].self, forKey: .collapsedWorkspaceIDs) ?? []
        stageLayoutMode = try container.decodeIfPresent(MainStageLayoutMode.self, forKey: .stageLayoutMode) ?? .terminal
        primarySplitTerminalID = try container.decodeIfPresent(UUID.self, forKey: .primarySplitTerminalID)
        secondarySplitTerminalID = try container.decodeIfPresent(UUID.self, forKey: .secondarySplitTerminalID)
    }

    public static func snapshot(
        id: UUID = UUID(),
        name: String,
        appState: AppWorkspaceState,
        sectionHeightRatios: [SidebarSection: Double],
        updatedAt: Date = Date()
    ) -> HammertimeProject {
        var encodedRatios: [String: Double] = [:]
        for (section, ratio) in sectionHeightRatios {
            let normalized = section.normalizedActiveSection
            encodedRatios[normalized.rawValue, default: 0] += ratio
        }
        if encodedRatios.isEmpty {
            encodedRatios = defaultSectionHeightRatios
        } else {
            let total = encodedRatios.values.reduce(0, +)
            if total > 0.001 {
                for key in encodedRatios.keys {
                    encodedRatios[key] = (encodedRatios[key] ?? 0) / total
                }
            }
        }

        let normalizedVisible = Set(appState.visibleSections.map(\.normalizedActiveSection))
        let orderedSections = SidebarSection.activeCases.filter { normalizedVisible.contains($0) }
        let orderedCollapsed = appState.workspaces
            .map(\.id)
            .filter { appState.collapsedWorkspaceIDs.contains($0) }
        return HammertimeProject(
            id: id,
            name: name,
            updatedAt: updatedAt,
            workspaces: appState.workspaces.map { SavedWorkspaceSnapshot(workspace: $0) },
            activeWorkspaceID: appState.activeWorkspaceID,
            isSidebarVisible: appState.isSidebarVisible,
            visibleSections: orderedSections.isEmpty ? SidebarSection.activeCases : orderedSections,
            sidebarWidth: appState.sidebarWidth,
            sectionHeightRatios: encodedRatios,
            collapsedWorkspaceIDs: orderedCollapsed,
            stageLayoutMode: appState.stageLayoutMode,
            primarySplitTerminalID: appState.primarySplitTerminalID,
            secondarySplitTerminalID: appState.secondarySplitTerminalID
        )
    }

    public mutating func update(
        from appState: AppWorkspaceState,
        sectionHeightRatios: [SidebarSection: Double],
        updatedAt: Date = Date()
    ) {
        let next = Self.snapshot(
            id: id,
            name: name,
            appState: appState,
            sectionHeightRatios: sectionHeightRatios,
            updatedAt: updatedAt
        )
        self = next
    }

    public func hasSameLayout(as other: HammertimeProject) -> Bool {
        name == other.name
            && workspaces == other.workspaces
            && activeWorkspaceID == other.activeWorkspaceID
            && isSidebarVisible == other.isSidebarVisible
            && visibleSections == other.visibleSections
            && collapsedWorkspaceIDs == other.collapsedWorkspaceIDs
            && stageLayoutMode == other.stageLayoutMode
            && primarySplitTerminalID == other.primarySplitTerminalID
            && secondarySplitTerminalID == other.secondarySplitTerminalID
            && abs(sidebarWidth - other.sidebarWidth) < 0.5
            && Self.ratiosEqual(sectionHeightRatios, other.sectionHeightRatios)
    }

    private static func ratiosEqual(_ lhs: [String: Double], _ rhs: [String: Double]) -> Bool {
        guard lhs.count == rhs.count else { return false }
        for (key, value) in lhs {
            guard let otherValue = rhs[key], abs(value - otherValue) < 0.001 else {
                return false
            }
        }
        return true
    }

    public func restoreAppState() -> (appState: AppWorkspaceState, sectionHeightRatios: [SidebarSection: Double]) {
        let restoredWorkspaces = workspaces.map { $0.toWorkspaceContext() }
        let migratedSections = Set(visibleSections.map(\.normalizedActiveSection))
        let restoredSections = migratedSections.isEmpty ? Set(SidebarSection.activeCases) : migratedSections
        let firstFocused = SidebarSection.activeCases.first { restoredSections.contains($0) } ?? .workspaces

        var appState = AppWorkspaceState(
            workspaces: restoredWorkspaces,
            activeWorkspaceID: activeWorkspaceID,
            isSidebarVisible: isSidebarVisible,
            visibleSections: restoredSections,
            focusedSection: firstFocused,
            sidebarWidth: sidebarWidth,
            collapsedWorkspaceIDs: Set(collapsedWorkspaceIDs)
        )
        let restoredTerminalTabIDs = Set(appState.allTerminalWorks().map(\.tabID))
        if !restoredTerminalTabIDs.isEmpty {
            appState.stageLayoutMode = stageLayoutMode
            if let primary = primarySplitTerminalID, restoredTerminalTabIDs.contains(primary) {
                appState.primarySplitTerminalID = primary
            }
            if let secondary = secondarySplitTerminalID, restoredTerminalTabIDs.contains(secondary) {
                appState.secondarySplitTerminalID = secondary
            }
        }

        var wsRatio: Double = 0
        var hasWs = false
        var gitRatio: Double = 0
        var hasGit = false

        for (rawKey, value) in sectionHeightRatios where value.isFinite && value > 0 {
            guard let section = SidebarSection(rawValue: rawKey) else { continue }
            switch section.normalizedActiveSection {
            case .workspaces:
                wsRatio += value
                hasWs = true
            case .git:
                gitRatio += value
                hasGit = true
            case .terminals:
                wsRatio += value
                hasWs = true
            }
        }

        if !hasWs {
            wsRatio = Self.defaultSectionHeightRatios[SidebarSection.workspaces.rawValue] ?? 0.56
        }
        if !hasGit {
            gitRatio = Self.defaultSectionHeightRatios[SidebarSection.git.rawValue] ?? 0.44
        }

        let total = wsRatio + gitRatio
        let normalizedWs = total > 0.001 ? wsRatio / total : 0.56
        let normalizedGit = total > 0.001 ? gitRatio / total : 0.44

        let restoredRatios: [SidebarSection: Double] = [
            .workspaces: normalizedWs,
            .git: normalizedGit,
        ]

        return (appState, restoredRatios)
    }
}

public struct SavedWorkspaceSnapshot: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public var rootPath: String
    public var name: String
    public var mainPaneRoot: SavedPaneNode
    public var activeGroupID: UUID
    public var recentFilePaths: [String]
    public var preferredIsolationMode: TerminalIsolationMode

    enum CodingKeys: String, CodingKey {
        case id
        case rootPath
        case name
        case mainPaneRoot
        case activeGroupID
        case recentFilePaths
        case preferredIsolationMode
    }

    public init(
        id: UUID,
        rootPath: String,
        name: String,
        mainPaneRoot: SavedPaneNode,
        activeGroupID: UUID,
        recentFilePaths: [String] = [],
        preferredIsolationMode: TerminalIsolationMode = .local
    ) {
        self.id = id
        self.rootPath = rootPath
        self.name = name
        self.mainPaneRoot = mainPaneRoot
        self.activeGroupID = activeGroupID
        self.recentFilePaths = recentFilePaths
        self.preferredIsolationMode = preferredIsolationMode
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        rootPath = try container.decode(String.self, forKey: .rootPath)
        name = try container.decode(String.self, forKey: .name)
        mainPaneRoot = try container.decode(SavedPaneNode.self, forKey: .mainPaneRoot)
        activeGroupID = try container.decode(UUID.self, forKey: .activeGroupID)
        recentFilePaths = try container.decodeIfPresent([String].self, forKey: .recentFilePaths) ?? []
        preferredIsolationMode = try container.decodeIfPresent(TerminalIsolationMode.self, forKey: .preferredIsolationMode) ?? .local
    }

    public init(workspace: WorkspaceContext) {
        self.id = workspace.id
        self.rootPath = workspace.rootURL.standardizedFileURL.path
        self.name = workspace.name
        let collapsedRoot = SavedPaneNode(paneNode: workspace.mainPaneRoot, fallbackGroupID: workspace.activeGroupID)
        self.mainPaneRoot = collapsedRoot
        self.activeGroupID = collapsedRoot.containsGroup(id: workspace.activeGroupID)
            ? workspace.activeGroupID
            : collapsedRoot.firstGroupID
        self.recentFilePaths = workspace.recentFileURLs.map { $0.standardizedFileURL.path }
        let lastWorktreeMode = workspace.terminalTabs().compactMap { tab -> TerminalIsolationMode? in
            if case .terminal(let session) = tab.kind, session.isolationMode.isWorktree {
                return session.isolationMode
            }
            return nil
        }.last
        self.preferredIsolationMode = lastWorktreeMode ?? .local
    }

    public func toWorkspaceContext() -> WorkspaceContext {
        let safePath = rootPath.isEmpty ? FileManager.default.homeDirectoryForCurrentUser.path : rootPath
        let rootURL = URL(fileURLWithPath: safePath).standardizedFileURL
        let collapsedSavedRoot = mainPaneRoot.collapsingEmptyBranches(fallbackGroupID: activeGroupID)
        let restoredPaneRoot = collapsedSavedRoot.toMainPaneNode(workspaceRoot: rootURL)
        let resolvedActiveGroupID = collapsedSavedRoot.containsGroup(id: activeGroupID)
            ? activeGroupID
            : collapsedSavedRoot.firstGroupID
        let recentURLs = recentFilePaths
            .filter { !$0.isEmpty }
            .map { URL(fileURLWithPath: $0).standardizedFileURL }

        return WorkspaceContext(
            id: id,
            rootURL: rootURL,
            name: name,
            mainPaneRoot: restoredPaneRoot,
            activeGroupID: resolvedActiveGroupID,
            recentFileURLs: recentURLs
        )
    }
}

public indirect enum SavedPaneNode: Codable, Equatable, Sendable {
    case tabs(SavedTabGroup)
    case split(axis: TerminalSplitAxis, ratio: Double, first: SavedPaneNode, second: SavedPaneNode)

    public init(paneNode: MainPaneNode) {
        self.init(paneNode: paneNode, fallbackGroupID: nil)
    }

    init(paneNode: MainPaneNode, fallbackGroupID: UUID?) {
        let raw = Self.makeRaw(paneNode: paneNode)
        self = raw.collapsingEmptyBranches(fallbackGroupID: fallbackGroupID)
    }

    private static func makeRaw(paneNode: MainPaneNode) -> SavedPaneNode {
        switch paneNode {
        case .tabs(let group):
            return .tabs(SavedTabGroup(group: group))
        case .split(let axis, let ratio, let first, let second):
            return .split(
                axis: axis,
                ratio: ratio,
                first: makeRaw(paneNode: first),
                second: makeRaw(paneNode: second)
            )
        }
    }

    var firstGroupID: UUID {
        switch self {
        case .tabs(let group):
            return group.id
        case .split(_, _, let first, _):
            return first.firstGroupID
        }
    }

    func containsGroup(id: UUID) -> Bool {
        switch self {
        case .tabs(let group):
            return group.id == id
        case .split(_, _, let first, let second):
            return first.containsGroup(id: id) || second.containsGroup(id: id)
        }
    }

    func collapsingEmptyBranches(fallbackGroupID: UUID? = nil) -> SavedPaneNode {
        if let pruned = prunedNonEmpty() {
            return pruned
        }
        return .tabs(SavedTabGroup(id: fallbackGroupID ?? firstGroupID, tabs: [], activeTabID: nil))
    }

    private func prunedNonEmpty() -> SavedPaneNode? {
        switch self {
        case .tabs(let group):
            return group.tabs.isEmpty ? nil : .tabs(group)
        case .split(let axis, let ratio, let first, let second):
            let prunedFirst = first.prunedNonEmpty()
            let prunedSecond = second.prunedNonEmpty()
            switch (prunedFirst, prunedSecond) {
            case (.some(let lhs), .some(let rhs)):
                return .split(axis: axis, ratio: ratio, first: lhs, second: rhs)
            case (.some(let only), .none), (.none, .some(let only)):
                return only
            case (.none, .none):
                return nil
            }
        }
    }

    public func toMainPaneNode(workspaceRoot: URL) -> MainPaneNode {
        switch collapsingEmptyBranches() {
        case .tabs(let group):
            return .tabs(group.toMainTabGroup(workspaceRoot: workspaceRoot))
        case .split(let axis, let ratio, let first, let second):
            return .split(
                axis: axis,
                ratio: min(max(ratio, 0.1), 0.9),
                first: first.toMainPaneNode(workspaceRoot: workspaceRoot),
                second: second.toMainPaneNode(workspaceRoot: workspaceRoot)
            )
        }
    }
}

public struct SavedTabGroup: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public var tabs: [SavedTabItem]
    public var activeTabID: UUID?

    public init(id: UUID, tabs: [SavedTabItem], activeTabID: UUID?) {
        self.id = id
        self.tabs = tabs
        if let activeTabID, tabs.contains(where: { $0.id == activeTabID }) {
            self.activeTabID = activeTabID
        } else {
            self.activeTabID = tabs.first?.id
        }
    }

    public init(group: MainTabGroup) {
        let savedTabs = group.tabs.compactMap { SavedTabItem(tab: $0) }
        self.id = group.id
        self.tabs = savedTabs
        if let activeTabID = group.activeTabID, savedTabs.contains(where: { $0.id == activeTabID }) {
            self.activeTabID = activeTabID
        } else {
            self.activeTabID = savedTabs.first?.id
        }
    }

    public func toMainTabGroup(workspaceRoot: URL) -> MainTabGroup {
        let restoredTabs = tabs.map { $0.toMainTabItem(workspaceRoot: workspaceRoot) }
        let resolvedActiveID: UUID?
        if let activeTabID, restoredTabs.contains(where: { $0.id == activeTabID }) {
            resolvedActiveID = activeTabID
        } else {
            resolvedActiveID = restoredTabs.first?.id
        }
        return MainTabGroup(id: id, tabs: restoredTabs, activeTabID: resolvedActiveID)
    }
}

public struct SavedTerminalSession: Codable, Equatable, Sendable {
    public var sessionID: UUID
    public var title: String
    public var manualTitle: String?
    public var workingDirectoryPath: String
    public var isolationMode: TerminalIsolationMode
    public var agentKind: RadarAgentKind?
    public var resumeSessionID: String?
    public var lastSummary: String?
    public var lastActiveAt: Date?

    public init(
        sessionID: UUID = UUID(),
        title: String,
        manualTitle: String? = nil,
        workingDirectoryPath: String,
        isolationMode: TerminalIsolationMode = .local,
        agentKind: RadarAgentKind? = nil,
        resumeSessionID: String? = nil,
        lastSummary: String? = nil,
        lastActiveAt: Date? = nil
    ) {
        self.sessionID = sessionID
        self.title = title
        self.manualTitle = manualTitle
        self.workingDirectoryPath = workingDirectoryPath
        self.isolationMode = isolationMode
        self.agentKind = agentKind
        self.resumeSessionID = resumeSessionID
        self.lastSummary = lastSummary
        self.lastActiveAt = lastActiveAt
    }

    public static func == (lhs: SavedTerminalSession, rhs: SavedTerminalSession) -> Bool {
        lhs.sessionID == rhs.sessionID
            && lhs.title == rhs.title
            && lhs.manualTitle == rhs.manualTitle
            && lhs.workingDirectoryPath == rhs.workingDirectoryPath
            && lhs.isolationMode == rhs.isolationMode
            && lhs.agentKind == rhs.agentKind
            && lhs.resumeSessionID == rhs.resumeSessionID
            && lhs.lastSummary == rhs.lastSummary
    }
}

public struct SavedTabItem: Codable, Identifiable, Equatable, Sendable {
    public enum Kind: Codable, Equatable, Sendable {
        case file(path: String)
        case projectTree
        case diff(path: String, staged: Bool)
        case terminal(SavedTerminalSession)
    }

    public let id: UUID
    public var title: String
    public var kind: Kind
    public var isPinned: Bool

    public init(
        id: UUID = UUID(),
        title: String,
        kind: Kind,
        isPinned: Bool = false
    ) {
        self.id = id
        self.title = title
        self.kind = kind
        self.isPinned = isPinned
    }

    public init?(tab: MainTabItem) {
        switch tab.kind {
        case .file:
            guard let path = tab.fileURL?.standardizedFileURL.path else { return nil }
            self.id = tab.id
            self.title = tab.title
            self.kind = .file(path: path)
            self.isPinned = tab.isPinned
        case .projectTree:
            self.id = tab.id
            self.title = tab.title
            self.kind = .projectTree
            self.isPinned = tab.isPinned
        case .diff(let staged):
            guard let path = tab.fileURL?.standardizedFileURL.path else { return nil }
            self.id = tab.id
            self.title = tab.title
            self.kind = .diff(path: path, staged: staged)
            self.isPinned = tab.isPinned
        case .terminal(let session):
            let savedDirPath = session.pendingRestore?.savedWorkingDirectoryPath
                ?? session.workingDirectory.standardizedFileURL.path
            let savedAgent = session.pendingRestore?.agentKind ?? session.detectedAgentKind
            let savedResumeID = session.pendingRestore?.resumeSessionID ?? session.detectedResumeSessionID
            let savedSummary = session.pendingRestore?.lastSummary
                ?? session.detectedSessionSummary
                ?? session.agentState.currentTask
            let saved = SavedTerminalSession(
                sessionID: session.id,
                title: session.title,
                manualTitle: session.manualTitle,
                workingDirectoryPath: savedDirPath,
                isolationMode: session.isolationMode,
                agentKind: savedAgent,
                resumeSessionID: savedResumeID,
                lastSummary: savedSummary,
                lastActiveAt: session.lastInteractedAt ?? session.agentState.updatedAt
            )
            self.id = tab.id
            self.title = tab.title
            self.kind = .terminal(saved)
            self.isPinned = tab.isPinned
        }
    }

    public func toMainTabItem(workspaceRoot: URL) -> MainTabItem {
        switch kind {
        case .file(let path):
            let url = URL(fileURLWithPath: path).standardizedFileURL
            return MainTabItem(
                id: id,
                title: title,
                fileURL: url,
                kind: .file(),
                isPinned: isPinned
            )
        case .projectTree:
            return MainTabItem(
                id: id,
                title: title,
                fileURL: workspaceRoot.standardizedFileURL,
                kind: .projectTree,
                isPinned: isPinned
            )
        case .diff(let path, let staged):
            let url = URL(fileURLWithPath: path).standardizedFileURL
            return MainTabItem(
                id: id,
                title: title,
                fileURL: url,
                kind: .diff(staged: staged),
                isPinned: isPinned
            )
        case .terminal(let saved):
            let fm = FileManager.default
            var isDir: ObjCBool = false
            let savedDirExists = !saved.workingDirectoryPath.isEmpty
                && fm.fileExists(atPath: saved.workingDirectoryPath, isDirectory: &isDir)
                && isDir.boolValue

            let effectiveIsolation: TerminalIsolationMode
            let effectiveDir: URL
            let missingDir: Bool

            if case .worktree(let meta) = saved.isolationMode {
                var wtIsDir: ObjCBool = false
                let wtExists = fm.fileExists(atPath: meta.worktreePath.path, isDirectory: &wtIsDir) && wtIsDir.boolValue
                if wtExists {
                    effectiveIsolation = .worktree(meta)
                    effectiveDir = savedDirExists
                        ? URL(fileURLWithPath: saved.workingDirectoryPath).standardizedFileURL
                        : meta.worktreePath.standardizedFileURL
                    missingDir = false
                } else {
                    effectiveIsolation = .local
                    effectiveDir = workspaceRoot.standardizedFileURL
                    missingDir = true
                }
            } else if savedDirExists {
                effectiveIsolation = .local
                effectiveDir = URL(fileURLWithPath: saved.workingDirectoryPath).standardizedFileURL
                missingDir = false
            } else {
                effectiveIsolation = .local
                effectiveDir = workspaceRoot.standardizedFileURL
                missingDir = true
            }

            let validatedResumeID = saved.resumeSessionID.flatMap {
                SessionRadarResumeCommandBuilder.isValidSessionID($0) ? $0 : nil
            }
            let restoreDescriptor = TerminalRestoreDescriptor(
                agentKind: saved.agentKind,
                resumeSessionID: validatedResumeID,
                lastSummary: saved.lastSummary,
                savedWorkingDirectoryPath: saved.workingDirectoryPath,
                missingSavedDirectory: missingDir
            )
            let session = TerminalSession(
                id: saved.sessionID,
                title: saved.title,
                manualTitle: saved.manualTitle,
                workingDirectory: effectiveDir,
                isolationMode: effectiveIsolation,
                detectedAgentKind: saved.agentKind,
                detectedResumeSessionID: validatedResumeID,
                detectedSessionSummary: saved.lastSummary,
                pendingRestore: restoreDescriptor,
                lastInteractedAt: saved.lastActiveAt
            )
            return MainTabItem(
                id: id,
                title: title,
                kind: .terminal(session),
                isPinned: isPinned
            )
        }
    }
}

public struct WindowFrame: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

public struct WindowSnapshot: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public var projectID: UUID
    public var frame: WindowFrame?

    public init(
        id: UUID = UUID(),
        projectID: UUID,
        frame: WindowFrame? = nil
    ) {
        self.id = id
        self.projectID = projectID
        self.frame = frame
    }
}

public struct MultiWindowState: Codable, Equatable, Sendable {
    public static let currentVersion = 2

    public var version: Int
    public var windows: [WindowSnapshot]
    public var activeWindowID: UUID?

    public init(
        version: Int = MultiWindowState.currentVersion,
        windows: [WindowSnapshot] = [],
        activeWindowID: UUID? = nil
    ) {
        self.version = version
        self.windows = windows
        if let activeWindowID, windows.contains(where: { $0.id == activeWindowID }) {
            self.activeWindowID = activeWindowID
        } else {
            self.activeWindowID = windows.first?.id
        }
    }
}

public final class HammertimeProjectStore: Sendable {
    private struct SessionPointer: Codable, Equatable {
        var lastProjectID: UUID?
    }

    public let baseDirectory: URL

    public var projectsDirectory: URL {
        baseDirectory.appendingPathComponent("projects", isDirectory: true)
    }

    public var sessionFileURL: URL {
        baseDirectory.appendingPathComponent("session.json", isDirectory: false)
    }

    public convenience init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        self.init(baseDirectory: appSupport.appendingPathComponent("Hammertime", isDirectory: true))
    }

    public init(baseDirectory: URL) {
        self.baseDirectory = baseDirectory.standardizedFileURL
    }

    public func listProjects() -> [HammertimeProject] {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: projectsDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let decoder = Self.makeDecoder()
        var projects: [HammertimeProject] = []
        for url in urls where url.pathExtension == "json" {
            guard let data = try? Data(contentsOf: url),
                  let project = try? decoder.decode(HammertimeProject.self, from: data)
            else {
                continue
            }
            projects.append(project)
        }

        return projects.sorted {
            if $0.updatedAt != $1.updatedAt {
                return $0.updatedAt > $1.updatedAt
            }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    public func loadProject(id: UUID) -> HammertimeProject? {
        let url = projectFileURL(for: id)
        guard let data = try? Data(contentsOf: url) else {
            return nil
        }
        return try? Self.makeDecoder().decode(HammertimeProject.self, from: data)
    }

    public func saveProject(_ project: HammertimeProject) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: projectsDirectory, withIntermediateDirectories: true)
        let data = try Self.makeEncoder().encode(project)
        try data.write(to: projectFileURL(for: project.id), options: .atomic)
    }

    public func deleteProject(id: UUID) throws {
        let fm = FileManager.default
        let url = projectFileURL(for: id)
        if fm.fileExists(atPath: url.path) {
            try fm.removeItem(at: url)
        }
        if let data = try? Data(contentsOf: sessionFileURL),
           let multiWindow = try? Self.makeDecoder().decode(MultiWindowState.self, from: data) {
            let remaining = multiWindow.windows.filter { $0.projectID != id }
            if remaining.count != multiWindow.windows.count {
                let updated = MultiWindowState(
                    version: multiWindow.version,
                    windows: remaining,
                    activeWindowID: multiWindow.activeWindowID
                )
                try saveMultiWindow(updated)
            }
        } else if let pointer = readSessionPointer(), pointer.lastProjectID == id {
            try setLastProjectID(nil)
        }
    }

    public func loadLastProject() -> HammertimeProject? {
        if let multiWindow = loadMultiWindow() {
            let activeWindow = multiWindow.windows.first { $0.id == multiWindow.activeWindowID }
                ?? multiWindow.windows.first
            guard let projectID = activeWindow?.projectID else {
                return nil
            }
            return loadProject(id: projectID)
        }
        return nil
    }

    public func setLastProjectID(_ id: UUID?) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        let data = try Self.makeEncoder().encode(SessionPointer(lastProjectID: id))
        try data.write(to: sessionFileURL, options: .atomic)
    }

    public func saveMultiWindow(_ state: MultiWindowState) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        let data = try Self.makeEncoder().encode(state)
        try data.write(to: sessionFileURL, options: .atomic)
    }

    public func loadMultiWindow() -> MultiWindowState? {
        guard let data = try? Data(contentsOf: sessionFileURL) else {
            return nil
        }
        let decoder = Self.makeDecoder()
        if let state = try? decoder.decode(MultiWindowState.self, from: data) {
            return state
        }
        if let pointer = try? decoder.decode(SessionPointer.self, from: data),
           let lastProjectID = pointer.lastProjectID {
            let window = WindowSnapshot(projectID: lastProjectID, frame: nil)
            return MultiWindowState(windows: [window], activeWindowID: window.id)
        }
        return nil
    }

    private func projectFileURL(for id: UUID) -> URL {
        projectsDirectory.appendingPathComponent("\(id.uuidString).json", isDirectory: false)
    }

    private func readSessionPointer() -> SessionPointer? {
        guard let data = try? Data(contentsOf: sessionFileURL) else {
            return nil
        }
        return try? Self.makeDecoder().decode(SessionPointer.self, from: data)
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
