import Foundation
import Testing
@testable import HammertimeCore

@Suite("ProjectStore")
struct ProjectStoreTests {
    @Test("Save and load multi-workspace project strips terminals and preserves non-terminal tabs, splits, active IDs, and ratios")
    func saveAndLoadMultiWorkspaceStripsTerminals() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("HammertimeProjectStoreTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let store = HammertimeProjectStore(baseDirectory: tempRoot)

        let repoA = tempRoot.appendingPathComponent("repo-a", isDirectory: true)
        let repoB = tempRoot.appendingPathComponent("repo-b", isDirectory: true)
        let missingFile = repoA.appendingPathComponent("MissingButGraceful.swift")

        var wsA = WorkspaceContext(rootURL: repoA, name: "Repo A")
        let treeTabA = wsA.openProjectTree()
        let fileTabA = wsA.openFile(missingFile)
        let termSessionA = TerminalSession(title: "zsh 1", workingDirectory: repoA)
        let termTabA = wsA.openTerminal(termSessionA)
        // Active tab in primary group of wsA is currently the terminal tab!
        #expect(wsA.activeGroup?.activeTabID == termTabA.id)

        // Split wsA right with a diff tab and a terminal tab
        let diffTabA = MainTabItem(fileURL: repoA.appendingPathComponent("Change.swift"), kind: .diff(staged: true))
        let splitGroupA = wsA.splitGroup(axis: .vertical, newTab: diffTabA, ratio: 0.4)
        let termSessionA2 = TerminalSession(title: "claude", workingDirectory: repoA, initialCommand: "claude")
        wsA.openTerminal(termSessionA2, inGroup: splitGroupA)
        wsA.selectTab(id: diffTabA.id, inGroup: splitGroupA)

        // Workspace B has only a terminal tab in one split side and a file tab in the other
        var wsB = WorkspaceContext(rootURL: repoB, name: "Repo B")
        let termOnlyGroupB = wsB.activeGroupID
        let termSessionB = TerminalSession(title: "zsh", workingDirectory: repoB)
        wsB.openTerminal(termSessionB, inGroup: termOnlyGroupB)
        let fileTabB = MainTabItem(fileURL: repoB.appendingPathComponent("README.md"), kind: .file())
        let splitGroupB = wsB.splitGroup(axis: .horizontal, newTab: fileTabB, ratio: 0.65)

        let state = AppWorkspaceState(
            workspaces: [wsA, wsB],
            activeWorkspaceID: wsB.id,
            isSidebarVisible: false,
            visibleSections: [.workspaces, .git],
            focusedSection: .git,
            sidebarWidth: 312,
            collapsedWorkspaceIDs: [wsA.id]
        )
        let ratios: [SidebarSection: Double] = [
            .workspaces: 0.2,
            .terminals: 0.3,
            .git: 0.5,
        ]

        let projectID = UUID()
        let savedDate = Date(timeIntervalSince1970: 1_700_000_000)
        let project = HammertimeProject.snapshot(
            id: projectID,
            name: "Work Project",
            appState: state,
            sectionHeightRatios: ratios,
            updatedAt: savedDate
        )

        try store.saveProject(project)
        let loaded = try #require(store.loadProject(id: projectID))
        #expect(loaded == project)

        let restored = loaded.restoreAppState()
        let restoredState = restored.appState
        #expect(restoredState.workspaces.count == 2)
        #expect(restoredState.activeWorkspaceID == wsB.id)
        #expect(restoredState.isSidebarVisible == false)
        #expect(restoredState.visibleSections == [.workspaces, .git])
        #expect(restoredState.collapsedWorkspaceIDs == [wsA.id])
        #expect(restoredState.sidebarWidth == 312)
        // Legacy `.terminals` (0.3) folds into `.workspaces` (0.2) -> 0.5 / 0.5 with `.git`
        #expect(abs((restored.sectionHeightRatios[.workspaces] ?? 0) - 0.5) < 0.001)
        #expect(abs((restored.sectionHeightRatios[.git] ?? 0) - 0.5) < 0.001)
        #expect(restored.sectionHeightRatios[.terminals] == nil)

        // Verify zero terminal tabs exist anywhere
        #expect(restoredState.allTerminalWorks().isEmpty)

        // Verify wsA split structure & fallback activeTabID
        let restoredWsA = restoredState.workspaces[0]
        #expect(restoredWsA.id == wsA.id)
        #expect(restoredWsA.activeGroupID == splitGroupA)
        guard case .split(let axisA, let ratioA, let firstA, let secondA) = restoredWsA.mainPaneRoot else {
            Issue.record("Expected split root in restored wsA")
            return
        }
        #expect(axisA == .vertical)
        #expect(ratioA == 0.4)
        guard case .tabs(let g1) = firstA, case .tabs(let g2) = secondA else {
            Issue.record("Expected leaf groups in restored wsA")
            return
        }
        #expect(g1.tabs.map(\.id) == [treeTabA.id, fileTabA.id])
        // Active tab in g1 was terminal, so it must fall back to the first remaining tab
        #expect(g1.activeTabID == treeTabA.id)
        #expect(g1.tabs[1].fileURL == missingFile.standardizedFileURL)

        #expect(g2.id == splitGroupA)
        #expect(g2.tabs.map(\.id) == [diffTabA.id])
        #expect(g2.tabs[0].kind == .diff(staged: true))
        #expect(g2.activeTabID == diffTabA.id)

        // Verify wsB split structure: terminal-only branch is collapsed so only the file-tab group remains
        let restoredWsB = restoredState.workspaces[1]
        #expect(restoredWsB.activeGroupID == splitGroupB)
        guard case .tabs(let bg) = restoredWsB.mainPaneRoot else {
            Issue.record("Expected collapsed single tab group in restored wsB, got \(restoredWsB.mainPaneRoot)")
            return
        }
        #expect(bg.id == splitGroupB)
        #expect(bg.tabs.map(\.id) == [fileTabB.id])
        #expect(bg.activeTabID == fileTabB.id)
    }

