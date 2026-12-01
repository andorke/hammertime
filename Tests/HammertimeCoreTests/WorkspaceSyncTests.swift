import Foundation
import Testing
@testable import HammertimeCore

@Suite("WorkspaceSyncTests")
struct WorkspaceSyncTests {
    @Test("WorkspaceContext and WorkspaceState match symlink-resolved paths in openFile, openDiff, and applyExternalFileChange")
    func symlinkResolvedPathMatching() throws {
        let baseDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("hammertime-ws-sync-\(UUID().uuidString)", isDirectory: true)
        let realDir = baseDir.appendingPathComponent("real", isDirectory: true)
        let linkDir = baseDir.appendingPathComponent("link", isDirectory: true)
        try FileManager.default.createDirectory(at: realDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: baseDir) }

        try FileManager.default.createSymbolicLink(at: linkDir, withDestinationURL: realDir)

        let realFile = realDir.appendingPathComponent("sample.swift")
        let linkFile = linkDir.appendingPathComponent("sample.swift")
        try Data("let x = 1\n".utf8).write(to: realFile)

        // WorkspaceContext
        var context = WorkspaceContext(rootURL: linkDir)
        let ctxFileTab1 = context.openFile(linkFile)
        let ctxFileTab2 = context.openFile(realFile)
        #expect(ctxFileTab1.id == ctxFileTab2.id)
        #expect(context.activeGroup?.tabs.count == 1)

        let ctxDiffTab1 = context.openDiff(linkFile, staged: false)
        let ctxDiffTab2 = context.openDiff(realFile, staged: false)
        #expect(ctxDiffTab1.id == ctxDiffTab2.id)
        #expect(context.activeGroup?.tabs.count == 2)

        let ctxReload = context.applyExternalFileChange(at: realFile)
        #expect(ctxReload == .autoReload(tabID: ctxFileTab1.id))

        // WorkspaceState
        var state = WorkspaceState(rootURL: linkDir)
        let stateFileTab1 = state.openFile(linkFile)
        let stateFileTab2 = state.openFile(realFile)
        #expect(stateFileTab1.id == stateFileTab2.id)
        #expect(state.editorTabs.count == 1)

        let stateDiffTab1 = state.openDiff(linkFile, staged: true)
        let stateDiffTab2 = state.openDiff(realFile, staged: true)
        #expect(stateDiffTab1.id == stateDiffTab2.id)
        #expect(state.editorTabs.count == 2)

        let stateReload = state.applyExternalFileChange(at: realFile)
        #expect(stateReload == .autoReload(tabID: stateFileTab1.id))
    }
}
