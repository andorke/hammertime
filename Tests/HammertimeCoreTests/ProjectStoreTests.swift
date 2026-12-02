import Foundation
import Testing
@testable import HammertimeCore

@Suite("ProjectStore")
struct ProjectStoreTests {
    @Test("Save and load multi-workspace project preserves terminals, worktrees, resume metadata, Split layout, and non-terminal tabs")
    func saveAndLoadMultiWorkspacePreservesTerminalsAndSplitLayout() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("HammertimeProjectStoreTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let store = HammertimeProjectStore(baseDirectory: tempRoot)

        let repoA = tempRoot.appendingPathComponent("repo-a", isDirectory: true)
        let repoB = tempRoot.appendingPathComponent("repo-b", isDirectory: true)
        let wtDir = tempRoot.appendingPathComponent("wt-feature", isDirectory: true)
        try FileManager.default.createDirectory(at: repoA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: repoB, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: wtDir, withIntermediateDirectories: true)
        let missingFile = repoA.appendingPathComponent("MissingButGraceful.swift")

        var wsA = WorkspaceContext(rootURL: repoA, name: "Repo A")
        let treeTabA = wsA.openProjectTree()
        let fileTabA = wsA.openFile(missingFile)
        let termSessionA = TerminalSession(
            title: "agy",
            manualTitle: "исправления",
            workingDirectory: repoA,
            detectedAgentKind: .agy,
            detectedResumeSessionID: "9c8edeaf-1c23-42c7-a466-4403f8eda349",
            detectedSessionSummary: "Фикс сплита"
        )
        let termTabA = wsA.openTerminal(termSessionA)
        #expect(wsA.activeGroup?.activeTabID == termTabA.id)

        // Split wsA right with a diff tab and a worktree terminal tab
        let diffTabA = MainTabItem(fileURL: repoA.appendingPathComponent("Change.swift"), kind: .diff(staged: true))
        let splitGroupA = wsA.splitGroup(axis: .vertical, newTab: diffTabA, ratio: 0.4)
        let wtMeta = WorktreeSessionMetadata(worktreePath: wtDir, branch: "wt/feature", baseBranch: "main", mainRepositoryURL: repoA)
        let termSessionA2 = TerminalSession(
            title: "codex",
            manualTitle: "фичи",
            workingDirectory: wtDir,
            isolationMode: .worktree(wtMeta),
            detectedAgentKind: .codex,
            detectedResumeSessionID: "01a1f40f-1917-78c3-8c89-8eb2dc632a7c"
        )
        let termTabA2 = wsA.openTerminal(termSessionA2, inGroup: splitGroupA)
        wsA.selectTab(id: diffTabA.id, inGroup: splitGroupA)

        var wsB = WorkspaceContext(rootURL: repoB, name: "Repo B")
        let termOnlyGroupB = wsB.activeGroupID
        let termSessionB = TerminalSession(title: "zsh", workingDirectory: repoB)
        let termTabB = wsB.openTerminal(termSessionB, inGroup: termOnlyGroupB)
        let fileTabB = MainTabItem(fileURL: repoB.appendingPathComponent("README.md"), kind: .file())
        let splitGroupB = wsB.splitGroup(axis: .horizontal, newTab: fileTabB, ratio: 0.65)

        var state = AppWorkspaceState(
            workspaces: [wsA, wsB],
            activeWorkspaceID: wsB.id,
            isSidebarVisible: false,
            visibleSections: [.workspaces, .git],
            focusedSection: .git,
            sidebarWidth: 312,
            collapsedWorkspaceIDs: [wsA.id]
        )
        state.stageLayoutMode = .split
        state.primarySplitTerminalID = termTabA.id
        state.secondarySplitTerminalID = termTabA2.id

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
        #expect(restoredState.stageLayoutMode == .split)
        #expect(restoredState.primarySplitTerminalID == termTabA.id)
        #expect(restoredState.secondarySplitTerminalID == termTabA2.id)
        #expect(abs((restored.sectionHeightRatios[.workspaces] ?? 0) - 0.5) < 0.001)
        #expect(abs((restored.sectionHeightRatios[.git] ?? 0) - 0.5) < 0.001)
        #expect(restored.sectionHeightRatios[.terminals] == nil)

        // All 3 terminal tabs restored with pendingRestore descriptors!
        let restoredTerminals = restoredState.allTerminalWorks()
        #expect(restoredTerminals.count == 3)

        let restoredTermA = try #require(restoredTerminals.first { $0.tabID == termTabA.id })
        #expect(restoredTermA.session.manualTitle == "исправления")
        #expect(restoredTermA.session.pendingRestore?.agentKind == .agy)
        #expect(restoredTermA.session.pendingRestore?.resumeSessionID == "9c8edeaf-1c23-42c7-a466-4403f8eda349")
        #expect(restoredTermA.session.pendingRestore?.resumeCommand == "agy --conversation 9c8edeaf-1c23-42c7-a466-4403f8eda349")
        #expect(restoredTermA.session.pendingRestore?.missingSavedDirectory == false)

        let restoredTermA2 = try #require(restoredTerminals.first { $0.tabID == termTabA2.id })
        #expect(restoredTermA2.session.manualTitle == "фичи")
        #expect(restoredTermA2.session.isolationMode == .worktree(wtMeta))
        #expect(restoredTermA2.session.pendingRestore?.resumeCommand == "codex resume 01a1f40f-1917-78c3-8c89-8eb2dc632a7c")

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
        #expect(g1.tabs.map(\.id) == [treeTabA.id, fileTabA.id, termTabA.id])
        #expect(g1.activeTabID == termTabA.id)
        #expect(g2.tabs.map(\.id) == [diffTabA.id, termTabA2.id])
        #expect(g2.activeTabID == diffTabA.id)

        // wsB retains both groups because both have tabs (termTabB + fileTabB)
        let restoredWsB = restoredState.workspaces[1]
        #expect(restoredWsB.activeGroupID == splitGroupB)
        #expect(restoredWsB.mainPaneRoot.allTabGroups.flatMap(\.tabs).map(\.id) == [termTabB.id, fileTabB.id])
    }

