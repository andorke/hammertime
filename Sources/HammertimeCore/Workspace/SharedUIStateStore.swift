import Foundation

public struct SharedUIState: Codable, Equatable, Sendable {
    public var collapsedGitSections: [String]
    public var collapsedSidebarSections: [String]
    public var collapsedRadarWorkspaceIDs: [String]
    public var favoriteGitBranches: [String]
    public var hasCompletedOnboarding: Bool
    public var isOtherSessionsRadarCollapsed: Bool
    public var updatedAt: Date?

    enum CodingKeys: String, CodingKey {
        case collapsedGitSections
        case collapsedSidebarSections
        case collapsedRadarWorkspaceIDs
        case favoriteGitBranches
        case hasCompletedOnboarding
        case isOtherSessionsRadarCollapsed
        case updatedAt
    }

    public init(
        collapsedGitSections: [String] = [],
        collapsedSidebarSections: [String] = [],
        collapsedRadarWorkspaceIDs: [String] = [],
        favoriteGitBranches: [String] = [],
        hasCompletedOnboarding: Bool = false,
        isOtherSessionsRadarCollapsed: Bool = false,
        updatedAt: Date? = nil
    ) {
        self.collapsedGitSections = collapsedGitSections
        self.collapsedSidebarSections = collapsedSidebarSections
        self.collapsedRadarWorkspaceIDs = collapsedRadarWorkspaceIDs
        self.favoriteGitBranches = favoriteGitBranches
        self.hasCompletedOnboarding = hasCompletedOnboarding
        self.isOtherSessionsRadarCollapsed = isOtherSessionsRadarCollapsed
        self.updatedAt = updatedAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        collapsedGitSections = try container.decodeIfPresent([String].self, forKey: .collapsedGitSections) ?? []
        collapsedSidebarSections = try container.decodeIfPresent([String].self, forKey: .collapsedSidebarSections) ?? []
        collapsedRadarWorkspaceIDs = try container.decodeIfPresent([String].self, forKey: .collapsedRadarWorkspaceIDs) ?? []
        favoriteGitBranches = try container.decodeIfPresent([String].self, forKey: .favoriteGitBranches) ?? []
        hasCompletedOnboarding = try container.decodeIfPresent(Bool.self, forKey: .hasCompletedOnboarding) ?? false
        isOtherSessionsRadarCollapsed = try container.decodeIfPresent(Bool.self, forKey: .isOtherSessionsRadarCollapsed) ?? false
        updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt)
    }
}

/// Bundle-independent shared UI preference store (`ui-state.json`) so Dev and Release
/// share collapsed sections, radar visibility, favorite Git Log branches, and onboarding state.
public final class SharedUIStateStore: Sendable {
    private final class CacheBox: @unchecked Sendable {
        private let lock = NSLock()
        private var cachedState: SharedUIState?

        func get() -> SharedUIState? {
            lock.lock()
            defer { lock.unlock() }
            return cachedState
        }

        func set(_ state: SharedUIState) {
            lock.lock()
            cachedState = state
            lock.unlock()
        }
    }

    public let baseDirectory: URL
    private let cache = CacheBox()

    public var fileURL: URL {
        baseDirectory.appendingPathComponent("ui-state.json", isDirectory: false)
    }

    public convenience init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        self.init(baseDirectory: appSupport.appendingPathComponent("Hammertime", isDirectory: true))
    }

    public init(baseDirectory: URL) {
        self.baseDirectory = baseDirectory.standardizedFileURL
    }

    public func existsOnDisk() -> Bool {
        FileManager.default.fileExists(atPath: fileURL.path)
    }

    /// Zero-I/O hot-path read for frequent UI renders; populated lazily on first access and
    /// kept coherent by `update(_:)`, `seedIfNeeded(_:)`, `load()`, and `reloadFromDisk()`.
    public func cachedLoad() -> SharedUIState {
        if let existing = cache.get() {
            return existing
        }
        return load()
    }

    /// Forces a fresh read from disk (e.g. on app activation to pick up peer Dev/Release edits)
    /// and updates the in-memory cache.
    @discardableResult
    public func reloadFromDisk() -> SharedUIState {
        load()
    }

    public func load() -> SharedUIState {
        guard existsOnDisk() else {
            let empty = SharedUIState()
            cache.set(empty)
            return empty
        }
        let state = (try? StoreFileLock.withExclusiveLock(in: baseDirectory) {
            loadUnlocked()
        }) ?? loadUnlocked()
        cache.set(state)
        return state
    }

    /// One-time migration seed from legacy `UserDefaults`: writes initial state only if `ui-state.json`
    /// does not exist yet on disk, otherwise preserves and returns the existing shared state.
    @discardableResult
    public func seedIfNeeded(_ buildInitial: () -> SharedUIState) throws -> SharedUIState {
        let state = try StoreFileLock.withExclusiveLock(in: baseDirectory) {
            if FileManager.default.fileExists(atPath: fileURL.path) {
                return loadUnlocked()
            }
            var initial = buildInitial()
            initial.updatedAt = initial.updatedAt ?? Date()
            try saveUnlocked(initial)
            return initial
        }
        cache.set(state)
        return state
    }

    /// Reads the latest `ui-state.json` under exclusive file lock, applies `mutate`, and writes atomically.
    @discardableResult
    public func update(_ mutate: (inout SharedUIState) -> Void) throws -> SharedUIState {
        let state = try StoreFileLock.withExclusiveLock(in: baseDirectory) {
            var state = loadUnlocked()
            mutate(&state)
            state.updatedAt = Date()
            try saveUnlocked(state)
            return state
        }
        cache.set(state)
        return state
    }

    private func loadUnlocked() -> SharedUIState {
        guard let data = try? Data(contentsOf: fileURL),
              let state = try? Self.makeDecoder().decode(SharedUIState.self, from: data) else {
            return SharedUIState()
        }
        return state
    }

    private func saveUnlocked(_ state: SharedUIState) throws {
        try FileManager.default.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        let data = try Self.makeEncoder().encode(state)
        try data.write(to: fileURL, options: .atomic)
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
