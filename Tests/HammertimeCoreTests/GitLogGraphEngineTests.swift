import Foundation
import Testing
@testable import HammertimeCore

@Suite("GitLogGraphEngine")
struct GitLogGraphEngineTests {
    private func makeBranchingHistory() -> [GitLogCommit] {
        // Topology:
        // c5 (HEAD -> main, merge c4 + c3)
        // c4 (main) -> c2
        // c3 (feature/a) -> c1
        // c2 (main) -> c1
        // c1 (initial)
        [
            GitLogCommit(
                hash: "c5",
                parentHashes: ["c4", "c3"],
                commitTimestamp: 500,
                authorName: "Ivan",
                subject: "Merge feature/a into main",
                refs: [
                    GitLogRef(name: "HEAD", fullName: "HEAD", kind: .head, commitHash: "c5", isCurrentHead: true),
                    GitLogRef(name: "main", fullName: "refs/heads/main", kind: .localBranch, commitHash: "c5", isCurrentHead: true),
                ]
            ),
            GitLogCommit(
                hash: "c4",
                parentHashes: ["c2"],
                commitTimestamp: 400,
                authorName: "Ivan",
                subject: "Main work 2"
            ),
            GitLogCommit(
                hash: "c3",
                parentHashes: ["c1"],
                commitTimestamp: 350,
                authorName: "Alice",
                subject: "Feature A implementation",
                refs: [GitLogRef(name: "feature/a", fullName: "refs/heads/feature/a", kind: .localBranch, commitHash: "c3")]
            ),
            GitLogCommit(
                hash: "c2",
                parentHashes: ["c1"],
                commitTimestamp: 200,
                authorName: "Ivan",
                subject: "Main work 1"
            ),
            GitLogCommit(
                hash: "c1",
                parentHashes: [],
                commitTimestamp: 100,
                authorName: "Ivan",
                subject: "Initial commit"
            ),
        ]
    }

    @Test("First-parent DFS keeps main spine on leftmost lane and computes containingBranches")
    func firstParentSpineAndContainingBranches() {
        let perm = GitPermanentGraph(commits: makeBranchingHistory())
        // First-parent chain c5 -> c4 -> c2 -> c1 all stay on layoutIndex 1 and colorId 0
        #expect(perm.layoutIndex[0] == 1)
        #expect(perm.layoutIndex[1] == 1)
        #expect(perm.layoutIndex[3] == 1)
        #expect(perm.layoutIndex[4] == 1)
        #expect(perm.colorId[0] == 0)
        #expect(perm.colorId[4] == 0)
        // Side branch c3 gets a distinct lane > 1
        #expect(perm.layoutIndex[2] > 1)

        // Containing branches for c1 include both main and feature/a
        let c1Branches = perm.containingBranches(forCommitHash: "c1")
        #expect(c1Branches.contains("main"))
        #expect(c1Branches.contains("feature/a"))

        // Containing branches for c4 only include main
        #expect(perm.containingBranches(forCommitHash: "c4") == ["main"])
    }

    @Test("IntelliSort pulls merged branch commits directly below merge while preserving topology")
    func intelliSortPullsMergedBranch() {
        let perm = GitPermanentGraph(commits: makeBranchingHistory())
        let visible = GitVisibleGraph.build(
            from: perm,
            filter: GitLogFilter(graphMode: .intelliSort)
        )
        let hashes = (0..<visible.rowCount).compactMap { visible.commit(atRow: $0)?.hash }
        #expect(hashes.first == "c5")
        #expect(hashes.last == "c1")
        // Side branch c3 is pulled immediately below merge c5 before c4
        #expect(hashes[1] == "c3")

        // Verify strict topological invariant: every parent is below its child
        for edge in visible.edges where !edge.isUnloadedTerminal {
            #expect(edge.upRow < edge.downRow)
        }
    }

    @Test("FirstParent mode hides side-branch commits")
    func firstParentMode() {
        let perm = GitPermanentGraph(commits: makeBranchingHistory())
        let visible = GitVisibleGraph.build(
            from: perm,
            filter: GitLogFilter(graphMode: .firstParent)
        )
        let hashes = (0..<visible.rowCount).compactMap { visible.commit(atRow: $0)?.hash }
        #expect(hashes == ["c5", "c4", "c2", "c1"])
    }

    @Test("Predicate filter synthesizes dashed edges across hidden ancestors")
    func predicateFilterSynthesizesDashedEdges() {
        let perm = GitPermanentGraph(commits: makeBranchingHistory())
        // Filter matches only c5 and c1 (hiding c4, c3, c2)
        let visible = GitVisibleGraph.build(
            from: perm,
            filter: GitLogFilter(),
            matchingCommitHashes: ["c5", "c1"]
        )
        #expect(visible.rowCount == 2)
        #expect(visible.edges.contains { $0.upRow == 0 && $0.downRow == 1 && $0.isDashed })
    }

    @Test("Branch range filter A..B excludes ancestors of A")
    func branchRangeFilter() {
        let perm = GitPermanentGraph(commits: makeBranchingHistory())
        let visible = GitVisibleGraph.build(
            from: perm,
            filter: GitLogFilter(branch: "feature/a..main")
        )
        let hashes = (0..<visible.rowCount).compactMap { visible.commit(atRow: $0)?.hash }
        #expect(hashes == ["c5", "c4", "c2"])
    }

