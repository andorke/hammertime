import Foundation

public struct DevReleaseMigrationReport: Codable, Equatable, Sendable {
    public let migratedAt: Date
    public let backupDirectoryPath: String
    public let mergedProjectIDs: [UUID]
    public let copiedProjectIDs: [UUID]
    public let migratedSessionPointer: Bool

    public init(
        migratedAt: Date,
        backupDirectoryPath: String,
        mergedProjectIDs: [UUID],
        copiedProjectIDs: [UUID],
        migratedSessionPointer: Bool
    ) {
        self.migratedAt = migratedAt
        self.backupDirectoryPath = backupDirectoryPath
        self.mergedProjectIDs = mergedProjectIDs
        self.copiedProjectIDs = copiedProjectIDs
        self.migratedSessionPointer = migratedSessionPointer
    }
}

/// Non-destructive, idempotent one-time migrator merging legacy `Hammertime-Dev` state
/// into the shared `Hammertime` Application Support directory with a full timestamped backup.
public enum DevReleaseStoreMigrator {
    public static let markerFileName = "migrated-from-dev-v1.json"

    @discardableResult
    public static func migrateIfNeeded(
        sharedBaseDirectory: URL,
        legacyDevBaseDirectory: URL,
        now: Date = Date()
    ) throws -> DevReleaseMigrationReport? {
        let sharedDir = sharedBaseDirectory.standardizedFileURL
        let legacyDir = legacyDevBaseDirectory.standardizedFileURL
        guard FileTreeOperations.resolvedPathForContainment(sharedDir)
                != FileTreeOperations.resolvedPathForContainment(legacyDir) else {
            return nil
        }

        let fm = FileManager.default
        guard fm.fileExists(atPath: legacyDir.path) else {
            return nil
        }

        let legacyStore = HammertimeProjectStore(baseDirectory: legacyDir)
        let legacyProjects = legacyStore.listProjects()
        let legacySession = legacyStore.loadMultiWindow()
        guard !legacyProjects.isEmpty || legacySession != nil else {
            return nil
        }

        return try StoreFileLock.withExclusiveLock(in: sharedDir) {
            let markerURL = sharedDir.appendingPathComponent(markerFileName, isDirectory: false)
            if fm.fileExists(atPath: markerURL.path) {
                return nil
            }

            let backupDir = try createBackup(
                sharedDir: sharedDir,
                legacyDir: legacyDir,
                now: now
            )

            let sharedStore = HammertimeProjectStore(baseDirectory: sharedDir)
            var sharedProjects = sharedStore.listProjects()
            var sharedByID: [UUID: HammertimeProject] = Dictionary(uniqueKeysWithValues: sharedProjects.map { ($0.id, $0) })
            var sharedByName: [String: UUID] = [:]
            for project in sharedProjects {
                let normalized = normalizedProjectName(project.name)
                if !normalized.isEmpty, sharedByName[normalized] == nil {
                    sharedByName[normalized] = project.id
                }
            }

            var remappedProjectIDs: [UUID: UUID] = [:]
            var mergedProjectIDs: [UUID] = []
            var copiedProjectIDs: [UUID] = []

            for devProject in legacyProjects {
                if let existing = sharedByID[devProject.id] {
                    let merged = HammertimeProject.mergingForMigration(into: existing, from: devProject)
                    try sharedStore.saveProject(merged)
                    sharedByID[merged.id] = merged
                    if !mergedProjectIDs.contains(merged.id) {
                        mergedProjectIDs.append(merged.id)
                    }
                } else {
                    let normalized = normalizedProjectName(devProject.name)
                    if !normalized.isEmpty,
                       let targetID = sharedByName[normalized],
                       let existing = sharedByID[targetID] {
                        let merged = HammertimeProject.mergingForMigration(into: existing, from: devProject)
                        try sharedStore.saveProject(merged)
                        sharedByID[merged.id] = merged
                        remappedProjectIDs[devProject.id] = merged.id
                        if !mergedProjectIDs.contains(merged.id) {
                            mergedProjectIDs.append(merged.id)
                        }
                    } else {
                        var copied = devProject
                        copied.storeRevision = max(1, copied.storeRevision)
                        try sharedStore.saveProject(copied)
                        sharedByID[copied.id] = copied
                        if !normalized.isEmpty, sharedByName[normalized] == nil {
                            sharedByName[normalized] = copied.id
                        }
                        copiedProjectIDs.append(copied.id)
                    }
                }
            }
            sharedProjects = Array(sharedByID.values)

            var migratedSessionPointer = false
            if sharedStore.loadMultiWindow() == nil, let legacySession, !legacySession.windows.isEmpty {
                let validIDs = Set(sharedProjects.map(\.id))
                let remappedWindows: [WindowSnapshot] = legacySession.windows.compactMap { win in
                    let targetID = remappedProjectIDs[win.projectID] ?? win.projectID
                    guard validIDs.contains(targetID) else { return nil }
                    return WindowSnapshot(id: win.id, projectID: targetID, frame: win.frame)
                }
                if !remappedWindows.isEmpty {
                    let nextSession = MultiWindowState(
                        version: MultiWindowState.currentVersion,
                        windows: remappedWindows,
                        activeWindowID: legacySession.activeWindowID
                    )
                    try sharedStore.saveMultiWindow(nextSession)
                    migratedSessionPointer = true
                }
            }

            let report = DevReleaseMigrationReport(
                migratedAt: now,
                backupDirectoryPath: backupDir.path,
                mergedProjectIDs: mergedProjectIDs,
                copiedProjectIDs: copiedProjectIDs,
                migratedSessionPointer: migratedSessionPointer
            )
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(report)
            try data.write(to: markerURL, options: .atomic)
            return report
        }
    }

    private static func createBackup(
        sharedDir: URL,
        legacyDir: URL,
        now: Date
    ) throws -> URL {
        let fm = FileManager.default
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: now)

        let backupsRoot = sharedDir.appendingPathComponent("backups", isDirectory: true)
        var backupDir = backupsRoot.appendingPathComponent("pre-dev-merge-\(stamp)", isDirectory: true)
        if fm.fileExists(atPath: backupDir.path) {
            backupDir = backupsRoot.appendingPathComponent("pre-dev-merge-\(stamp)-\(UUID().uuidString.prefix(6))", isDirectory: true)
        }

        let sharedSnapshotDir = backupDir.appendingPathComponent("shared", isDirectory: true)
        let legacySnapshotDir = backupDir.appendingPathComponent("legacy-dev", isDirectory: true)
        try fm.createDirectory(at: sharedSnapshotDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: legacySnapshotDir, withIntermediateDirectories: true)

        copyStoreArtifacts(from: sharedDir, to: sharedSnapshotDir)
        copyStoreArtifacts(from: legacyDir, to: legacySnapshotDir)
        return backupDir
    }

    private static func copyStoreArtifacts(from sourceDir: URL, to destDir: URL) {
        let fm = FileManager.default
        for item in ["projects", "session.json", "ui-state.json"] {
            let src = sourceDir.appendingPathComponent(item)
            guard fm.fileExists(atPath: src.path) else { continue }
            let dst = destDir.appendingPathComponent(item)
            try? fm.copyItem(at: src, to: dst)
        }
    }

    private static func normalizedProjectName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
