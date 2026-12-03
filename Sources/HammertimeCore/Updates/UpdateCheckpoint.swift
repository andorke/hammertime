import Foundation

/// A change detector, not an authentication hash. Includes the original UTF-8
/// text length and a deterministic FNV-1a checksum; no filesystem writes.
public struct EditorContentFingerprint: Codable, Equatable, Sendable {
    public var byteCount: Int
    public var checksum: UInt64

    public init(text: String) {
        byteCount = text.utf8.count
        checksum = text.utf8.reduce(14_695_981_039_346_656_037) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }
    }
}

public struct EditorBufferCheckpoint: Codable, Equatable, Sendable {
    public var tabID: UUID
    public var filePath: String
    public var encoding: String
    public var dirtyText: String?
    public var baseFingerprint: EditorContentFingerprint?
    public var selectionLocation: Int
    public var selectionLength: Int
    public var scrollX: Double
    public var scrollY: Double

    public init(tabID: UUID, filePath: String, encoding: String = "utf-8", dirtyText: String?,
                baseFingerprint: EditorContentFingerprint?, selectionLocation: Int, selectionLength: Int,
                scrollX: Double, scrollY: Double) {
        self.tabID = tabID
        self.filePath = filePath
        self.encoding = encoding
        self.dirtyText = dirtyText
        self.baseFingerprint = baseFingerprint
        self.selectionLocation = selectionLocation
        self.selectionLength = selectionLength
        self.scrollX = scrollX
        self.scrollY = scrollY
    }

    public func conflicts(with diskText: String?) -> Bool {
        guard dirtyText != nil else { return false }
        guard let diskText, let baseFingerprint else { return true }
        return EditorContentFingerprint(text: diskText) != baseFingerprint
    }
}

public struct UpdateWindowCheckpoint: Codable, Equatable, Sendable {
    public var window: WindowSnapshot
    public var project: HammertimeProject
    public var editors: [EditorBufferCheckpoint]
    public var focusedTabID: UUID?
    public var focusedLeafID: UUID?
    public var placeholderLeafIDs: Set<UUID>
    public var gitLogMode: String
    public var rightStageVisible: Bool

    public init(window: WindowSnapshot, project: HammertimeProject, editors: [EditorBufferCheckpoint] = [],
                focusedTabID: UUID? = nil, focusedLeafID: UUID? = nil, placeholderLeafIDs: Set<UUID> = [],
                gitLogMode: String = "collapsed", rightStageVisible: Bool = false) {
        self.window = window
        self.project = project
        self.editors = editors
        self.focusedTabID = focusedTabID
        self.focusedLeafID = focusedLeafID
        self.placeholderLeafIDs = placeholderLeafIDs
        self.gitLogMode = gitLogMode
        self.rightStageVisible = rightStageVisible
    }
}

public struct UpdateTerminalCheckpoint: Codable, Equatable, Sendable {
    public var reference: PersistentTerminalReference
    public var shell: TerminalProcessIdentity
    public var wasAttached: Bool

    public init(reference: PersistentTerminalReference, shell: TerminalProcessIdentity, wasAttached: Bool) {
        self.reference = reference
        self.shell = shell
        self.wasAttached = wasAttached
    }
}

public struct UpdateCheckpoint: Codable, Equatable, Sendable {
    public static let currentVersion = 1
    public var formatVersion: Int = Self.currentVersion
    public var transactionID: UUID
    public var sourceBuild: String
    public var targetBuild: String
    public var sourceOwner: PersistentTerminalOwner
    public var handoffToken: UUID
    public var createdAt: Date
    public var windows: [UpdateWindowCheckpoint]
    public var activeWindowID: UUID?
    public var terminals: [UpdateTerminalCheckpoint]

    public init(transactionID: UUID, sourceBuild: String, targetBuild: String, sourceOwner: PersistentTerminalOwner,
                handoffToken: UUID = UUID(), createdAt: Date = Date(), windows: [UpdateWindowCheckpoint],
                activeWindowID: UUID? = nil, terminals: [UpdateTerminalCheckpoint] = []) {
        self.transactionID = transactionID
        self.sourceBuild = sourceBuild
        self.targetBuild = targetBuild
        self.sourceOwner = sourceOwner
        self.handoffToken = handoffToken
        self.createdAt = createdAt
        self.windows = windows
        self.activeWindowID = activeWindowID
        self.terminals = terminals
    }

    public func validate() throws {
        guard formatVersion == Self.currentVersion, !sourceBuild.isEmpty, !targetBuild.isEmpty,
              windows.count <= 64, terminals.count <= 1024,
              Set(windows.map(\.window.id)).count == windows.count,
              Set(terminals.map(\.reference)).count == terminals.count else {
            throw PersistentTerminalError.incompatible("Несовместимый снимок обновления.")
        }
        for window in windows {
            guard window.window.projectID == window.project.id, window.editors.count <= 512,
                  Set(window.editors.map(\.tabID)).count == window.editors.count else {
                throw PersistentTerminalError.invalidReference
            }
            for editor in window.editors {
                guard editor.encoding == "utf-8", editor.filePath.hasPrefix("/"), !editor.filePath.utf8.contains(0),
                      editor.selectionLocation >= 0, editor.selectionLength >= 0,
                      editor.scrollX.isFinite, editor.scrollY.isFinite,
                      (editor.dirtyText?.utf8.count ?? 0) <= 16_777_216 else {
                    throw PersistentTerminalError.incompatible("Редакторский буфер не помещается в снимок обновления.")
                }
            }
        }
    }
}
