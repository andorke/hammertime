import Foundation
import Testing
@testable import HammertimeCore

@Suite("GitLogParser")
struct GitLogParserTests {
    @Test("Parses first block records with binary separators and decorations")
    func parseFirstBlockRecords() {
        let sep = GitLogParser.fieldSeparator
        let rec = GitLogParser.recordSeparator
        let output = [
            "\(rec)aaa1111\(sep)bbb2222 ccc3333\(sep)1700000200\(sep)1700000100\(sep)Ivan\(sep)ivan@dev\(sep)Ivan\(sep)ivan@dev\(sep)HEAD -> refs/heads/main, refs/remotes/origin/main, tag: refs/tags/v1.0\(sep)Merge feature",
            "\(rec)bbb2222\(sep)\(sep)1700000000\(sep)1700000000\(sep)Alice\(sep)alice@dev\(sep)Alice\(sep)alice@dev\(sep)refs/heads/feature/ui, refs/remotes/origin/HEAD\(sep)Initial commit"
        ].joined(separator: "\n")

        let commits = GitLogParser.parseFirstBlock(output)
        #expect(commits.count == 2)
        #expect(commits[0].hash == "aaa1111")
        #expect(commits[0].parentHashes == ["bbb2222", "ccc3333"])
        #expect(commits[0].subject == "Merge feature")
        #expect(commits[0].isMetadataLoaded)
        #expect(commits[0].refs.map(\.kind) == [.head, .localBranch, .remoteBranch, .tag])
        #expect(commits[0].refs[1].isCurrentHead)
        #expect(commits[1].parentHashes.isEmpty)
        // origin/HEAD symbolic ref is filtered out
        #expect(commits[1].refs.count == 1)
        #expect(commits[1].refs[0].name == "feature/ui")
    }

    @Test("Combines matching local and origin remote branches into single badge")
    func groupCombinedLocalAndRemoteBadges() {
        let refs = GitLogParser.parseDecorations(
            "HEAD -> refs/heads/main, refs/remotes/origin/main, refs/remotes/origin/dev, tag: refs/tags/v2.0",
            commitHash: "abc1234"
        )
        let groups = GitLogParser.groupRefBadges(from: refs, showTagNames: true)
        #expect(groups.count == 3)
        #expect(groups[0].kind == .localBranch)
        #expect(groups[0].isCurrentHead)
        #expect(groups[0].isCombinedLocalRemote)
        #expect(groups[0].displayName == "main & origin")
        #expect(groups[1].kind == .remoteBranch)
        #expect(groups[1].displayName == "origin/dev")
        #expect(groups[2].kind == .tag)
        #expect(groups[2].displayName == "v2.0")

        let compactTags = GitLogParser.groupRefBadges(from: refs, showTagNames: false)
        #expect(compactTags.last?.kind == .tag)
        #expect(compactTags.last?.displayName == "")
    }

    @Test("Detached HEAD produces standalone HEAD badge")
    func detachedHeadBadge() {
        let refs = GitLogParser.parseDecorations("HEAD, tag: refs/tags/v0.1", commitHash: "deadbeef")
        let groups = GitLogParser.groupRefBadges(from: refs, showTagNames: true)
        #expect(groups.first?.kind == .head)
        #expect(groups.first?.displayName == "HEAD")
        #expect(groups.first?.isCurrentHead == true)
    }

    @Test("Parses --name-status with renames and C-escaped UTF-8 paths")
    func parseNameStatusRenamesAndQuotedPaths() {
        let output = """
        M\tSources/App.swift
        A\t"docs/\\320\\237\\321\\200\\320\\270\\320\\262\\320\\265\\321\\202.md"
        R100\tOld/Name.swift\tNew/Name.swift
        D\tLegacy.swift
        """
        let files = GitLogParser.parseNameStatus(output, commitHash: "1234567")
        #expect(files.count == 4)
        #expect(files[0].kind == .modified)
        #expect(files[1].kind == .added)
        #expect(files[1].path == "docs/Привет.md")
        #expect(files[2].kind == .renamed)
        #expect(files[2].originalPath == "Old/Name.swift")
        #expect(files[2].path == "New/Name.swift")
        #expect(files[3].kind == .deleted)
    }

    @Test("Builds hierarchical branch tree grouped by slash")
    func buildBranchTreeGroupedByDirectory() {
        let items = [
            GitLogBranchItem(name: "main", fullName: "refs/heads/main", kind: .localBranch, commitHash: "1", isCurrent: true),
            GitLogBranchItem(name: "feature/git/log", fullName: "refs/heads/feature/git/log", kind: .localBranch, commitHash: "2"),
            GitLogBranchItem(name: "feature/git/tree", fullName: "refs/heads/feature/git/tree", kind: .localBranch, commitHash: "3"),
            GitLogBranchItem(name: "fix/crash", fullName: "refs/heads/fix/crash", kind: .localBranch, commitHash: "4"),
        ]

        let tree = GitLogParser.buildBranchTree(from: items, groupByDirectory: true)
        // Folders come before leaves
        #expect(tree.count == 3)
        #expect(tree[0].isFolder && tree[0].title == "feature")
        #expect(tree[0].children.count == 1 && tree[0].children[0].title == "git")
        #expect(tree[0].children[0].children.map(\.title) == ["log", "tree"])
        #expect(tree[1].isFolder && tree[1].title == "fix")
        #expect(!tree[2].isFolder && tree[2].title == "main")

        let flat = GitLogParser.buildBranchTree(from: items, groupByDirectory: false)
        #expect(flat.count == 4)
        #expect(flat.allSatisfy { !$0.isFolder })
    }

    @Test("Handles empty log outputs safely")
    func emptyOutputs() {
        #expect(GitLogParser.parseFirstBlock("").isEmpty)
        #expect(GitLogParser.parseFullGraphSkeleton("").isEmpty)
        #expect(GitLogParser.parseMetadataBatch("").isEmpty)
        #expect(GitLogParser.parseNameStatus("", commitHash: "0").isEmpty)
    }
}