    @Test("HammertimeProject collapses empty split branches and falls back safely when saved worktree or cwd is missing")
    func collapsesEmptyBranchesAndHandlesMissingTerminalDirectories() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("HammertimeProjectStoreCollapse-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let repoA = tempRoot.appendingPathComponent("repo-a", isDirectory: true)
        try FileManager.default.createDirectory(at: repoA, withIntermediateDirectories: true)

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

        // Saved terminal pointing to a deleted worktree + unsafe session ID falls back cleanly
        let deletedWT = tempRoot.appendingPathComponent("deleted-wt", isDirectory: true)
        let deletedMeta = WorktreeSessionMetadata(worktreePath: deletedWT, branch: "wt/gone", baseBranch: "main", mainRepositoryURL: repoA)
        let savedTerminal = SavedTerminalSession(
            title: "claude",
            manualTitle: "deleted-wt-session",
            workingDirectoryPath: deletedWT.path,
            isolationMode: .worktree(deletedMeta),
            agentKind: .claude,
            resumeSessionID: "bad; rm -rf /"
        )
        let tabItem = SavedTabItem(title: "claude", kind: .terminal(savedTerminal))
        let restoredTab = tabItem.toMainTabItem(workspaceRoot: repoA)
        guard case .terminal(let session) = restoredTab.kind else {
            Issue.record("Expected restored terminal tab")
            return
        }
        #expect(session.isolationMode == .local)
        #expect(session.workingDirectory == repoA.standardizedFileURL)
        #expect(session.pendingRestore?.missingSavedDirectory == true)
        #expect(session.pendingRestore?.resumeSessionID == nil)
        #expect(session.pendingRestore?.resumeCommand == nil)
    }

    @Test("HammertimeConfig and Writer round-trip session_restore_mode with prompt default")
    func sessionRestoreModeConfigRoundTrip() throws {
        let defaultCfg = HammertimeConfigLoader.parse("")
        #expect(defaultCfg.sessionRestoreMode == .prompt)

        let parsedAuto = HammertimeConfigLoader.parse("session_restore_mode = \"auto\"\n")
        #expect(parsedAuto.sessionRestoreMode == .auto)

        let tmpURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("ht-restore-cfg-\(UUID().uuidString).toml")
        defer { try? FileManager.default.removeItem(at: tmpURL) }

        var settings = HammertimeConfigWriter.EditableSettings(config: defaultCfg)
        settings.sessionRestoreMode = .auto
        try HammertimeConfigWriter.updateGlobalSettings(settings, at: tmpURL)

        let reloaded = HammertimeConfigLoader.load(globalURL: tmpURL, globalPluginsDirectory: nil, projectRoot: nil)
        #expect(reloaded.sessionRestoreMode == .auto)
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
