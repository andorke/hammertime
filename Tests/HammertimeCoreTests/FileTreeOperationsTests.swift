import Foundation
import Testing
@testable import HammertimeCore

@Suite("FileTreeOperations")
struct FileTreeOperationsTests {
    @Test("uniqueDestinationURL returns original name when unused, then appends copy and numbered copy suffixes")
    func uniqueDestinationURLAppendsCopySuffixes() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("HammertimeFileTreeOps-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let fileA = tempRoot.appendingPathComponent("Notes.swift")
        #expect(FileTreeOperations.uniqueDestinationURL(for: fileA, in: tempRoot) == fileA.standardizedFileURL)

        try Data("a".utf8).write(to: fileA)
        let firstCopy = FileTreeOperations.uniqueDestinationURL(for: fileA, in: tempRoot)
        #expect(firstCopy.lastPathComponent == "Notes copy.swift")

        try Data("b".utf8).write(to: firstCopy)
        let secondCopy = FileTreeOperations.uniqueDestinationURL(for: fileA, in: tempRoot)
        #expect(secondCopy.lastPathComponent == "Notes copy 2.swift")

        let folder = tempRoot.appendingPathComponent("Subdir", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let folderCopy = FileTreeOperations.uniqueDestinationURL(for: folder, in: tempRoot)
        #expect(folderCopy.lastPathComponent == "Subdir copy")

        try FileManager.default.createDirectory(at: folderCopy, withIntermediateDirectories: true)
        let folderCopy2 = FileTreeOperations.uniqueDestinationURL(for: folder, in: tempRoot)
        #expect(folderCopy2.lastPathComponent == "Subdir copy 2")
    }

    @Test("formatCopyPath formats absolute path, relative path from content root, and file name")
    func formatCopyPathFormatsAllStyles() {
        let root = URL(fileURLWithPath: "/tmp/hammertime-project", isDirectory: true)
        let nestedFile = root.appendingPathComponent("Sources/App/Main.swift")
        let outsideFile = URL(fileURLWithPath: "/var/tmp/Other.swift")

        #expect(
            FileTreeOperations.formatCopyPath(nestedFile, style: .absolutePath, rootURL: root)
                == nestedFile.standardizedFileURL.path
        )
        #expect(
            FileTreeOperations.formatCopyPath(nestedFile, style: .relativePath, rootURL: root)
                == "Sources/App/Main.swift"
        )
        #expect(
            FileTreeOperations.formatCopyPath(nestedFile, style: .fileName, rootURL: root)
                == "Main.swift"
        )
        #expect(
            FileTreeOperations.formatCopyPath(outsideFile, style: .relativePath, rootURL: root)
                == outsideFile.standardizedFileURL.path
        )
    }

    @Test("WorkspaceContext updates open file and diff tabs on file and directory rename")
    func workspaceContextUpdatesTabsOnRename() {
        let root = URL(fileURLWithPath: "/tmp/hammertime-rename-test", isDirectory: true)
        let oldFile = root.appendingPathComponent("Sources/OldName.swift")
        let newFile = root.appendingPathComponent("Sources/NewName.swift")
        let otherFile = root.appendingPathComponent("README.md")

        var context = WorkspaceContext(rootURL: root)
        let fileTab = context.openFile(oldFile)
        let diffTab = context.openDiff(oldFile, staged: false)
        let otherTab = context.openFile(otherFile)

        let updatedIDs = context.handleRenamedItem(from: oldFile, to: newFile)
        #expect(Set(updatedIDs) == Set([fileTab.id, diffTab.id]))

        let updatedFileTab = context.mainPaneRoot.tab(withID: fileTab.id)
        #expect(updatedFileTab?.fileURL == newFile.standardizedFileURL)
        #expect(updatedFileTab?.title == "NewName.swift")

        let updatedDiffTab = context.mainPaneRoot.tab(withID: diffTab.id)
        #expect(updatedDiffTab?.fileURL == newFile.standardizedFileURL)
        #expect(updatedDiffTab?.title == "NewName.swift (Diff)")

        let untouchedTab = context.mainPaneRoot.tab(withID: otherTab.id)
        #expect(untouchedTab?.fileURL == otherFile.standardizedFileURL)

        // Directory rename updates descendant tabs
        let oldDir = root.appendingPathComponent("Sources", isDirectory: true)
        let newDir = root.appendingPathComponent("Core", isDirectory: true)
        let dirUpdatedIDs = context.handleRenamedItem(from: oldDir, to: newDir)
        #expect(Set(dirUpdatedIDs) == Set([fileTab.id, diffTab.id]))

        let expectedDescendant = newDir.appendingPathComponent("NewName.swift").standardizedFileURL
        #expect(context.mainPaneRoot.tab(withID: fileTab.id)?.fileURL == expectedDescendant)
        #expect(context.mainPaneRoot.tab(withID: diffTab.id)?.fileURL == expectedDescendant)
        #expect(context.recentFileURLs.contains(expectedDescendant))
        #expect(!context.recentFileURLs.contains(oldFile.standardizedFileURL))
    }

    @Test("WorkspaceContext closes open file and diff tabs for deleted files and directories")
    func workspaceContextClosesTabsOnDelete() {
        let root = URL(fileURLWithPath: "/tmp/hammertime-delete-test", isDirectory: true)
        let fileA = root.appendingPathComponent("Dir/A.swift")
        let fileB = root.appendingPathComponent("Dir/Sub/B.swift")
        let keepFile = root.appendingPathComponent("Keep.swift")

        var context = WorkspaceContext(rootURL: root)
        let treeTab = context.openProjectTree()
        let tabA = context.openFile(fileA)
        let diffA = context.openDiff(fileA, staged: true)
        let tabB = context.openFile(fileB)
        let keepTab = context.openFile(keepFile)

        let closedSingle = context.handleDeletedItems(at: [fileA])
        #expect(Set(closedSingle) == Set([tabA.id, diffA.id]))
        #expect(context.mainPaneRoot.tab(withID: tabA.id) == nil)
        #expect(context.mainPaneRoot.tab(withID: diffA.id) == nil)
        #expect(context.mainPaneRoot.tab(withID: tabB.id) != nil)
        #expect(context.mainPaneRoot.tab(withID: keepTab.id) != nil)
        #expect(context.mainPaneRoot.tab(withID: treeTab.id) != nil)

        let dirURL = root.appendingPathComponent("Dir", isDirectory: true)
        let closedDir = context.handleDeletedItems(at: [dirURL])
        #expect(closedDir == [tabB.id])
        #expect(context.mainPaneRoot.tab(withID: tabB.id) == nil)
        #expect(context.mainPaneRoot.tab(withID: keepTab.id) != nil)
        #expect(context.mainPaneRoot.tab(withID: treeTab.id) != nil)
        #expect(!context.recentFileURLs.contains(fileB.standardizedFileURL))
    }

    @Test("resolvedPathForContainment handles non-existent files under symlinked roots and rejects escaping internal symlinks")
    func resolvedPathForContainmentSymlinkedRootAndEscapingSymlink() throws {
        let fm = FileManager.default
        let baseDir = fm.temporaryDirectory
            .appendingPathComponent("HammertimeContainment-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: baseDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: baseDir) }

        let realRoot = baseDir.appendingPathComponent("real-root", isDirectory: true)
        let outsideDir = baseDir.appendingPathComponent("outside", isDirectory: true)
        let symlinkRoot = baseDir.appendingPathComponent("symlink-root", isDirectory: true)
        try fm.createDirectory(at: realRoot, withIntermediateDirectories: true)
        try fm.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: symlinkRoot, withDestinationURL: realRoot)

        let canonicalRealRoot = realRoot.standardizedFileURL.resolvingSymlinksInPath().path
        let canonicalOutsideDir = outsideDir.standardizedFileURL.resolvingSymlinksInPath().path

        // Non-existent nested file under symlinked root must resolve through the root symlink and be contained
        let nonExistentUnderSymlinkRoot = symlinkRoot
            .appendingPathComponent("NestedDir/NewFile.swift")
        let resolvedValid = FileTreeOperations.resolvedPathForContainment(nonExistentUnderSymlinkRoot)
        #expect(resolvedValid == "\(canonicalRealRoot)/NestedDir/NewFile.swift")
        #expect(FileTreeOperations.isContained(nonExistentUnderSymlinkRoot, in: symlinkRoot))
        #expect(FileTreeOperations.isContained(nonExistentUnderSymlinkRoot, in: realRoot))

        // Internal symlink pointing outside root must resolve outside and be rejected for non-existent children
        let escapingLink = realRoot.appendingPathComponent("escape-link")
        try fm.createSymbolicLink(at: escapingLink, withDestinationURL: outsideDir)

        let escapingNested = symlinkRoot.appendingPathComponent("escape-link/Sub/Evil.swift")
        let resolvedEscaping = FileTreeOperations.resolvedPathForContainment(escapingNested)
        #expect(resolvedEscaping == "\(canonicalOutsideDir)/Sub/Evil.swift")
        #expect(!FileTreeOperations.isContained(escapingNested, in: symlinkRoot))
        #expect(!FileTreeOperations.isContained(escapingNested, in: realRoot))

        // Root itself is not strictly contained in root
        #expect(!FileTreeOperations.isContained(symlinkRoot, in: symlinkRoot))
    }
}