    @Test("HammertimeProject collapses terminal-only split branch when saving and restoring layout")
    func collapsesTerminalOnlySplitBranch() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("HammertimeProjectStoreCollapse-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let repoA = tempRoot.appendingPathComponent("repo-a", isDirectory: true)
        let repoB = tempRoot.appendingPathComponent("repo-b", isDirectory: true)

        // Workspace A: file tab on left, terminal-only split on right; activeGroupID is the terminal-only group
        var wsA = WorkspaceContext(rootURL: repoA, name: "Repo A")
        let leftGroupA = wsA.activeGroupID
        let fileTabA = wsA.openFile(repoA.appendingPathComponent("App.swift"))
        let termTabA = MainTabItem(
            title: "zsh",
            kind: .terminal(TerminalSession(title: "zsh", workingDirectory: repoA))
        )
        let rightTermGroupA = wsA.splitGroup(axis: .vertical, newTab: termTabA, ratio: 0.5)
        #expect(wsA.activeGroupID == rightTermGroupA)

        // Workspace B: terminal-only tabs in BOTH sides of a split -> should collapse to a single empty root group
        var wsB = WorkspaceContext(rootURL: repoB, name: "Repo B")
        wsB.openTerminal(TerminalSession(title: "zsh 1", workingDirectory: repoB))
        let termTabB2 = MainTabItem(
            title: "zsh 2",
            kind: .terminal(TerminalSession(title: "zsh 2", workingDirectory: repoB))
        )
        wsB.splitGroup(axis: .horizontal, newTab: termTabB2, ratio: 0.5)

        let state = AppWorkspaceState(workspaces: [wsA, wsB], activeWorkspaceID: wsA.id)
        let project = HammertimeProject.snapshot(
            name: "Collapse Test",
            appState: state,
            sectionHeightRatios: [:]
        )

        // Saved snapshot itself must already be collapsed
        guard case .tabs(let savedGroupA) = project.workspaces[0].mainPaneRoot else {
            Issue.record("Expected collapsed saved root for wsA, got \(project.workspaces[0].mainPaneRoot)")
            return
        }
        #expect(savedGroupA.id == leftGroupA)
        #expect(savedGroupA.tabs.map(\.id) == [fileTabA.id])
        #expect(project.workspaces[0].activeGroupID == leftGroupA)

        guard case .tabs(let savedGroupB) = project.workspaces[1].mainPaneRoot else {
            Issue.record("Expected single empty saved root group for wsB, got \(project.workspaces[1].mainPaneRoot)")
            return
        }
        #expect(savedGroupB.tabs.isEmpty)
        #expect(savedGroupB.activeTabID == nil)

        // Restoring also produces collapsed layout
        let restored = project.restoreAppState().appState
        guard case .tabs(let restoredGroupA) = restored.workspaces[0].mainPaneRoot else {
            Issue.record("Expected collapsed restored root for wsA")
            return
        }
        #expect(restoredGroupA.id == leftGroupA)
        #expect(restoredGroupA.tabs.map(\.id) == [fileTabA.id])
        #expect(restored.workspaces[0].activeGroupID == leftGroupA)

        guard case .tabs(let restoredGroupB) = restored.workspaces[1].mainPaneRoot else {
            Issue.record("Expected single empty restored root group for wsB")
            return
        }
        #expect(restoredGroupB.tabs.isEmpty)

        // Legacy saved layout containing a split with an empty branch collapses on restore
        let legacyEmptyGroup = SavedTabGroup(id: UUID(), tabs: [], activeTabID: nil)
        let legacyFileGroup = SavedTabGroup(
            id: UUID(),
            tabs: [SavedTabItem(title: "Main.swift", kind: .file(path: repoA.appendingPathComponent("Main.swift").path))],
            activeTabID: nil
        )
        let legacyWorkspace = SavedWorkspaceSnapshot(
            id: UUID(),
            rootPath: repoA.path,
            name: "Legacy",
            mainPaneRoot: .split(axis: .vertical, ratio: 0.5, first: .tabs(legacyEmptyGroup), second: .tabs(legacyFileGroup)),
            activeGroupID: legacyEmptyGroup.id
        )
        let restoredLegacy = legacyWorkspace.toWorkspaceContext()
        guard case .tabs(let restoredLegacyGroup) = restoredLegacy.mainPaneRoot else {
            Issue.record("Expected legacy empty split branch to collapse on restore")
            return
        }
        #expect(restoredLegacyGroup.id == legacyFileGroup.id)
        #expect(restoredLegacy.activeGroupID == legacyFileGroup.id)
    }

