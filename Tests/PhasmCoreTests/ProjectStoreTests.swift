import Foundation
import Testing
@testable import PhasmCore

@Suite("ProjectStore")
struct ProjectStoreTests {
    @Test("Save and load multi-workspace project strips terminals and preserves non-terminal tabs, splits, active IDs, and ratios")
    func saveAndLoadMultiWorkspaceStripsTerminals() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("PhasmProjectStoreTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let store = PhasmProjectStore(baseDirectory: tempRoot)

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
            sidebarWidth: 312
        )
        let ratios: [SidebarSection: Double] = [
            .workspaces: 0.2,
            .terminals: 0.3,
            .git: 0.5,
        ]

        let projectID = UUID()
        let savedDate = Date(timeIntervalSince1970: 1_700_000_000)
        let project = PhasmProject.snapshot(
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
        #expect(restoredState.sidebarWidth == 312)
        #expect(restored.sectionHeightRatios[.workspaces] == 0.2)
        #expect(restored.sectionHeightRatios[.terminals] == 0.3)
        #expect(restored.sectionHeightRatios[.git] == 0.5)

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

        // Verify wsB split structure: terminal-only group is preserved as empty with activeTabID == nil
        let restoredWsB = restoredState.workspaces[1]
        #expect(restoredWsB.activeGroupID == splitGroupB)
        guard case .split(let axisB, let ratioB, let firstB, let secondB) = restoredWsB.mainPaneRoot else {
            Issue.record("Expected split root in restored wsB")
            return
        }
        #expect(axisB == .horizontal)
        #expect(ratioB == 0.65)
        guard case .tabs(let bg1) = firstB, case .tabs(let bg2) = secondB else {
            Issue.record("Expected leaf groups in restored wsB")
            return
        }
        #expect(bg1.id == termOnlyGroupB)
        #expect(bg1.tabs.isEmpty)
        #expect(bg1.activeTabID == nil)
        #expect(bg2.id == splitGroupB)
        #expect(bg2.tabs.map(\.id) == [fileTabB.id])
        #expect(bg2.activeTabID == fileTabB.id)
    }

    @Test("listProjects sorts by updatedAt descending, loadLastProject tracks session, and deleteProject removes project")
    func listLoadLastAndDeleteProject() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("PhasmProjectStoreLifecycle-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let store = PhasmProjectStore(baseDirectory: tempRoot)
        #expect(store.listProjects().isEmpty)
        #expect(store.loadLastProject() == nil)

        let older = PhasmProject(
            id: UUID(),
            name: "Older",
            updatedAt: Date(timeIntervalSince1970: 1000)
        )
        let newer = PhasmProject(
            id: UUID(),
            name: "Newer",
            updatedAt: Date(timeIntervalSince1970: 2000)
        )
        let middle = PhasmProject(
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
}
