import Foundation
import Testing
@testable import HammertimeCore

@Suite("ProjectStore Revisions & Concurrent Merge")
struct ProjectStoreRevisionTests {
    @Test("Legacy project JSON without storeRevision decodes cleanly with storeRevision == 0")
    func legacyProjectDecodesWithoutStoreRevision() throws {
        let projectID = UUID()
        let wsID = UUID()
        let groupID = UUID()
        let json = """
        {
          "id": "\(projectID.uuidString)",
          "name": "Legacy",
          "updatedAt": "2026-12-01T12:00:00Z",
          "workspaces": [
            {
              "id": "\(wsID.uuidString)",
              "rootPath": "/tmp/legacy-repo",
              "name": "legacy-repo",
              "mainPaneRoot": {
                "tabs": {
                  "_0": {
                    "id": "\(groupID.uuidString)",
                    "tabs": []
                  }
                }
              },
              "activeGroupID": "\(groupID.uuidString)"
            }
          ],
          "isSidebarVisible": true,
          "visibleSections": ["workspaces", "git"],
          "sidebarWidth": 260,
          "sectionHeightRatios": { "workspaces": 0.56, "git": 0.44 }
        }
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(HammertimeProject.self, from: Data(json.utf8))
        #expect(decoded.id == projectID)
        #expect(decoded.storeRevision == 0)
        #expect(decoded.workspaces.count == 1)
    }

    @Test("saveProjectMerged merges concurrent workspaces and saved terminals without overwriting newer disk revision")
    func saveProjectMergedPreservesConcurrentWorkspacesAndTerminals() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("HTProjectStoreMerge-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let store = HammertimeProjectStore(baseDirectory: tempRoot)
        let repoA = tempRoot.appendingPathComponent("gigadude-sdk", isDirectory: true)
        let repoB = tempRoot.appendingPathComponent("hammertime", isDirectory: true)
        try FileManager.default.createDirectory(at: repoA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: repoB, withIntermediateDirectories: true)

        // Initial project saved at revision 1 with repoA only (no terminals)
        let wsA = WorkspaceContext(rootURL: repoA, name: "gigadude-sdk")
        let initialState = AppWorkspaceState(workspaces: [wsA], activeWorkspaceID: wsA.id)
        let projectID = UUID()
        let t0 = Date(timeIntervalSince1970: 1_760_000_000)
        let baseProject = HammertimeProject.snapshot(
            id: projectID,
            name: "19089726",
            appState: initialState,
            sectionHeightRatios: [.workspaces: 0.56, .git: 0.44],
            updatedAt: t0
        )
        let rev1 = try store.saveProjectMerged(baseProject, baseRevision: 0)
        #expect(rev1.storeRevision == 1)

        // Instance B (e.g. Hammertime-Dev) adds repoB with a saved agy terminal AND opens a terminal in repoA -> saves revision 2
        var wsAFromDev = wsA
        let devTermA = TerminalSession(
            title: "agy",
            manualTitle: "треды",
            workingDirectory: repoA,
            detectedAgentKind: .agy,
            detectedResumeSessionID: "80b4351f-1111-2222-3333-444455556666",
            detectedSessionSummary: "Глянь треды в непрочитанных",
            lastInteractedAt: t0.addingTimeInterval(60)
        )
        _ = wsAFromDev.openTerminal(devTermA)

        var wsBFromDev = WorkspaceContext(rootURL: repoB, name: "hammertime")
        let devTermB = TerminalSession(
            title: "agy",
            manualTitle: "исправления",
            workingDirectory: repoB,
            detectedAgentKind: .agy,
            detectedResumeSessionID: "9c8edeaf-1c23-42c7-a466-4403f8eda349",
            lastInteractedAt: t0.addingTimeInterval(60)
        )
        _ = wsBFromDev.openTerminal(devTermB)

        let devState = AppWorkspaceState(workspaces: [wsAFromDev, wsBFromDev], activeWorkspaceID: wsBFromDev.id)
        let devProject = HammertimeProject.snapshot(
            id: projectID,
            name: "19089726",
            appState: devState,
            sectionHeightRatios: [.workspaces: 0.56, .git: 0.44],
            updatedAt: t0.addingTimeInterval(60),
            storeRevision: rev1.storeRevision
        )
        let rev2 = try store.saveProjectMerged(devProject, baseRevision: rev1.storeRevision)
        #expect(rev2.storeRevision == 2)

        // Instance A (still holding stale baseRevision == 1 and only repoA with 0 terminals) saves its layout change
        var staleReleaseState = initialState
        staleReleaseState.sidebarWidth = 290
        let staleReleaseProject = HammertimeProject.snapshot(
            id: projectID,
            name: "19089726",
            appState: staleReleaseState,
            sectionHeightRatios: [.workspaces: 0.56, .git: 0.44],
            updatedAt: t0.addingTimeInterval(30),
            storeRevision: rev1.storeRevision
        )
        let rev3 = try store.saveProjectMerged(staleReleaseProject, baseRevision: rev1.storeRevision)
        #expect(rev3.storeRevision == 3)
        #expect(rev3.sidebarWidth == 290)
        // Must NOT lose repoB or the saved terminals from Dev!
        #expect(rev3.workspaces.count == 2)
        let mergedA = try #require(rev3.workspaces.first { $0.name == "gigadude-sdk" })
        let mergedB = try #require(rev3.workspaces.first { $0.name == "hammertime" })
        #expect(mergedA.mainPaneRoot.allSavedTabs().count == 1)
        #expect(mergedB.mainPaneRoot.allSavedTabs().count == 1)
        #expect(store.loadProjectRevision(id: projectID) == 3)
    }
}

@Suite("SharedUIStateStore")
struct SharedUIStateStoreTests {
    @Test("Round-trip, seedIfNeeded idempotency, and concurrent field updates preserve sibling keys")
    func roundTripSeedAndUpdate() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("HTSharedUIState-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let store = SharedUIStateStore(baseDirectory: tempRoot)
        #expect(store.existsOnDisk() == false)
        #expect(store.load() == SharedUIState())

        // Seed from legacy UserDefaults values
        let seeded = try store.seedIfNeeded {
            SharedUIState(
                collapsedGitSections: ["Stashes"],
                collapsedSidebarSections: [],
                collapsedRadarWorkspaceIDs: ["WS-1"],
                favoriteGitBranches: ["main", "develop"],
                hasCompletedOnboarding: true,
                isOtherSessionsRadarCollapsed: false
            )
        }
        #expect(store.existsOnDisk() == true)
        #expect(seeded.hasCompletedOnboarding == true)
        #expect(seeded.favoriteGitBranches == ["main", "develop"])

        // Second seed must NOT overwrite existing file
        let reseeded = try store.seedIfNeeded {
            SharedUIState(hasCompletedOnboarding: false)
        }
        #expect(reseeded.hasCompletedOnboarding == true)

        // Independent updates from two store instances pointing to same directory
        let devViewOfStore = SharedUIStateStore(baseDirectory: tempRoot)
        try store.update { state in
            state.isOtherSessionsRadarCollapsed = true
        }
        try devViewOfStore.update { state in
            state.collapsedSidebarSections = ["git"]
        }

        let finalState = store.load()
        #expect(finalState.hasCompletedOnboarding == true)
        #expect(finalState.favoriteGitBranches == ["main", "develop"])
        #expect(finalState.isOtherSessionsRadarCollapsed == true)
        #expect(finalState.collapsedSidebarSections == ["git"])
    }
}

@Suite("DevReleaseStoreMigrator")
struct DevReleaseStoreMigratorTests {
    @Test("Merges same-named Dev and Release projects with backup, copies unique projects, preserves legacy dir, and is idempotent")
    func migratesAndMergesLosslesslyWithBackup() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("HTDevMigration-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let sharedDir = tempRoot.appendingPathComponent("Hammertime", isDirectory: true)
        let legacyDevDir = tempRoot.appendingPathComponent("Hammertime-Dev", isDirectory: true)
        let repoHome = tempRoot.appendingPathComponent("home", isDirectory: true)
        let repoWork = tempRoot.appendingPathComponent("gigadude-sdk", isDirectory: true)
        let repoPet = tempRoot.appendingPathComponent("hammertime", isDirectory: true)
        let repoTinode = tempRoot.appendingPathComponent("tinode", isDirectory: true)
        for dir in [sharedDir, legacyDevDir, repoHome, repoWork, repoPet, repoTinode] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        let sharedStore = HammertimeProjectStore(baseDirectory: sharedDir)
        let devStore = HammertimeProjectStore(baseDirectory: legacyDevDir)

        // Release has project "19089726" with [home, gigadude-sdk]
        let releaseProjectID = UUID()
        let releaseState = AppWorkspaceState(
            workspaces: [
                WorkspaceContext(rootURL: repoHome, name: "19089726"),
                WorkspaceContext(rootURL: repoWork, name: "gigadude-sdk"),
            ]
        )
        let releaseProject = HammertimeProject.snapshot(
            id: releaseProjectID,
            name: "19089726",
            appState: releaseState,
            sectionHeightRatios: [.workspaces: 0.56, .git: 0.44]
        )
        try sharedStore.saveProject(releaseProject)
        let releaseWin = WindowSnapshot(projectID: releaseProjectID, frame: nil)
        try sharedStore.saveMultiWindow(MultiWindowState(windows: [releaseWin], activeWindowID: releaseWin.id))

        // Dev has project "19089726" (different UUID!) with [home, hammertime (with saved terminal), tinode] + unique project "Sandbox"
        let devProjectID = UUID()
        var wsPet = WorkspaceContext(rootURL: repoPet, name: "hammertime")
        let savedTerm = TerminalSession(
            title: "agy",
            manualTitle: "фичи",
            workingDirectory: repoPet,
            detectedAgentKind: .agy,
            detectedResumeSessionID: "9c8edeaf-1c23-42c7-a466-4403f8eda349"
        )
        _ = wsPet.openTerminal(savedTerm)
        let devState = AppWorkspaceState(
            workspaces: [
                WorkspaceContext(rootURL: repoHome, name: "19089726"),
                wsPet,
                WorkspaceContext(rootURL: repoTinode, name: "tinode"),
            ]
        )
        let devProject = HammertimeProject.snapshot(
            id: devProjectID,
            name: "19089726",
            appState: devState,
            sectionHeightRatios: [.workspaces: 0.56, .git: 0.44]
        )
        try devStore.saveProject(devProject)

        let uniqueDevID = UUID()
        let uniqueDevProject = HammertimeProject(
            id: uniqueDevID,
            name: "Sandbox",
            workspaces: [SavedWorkspaceSnapshot(workspace: WorkspaceContext(rootURL: repoTinode, name: "tinode"))]
        )
        try devStore.saveProject(uniqueDevProject)

        // Run migration
        let rawReport = try DevReleaseStoreMigrator.migrateIfNeeded(
            sharedBaseDirectory: sharedDir,
            legacyDevBaseDirectory: legacyDevDir
        )
        let report = try #require(rawReport)
        #expect(report.mergedProjectIDs == [releaseProjectID])
        #expect(report.copiedProjectIDs == [uniqueDevID])
        #expect(report.migratedSessionPointer == false)

        // Backup directory exists and contains both snapshots
        let backupURL = URL(fileURLWithPath: report.backupDirectoryPath, isDirectory: true)
        #expect(FileManager.default.fileExists(atPath: backupURL.appendingPathComponent("shared/projects/\(releaseProjectID.uuidString).json").path))
        #expect(FileManager.default.fileExists(atPath: backupURL.appendingPathComponent("legacy-dev/projects/\(devProjectID.uuidString).json").path))

        // Legacy Dev directory is untouched
        #expect(FileManager.default.fileExists(atPath: legacyDevDir.appendingPathComponent("projects/\(devProjectID.uuidString).json").path))

        // Merged Release project now contains all 4 deduplicated workspaces + saved terminal
        let merged = try #require(sharedStore.loadProject(id: releaseProjectID))
        let names = merged.workspaces.map(\.name)
        #expect(names == ["19089726", "gigadude-sdk", "hammertime", "tinode"])
        let mergedPet = try #require(merged.workspaces.first { $0.name == "hammertime" })
        #expect(mergedPet.mainPaneRoot.allSavedTabs().count == 1)

        // Unique Dev project was copied
        #expect(sharedStore.loadProject(id: uniqueDevID)?.name == "Sandbox")

        // Second run is an idempotent no-op
        let secondRun = try DevReleaseStoreMigrator.migrateIfNeeded(
            sharedBaseDirectory: sharedDir,
            legacyDevBaseDirectory: legacyDevDir
        )
        #expect(secondRun == nil)
    }
}