    @Test("listProjects sorts by updatedAt descending, loadLastProject tracks session, and deleteProject removes project")
    func listLoadLastAndDeleteProject() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("HammertimeProjectStoreLifecycle-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let store = HammertimeProjectStore(baseDirectory: tempRoot)
        #expect(store.listProjects().isEmpty)
        #expect(store.loadLastProject() == nil)

        let older = HammertimeProject(
            id: UUID(),
            name: "Older",
            updatedAt: Date(timeIntervalSince1970: 1000)
        )
        let newer = HammertimeProject(
            id: UUID(),
            name: "Newer",
            updatedAt: Date(timeIntervalSince1970: 2000)
        )
        let middle = HammertimeProject(
            id: UUID(),
            name: "Middle",
            updatedAt: Date(timeIntervalSince1970: 1500)
        )

        try store.saveProject(older)
        try store.saveProject(newer)
        try store.saveProject(middle)

        let listed = store.listProjects()
        #expect(listed.map(\.id) == [newer.id, middle.id, older.id])

        try store.setLastProjectID(middle.id)
        #expect(store.loadLastProject()?.id == middle.id)

        try store.deleteProject(id: middle.id)
        #expect(store.loadProject(id: middle.id) == nil)
        #expect(store.loadLastProject() == nil)
        #expect(store.listProjects().map(\.id) == [newer.id, older.id])
    }

    @Test("Legacy JSON without collapsedWorkspaceIDs and with terminals section migrates cleanly")
    func legacyProjectMigration() throws {
        let projectID = UUID()
        let wsID = UUID()
        let groupID = UUID()
        let legacyJSON = """
        {
          "id": "\(projectID.uuidString)",
          "name": "Legacy Project",
          "updatedAt": "2026-01-01T00:00:00Z",
          "workspaces": [
            {
              "id": "\(wsID.uuidString)",
              "rootPath": "/tmp/legacy-repo",
              "name": "legacy-repo",
              "mainPaneRoot": { "tabs": { "_0": { "id": "\(groupID.uuidString)", "tabs": [] } } },
              "activeGroupID": "\(groupID.uuidString)",
              "recentFilePaths": []
            }
          ],
          "activeWorkspaceID": "\(wsID.uuidString)",
          "isSidebarVisible": true,
          "visibleSections": ["terminals", "git"],
          "sidebarWidth": 280,
          "sectionHeightRatios": {
            "workspaces": 0.25,
            "terminals": 0.35,
            "git": 0.40
          }
        }
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(HammertimeProject.self, from: Data(legacyJSON.utf8))
        #expect(decoded.collapsedWorkspaceIDs.isEmpty)

        let restored = decoded.restoreAppState()
        #expect(restored.appState.visibleSections == [.workspaces, .git])
        #expect(restored.appState.collapsedWorkspaceIDs.isEmpty)
        #expect(abs((restored.sectionHeightRatios[.workspaces] ?? 0) - 0.60) < 0.001)
        #expect(abs((restored.sectionHeightRatios[.git] ?? 0) - 0.40) < 0.001)

        // Focus terminal inside collapsed workspace auto-expands the pod
        var state = restored.appState
        state.toggleWorkspaceCollapsed(wsID)
        #expect(state.collapsedWorkspaceIDs.contains(wsID))
        var termTabID: UUID!
        state.updateWorkspace(id: wsID) { ws in
            termTabID = ws.openTerminal(TerminalSession(title: "zsh", workingDirectory: ws.rootURL)).id
        }
        state.focusTerminal(tabID: termTabID, in: wsID)
        #expect(!state.collapsedWorkspaceIDs.contains(wsID))
    }
}
