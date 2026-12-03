import Foundation
import Testing
@testable import HammertimeCore

@Suite("PerformanceAndCaching")
struct PerformanceAndCachingTests {
    @Test("SharedUIStateStore.cachedLoad avoids disk reads while staying coherent on local update and reloadFromDisk")
    func sharedUIStateStoreCaching() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("HTSharedUIStateCache-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let primary = SharedUIStateStore(baseDirectory: tempRoot)
        let peer = SharedUIStateStore(baseDirectory: tempRoot)

        // Initial cachedLoad initializes from empty disk
        #expect(primary.cachedLoad() == SharedUIState())

        // Local update immediately updates in-memory cache
        try primary.update { state in
            state.collapsedRadarWorkspaceIDs = ["/repo/a"]
            state.isOtherSessionsRadarCollapsed = true
        }
        #expect(primary.cachedLoad().collapsedRadarWorkspaceIDs == ["/repo/a"])
        #expect(primary.cachedLoad().isOtherSessionsRadarCollapsed == true)

        // External peer writes to disk; primary.cachedLoad() does not touch disk until reloadFromDisk()
        try peer.update { state in
            state.collapsedGitSections = ["stashes"]
        }
        #expect(primary.cachedLoad().collapsedGitSections.isEmpty)

        // Explicit reloadFromDisk() refreshes cache with peer's update
        let reloaded = primary.reloadFromDisk()
        #expect(reloaded.collapsedGitSections == ["stashes"])
        #expect(reloaded.collapsedRadarWorkspaceIDs == ["/repo/a"])
        #expect(primary.cachedLoad().collapsedGitSections == ["stashes"])

        // 500 cached reads must complete in a few milliseconds without touching disk/flock
        let start = Date()
        for _ in 0..<500 {
            let s = primary.cachedLoad()
            #expect(s.isOtherSessionsRadarCollapsed == true)
        }
        #expect(Date().timeIntervalSince(start) < 0.2)
    }

    @Test("WorkspaceContext.updateTerminalSessionIfChanged returns false on no-op mutations and true on real changes")
    func updateTerminalSessionIfChangedDetectsRealMutationsOnly() {
        let rootURL = URL(fileURLWithPath: "/tmp/ht-perf-repo", isDirectory: true)
        let session = TerminalSession(
            title: "agy · main",
            workingDirectory: rootURL,
            activity: .idle
        )
        var workspace = WorkspaceContext(rootURL: rootURL)
        let tabID = workspace.openTerminal(session).id

        // No-op title, directory, and clear-bell mutations must return false
        let titleNoOp = workspace.updateTerminalSessionIfChanged(tabID: tabID) { s in
            if s.title != "agy · main" { s.title = "agy · main" }
        }
        #expect(titleNoOp == false)

        let dirNoOp = workspace.updateTerminalSessionIfChanged(tabID: tabID) { s in
            let normalized = rootURL.standardizedFileURL
            if s.workingDirectory != normalized { s.workingDirectory = normalized }
        }
        #expect(dirNoOp == false)

        let bellClearNoOp = workspace.updateTerminalSessionIfChanged(tabID: tabID) { s in
            if s.activity == .bell { s.activity = .idle }
        }
        #expect(bellClearNoOp == false)

        // Real mutations must return true and sync tab metadata
        let titleChanged = workspace.updateTerminalSessionIfChanged(tabID: tabID) { s in
            s.title = "Фикс лагов"
        }
        #expect(titleChanged == true)
        #expect(workspace.mainPaneRoot.tab(withID: tabID)?.title == "Фикс лагов")

        let subdir = rootURL.appendingPathComponent("Sources", isDirectory: true).standardizedFileURL
        let dirChanged = workspace.updateTerminalSessionIfChanged(tabID: tabID) { s in
            s.workingDirectory = subdir
        }
        #expect(dirChanged == true)
        #expect(workspace.mainPaneRoot.tab(withID: tabID)?.fileURL == subdir)

        let bellSet = workspace.updateTerminalSessionIfChanged(tabID: tabID) { s in
            s.activity = .bell
        }
        #expect(bellSet == true)
        let bellSetAgain = workspace.updateTerminalSessionIfChanged(tabID: tabID) { s in
            if s.activity != .bell { s.activity = .bell }
        }
        #expect(bellSetAgain == false)
    }
}