    @Test("Long edges truncate into jump arrows at threshold 30 and show full when Show Long Edges is on")
    func longEdgeTruncationAndJumpArrows() {
        // Build 45 commits: commit 0 merges commit 1 and commit 44 (span = 44 >= 30)
        var commits: [GitLogCommit] = []
        commits.append(
            GitLogCommit(
                hash: "h0",
                parentHashes: ["h1", "h44"],
                commitTimestamp: 1000,
                subject: "Long merge"
            )
        )
        for i in 1..<45 {
            commits.append(
                GitLogCommit(
                    hash: "h\(i)",
                    parentHashes: i < 44 ? ["h\(i + 1)"] : [],
                    commitTimestamp: Int64(1000 - i),
                    subject: "Commit \(i)"
                )
            )
        }

        let perm = GitPermanentGraph(commits: commits)
        let vis = GitVisibleGraph.build(from: perm)

        let compactGen = GitGraphPrintElementGenerator(visibleGraph: vis, showLongEdges: false)
        // Row 1 should have a terminal DOWN arrow targeting row 44
        let row1 = compactGen.graphRow(at: 1)
        let downArrow = row1.edges.first { $0.hasArrow && $0.direction == .down }
        #expect(downArrow != nil)
        #expect(downArrow?.targetRowIndex == 44)
        #expect(downArrow?.isTerminal == true)

        // Row 20 (middle of long edge) should only have 1 lane (the main spine), NOT the long edge!
        let row20 = compactGen.graphRow(at: 20)
        #expect(row20.maxLaneIndex == 0)

        // Row 43 should have a terminal UP arrow targeting row 0
        let row43 = compactGen.graphRow(at: 43)
        let upArrow = row43.edges.first { $0.hasArrow && $0.direction == .up }
        #expect(upArrow != nil)
        #expect(upArrow?.targetRowIndex == 0)

        // With showLongEdges = true (threshold 1000), row 20 DOES draw the long edge
        let fullGen = GitGraphPrintElementGenerator(visibleGraph: vis, showLongEdges: true)
        let row20Full = fullGen.graphRow(at: 20)
        #expect(row20Full.maxLaneIndex == 1)
    }

    @Test("Collapsing linear branch hides intermediate commits and marks head as outline")
    func collapseLinearBranch() {
        var commits: [GitLogCommit] = []
        for i in 0..<6 {
            commits.append(
                GitLogCommit(
                    hash: "n\(i)",
                    parentHashes: i < 5 ? ["n\(i + 1)"] : [],
                    commitTimestamp: Int64(600 - i * 10),
                    subject: "Linear \(i)"
                )
            )
        }
        let perm = GitPermanentGraph(commits: commits)
        let collapsed = GitVisibleGraph.build(from: perm, collapsedFragmentHeads: [0])
        #expect(collapsed.rowCount == 2) // n0 and n5 remain
        let gen = GitGraphPrintElementGenerator(visibleGraph: collapsed)
        #expect(gen.graphRow(at: 0).nodes.first?.nodeType == .outline)
    }

    @Test("Virtual WIP overlay node injects above parent commit with WIP node style")
    func virtualOverlayWIPNode() {
        let perm = GitPermanentGraph(commits: makeBranchingHistory())
        let overlay = GitLogOverlayNode(
            id: "wip-wt-1",
            parentCommitHash: "c3",
            branchName: "wt/feature-a",
            title: "Uncommitted · 3 files",
            isWorktree: true,
            agentName: "Claude",
            agentStatus: .working,
            changedFilesCount: 3
        )
        let vis = GitVisibleGraph.build(from: perm, overlayNodes: [overlay])
        #expect(vis.rowCount == 6)
        let gen = GitGraphPrintElementGenerator(visibleGraph: vis)
        let wipRowIdx = (0..<vis.rowCount).first { vis.overlayNode(atRow: $0)?.id == "wip-wt-1" }
        #expect(wipRowIdx != nil)
        if let idx = wipRowIdx {
            let row = gen.graphRow(at: idx)
            #expect(row.isOverlayWIP)
            #expect(row.nodes.first?.nodeType == .wip)
            #expect(vis.commit(atRow: idx + 1)?.hash == "c3")
        }
    }

    @Test("10,000-commit graph builds and renders visible rows cleanly without stack overflow")
    func stressTest10kCommits() {
        let count = 10_000
        var commits: [GitLogCommit] = []
        commits.reserveCapacity(count)
        for i in 0..<count {
            var parents: [String] = []
            if i + 1 < count { parents.append("c\(i + 1)") }
            if i % 250 == 0 && i + 50 < count { parents.append("c\(i + 50)") }
            commits.append(
                GitLogCommit(
                    hash: "c\(i)",
                    parentHashes: parents,
                    commitTimestamp: Int64(count - i),
                    authorName: "Dev",
                    subject: "Commit #\(i)"
                )
            )
        }

        let start = CFAbsoluteTimeGetCurrent()
        let perm = GitPermanentGraph(commits: commits)
        let vis = GitVisibleGraph.build(from: perm)
        let gen = GitGraphPrintElementGenerator(visibleGraph: vis)
        for r in 0..<100 {
            _ = gen.graphRow(at: r)
        }
        let elapsed = CFAbsoluteTimeGetCurrent() - start

        #expect(perm.count == count)
        #expect(vis.rowCount == count)
        #expect(gen.recommendedLaneCount >= 1)
        #expect(elapsed < 5.0)
    }
}
