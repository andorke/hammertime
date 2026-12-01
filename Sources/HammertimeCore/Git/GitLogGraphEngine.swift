import Foundation

public struct GitPermanentGraph: Sendable {
    public let commits: [GitLogCommit]
    public let hashToIndex: [String: Int]
    public let parents: [[Int]]
    public let children: [[Int]]
    public let hasUnloadedParent: [Bool]
    public let layoutIndex: [Int]
    public let colorId: [Int]
    public let importantHeads: [Int]

    public var count: Int { commits.count }

    public init(commits: [GitLogCommit]) {
        self.commits = commits
        var map: [String: Int] = [:]
        map.reserveCapacity(commits.count)
        for (i, c) in commits.enumerated() {
            map[c.hash] = i
        }
        self.hashToIndex = map

        var parentsList = Array(repeating: [Int](), count: commits.count)
        var childrenList = Array(repeating: [Int](), count: commits.count)
        var unloaded = Array(repeating: false, count: commits.count)

        for (i, c) in commits.enumerated() {
            var ps: [Int] = []
            ps.reserveCapacity(c.parentHashes.count)
            for pHash in c.parentHashes {
                if let pIdx = map[pHash], pIdx != i {
                    ps.append(pIdx)
                    childrenList[pIdx].append(i)
                } else {
                    unloaded[i] = true
                }
            }
            parentsList[i] = ps
        }

        self.parents = parentsList
        self.children = childrenList
        self.hasUnloadedParent = unloaded

        let layout = GitGraphLayoutBuilder.build(
            commits: commits,
            parents: parentsList,
            children: childrenList
        )
        self.layoutIndex = layout.layoutIndex
        self.colorId = layout.colorId
        self.importantHeads = layout.importantHeads
    }

    public func withUpdatedMetadata(_ updates: [String: GitLogCommitMetadata]) -> GitPermanentGraph {
        guard !updates.isEmpty else { return self }
        var updated = commits
        var changed = false
        for (hash, meta) in updates {
            if let idx = hashToIndex[hash] {
                updated[idx] = updated[idx].applying(metadata: meta)
                changed = true
            }
        }
        guard changed else { return self }
        return GitPermanentGraph(
            commits: updated,
            hashToIndex: hashToIndex,
            parents: parents,
            children: children,
            hasUnloadedParent: hasUnloadedParent,
            layoutIndex: layoutIndex,
            colorId: colorId,
            importantHeads: importantHeads
        )
    }

    private init(
        commits: [GitLogCommit],
        hashToIndex: [String: Int],
        parents: [[Int]],
        children: [[Int]],
        hasUnloadedParent: [Bool],
        layoutIndex: [Int],
        colorId: [Int],
        importantHeads: [Int]
    ) {
        self.commits = commits
        self.hashToIndex = hashToIndex
        self.parents = parents
        self.children = children
        self.hasUnloadedParent = hasUnloadedParent
        self.layoutIndex = layoutIndex
        self.colorId = colorId
        self.importantHeads = importantHeads
    }

    /// Returns branch names (local/worktree first, then remote) whose tips can reach `commitHash`.
    public func containingBranches(forCommitHash hash: String) -> [String] {
        guard let start = hashToIndex[hash] else { return [] }
        var visited = Array(repeating: false, count: count)
        var stack: [Int] = [start]
        visited[start] = true
        var localAndWorktree: [String] = []
        var remote: [String] = []
        var seen: Set<String> = []

        while let cur = stack.popLast() {
            for ref in commits[cur].refs {
                switch ref.kind {
                case .localBranch, .worktree:
                    if seen.insert(ref.name).inserted {
                        localAndWorktree.append(ref.name)
                    }
                case .remoteBranch:
                    if seen.insert(ref.name).inserted {
                        remote.append(ref.name)
                    }
                case .head, .tag:
                    break
                }
            }
            for child in children[cur] where !visited[child] {
                visited[child] = true
                stack.append(child)
            }
        }

        localAndWorktree.sort { $0.localizedStandardCompare($1) == .orderedAscending }
        remote.sort { $0.localizedStandardCompare($1) == .orderedAscending }
        return localAndWorktree + remote
    }

    public func headNodeIndex() -> Int? {
        for (i, commit) in commits.enumerated() {
            if commit.refs.contains(where: { $0.kind == .head || $0.isCurrentHead }) {
                return i
            }
        }
        return nil
    }

    public func nodeIndex(forRefName name: String) -> Int? {
        if name == "HEAD" {
            return headNodeIndex()
        }
        for (i, commit) in commits.enumerated() {
            if commit.refs.contains(where: { $0.name == name || $0.fullName == name }) {
                return i
            }
        }
        if let exact = hashToIndex[name] {
            return exact
        }
        let lowered = name.lowercased()
        if lowered.count >= 4 {
            for (i, commit) in commits.enumerated() where commit.hash.lowercased().hasPrefix(lowered) {
                return i
            }
        }
        return nil
    }

    public func reachableAncestors(from startNodes: [Int]) -> Set<Int> {
        var visited = Set<Int>()
        var stack = startNodes
        for s in startNodes where s >= 0 && s < count {
            visited.insert(s)
        }
        while let cur = stack.popLast() {
            for p in parents[cur] where !visited.contains(p) {
                visited.insert(p)
                stack.append(p)
            }
        }
        return visited
    }
}

public enum GitGraphLayoutBuilder {
    public struct LayoutResult: Sendable {
        public let layoutIndex: [Int]
        public let colorId: [Int]
        public let importantHeads: [Int]
    }

    /// Direct iterative port of IntelliJ Platform `GraphLayoutBuilder.kt`:
    /// Collects branch tips + topological heads, sorts by branch priority
    /// (`HEAD` -> `main`/`master` -> `worktree` -> `local` -> `remote` -> `tag` -> other),
    /// then performs iterative first-parent DFS so main lines preserve a stable leftmost lane and color.
    public static func build(
        commits: [GitLogCommit],
        parents: [[Int]],
        children: [[Int]]
    ) -> LayoutResult {
        let n = commits.count
        guard n > 0 else {
            return LayoutResult(layoutIndex: [], colorId: [], importantHeads: [])
        }

        var headSet = Set<Int>()
        headSet.reserveCapacity(max(8, n / 10))
        for i in 0..<n {
            if children[i].isEmpty || commits[i].refs.contains(where: \.kind.isBranch) {
                headSet.insert(i)
            }
        }

        let sortedHeads = headSet.sorted { lhs, rhs in
            let p1 = headImportance(for: commits[lhs])
            let p2 = headImportance(for: commits[rhs])
            if p1 != p2 { return p1 < p2 }
            return lhs < rhs
        }

        var layoutIdx = Array(repeating: 0, count: n)
        var colorIds = Array(repeating: 0, count: n)
        var importantHeads: [Int] = []
        importantHeads.reserveCapacity(sortedHeads.count)

        var currentLayout = 1
        var stack: [Int] = []
        stack.reserveCapacity(256)

        for head in sortedHeads {
            if layoutIdx[head] != 0 { continue }
            importantHeads.append(head)
            let headColor = computeStableColorId(for: commits[head], layoutSlot: currentLayout)

            stack.removeAll(keepingCapacity: true)
            stack.append(head)

            while let current = stack.last {
                let firstVisit = layoutIdx[current] == 0
                if firstVisit {
                    layoutIdx[current] = currentLayout
                    colorIds[current] = headColor
                }

                // Follow first unvisited parent (preserves first-parent straight spine)
                var nextParent: Int? = nil
                for p in parents[current] where layoutIdx[p] == 0 {
                    nextParent = p
                    break
                }

                if let next = nextParent {
                    stack.append(next)
                } else {
                    if firstVisit {
                        currentLayout += 1
                    }
                    _ = stack.popLast()
                }
            }
        }

        // Fallback for any disconnected/cyclic remnants
        for i in 0..<n where layoutIdx[i] == 0 {
            layoutIdx[i] = currentLayout
            colorIds[i] = currentLayout
            currentLayout += 1
        }

        return LayoutResult(layoutIndex: layoutIdx, colorId: colorIds, importantHeads: importantHeads)
    }

    private static func headImportance(for commit: GitLogCommit) -> Int {
        var best = 100
        for ref in commit.refs {
            if ref.kind == .head || ref.isCurrentHead {
                best = min(best, 0)
            } else if ref.kind == .localBranch && (ref.name == "main" || ref.name == "master") {
                best = min(best, 1)
            } else if ref.kind == .remoteBranch && (ref.name == "origin/main" || ref.name == "origin/master") {
                best = min(best, 2)
            } else if ref.kind == .worktree {
                best = min(best, 3)
            } else if ref.kind == .localBranch {
                best = min(best, 4)
            } else if ref.kind == .remoteBranch {
                best = min(best, 5)
            } else if ref.kind == .tag {
                best = min(best, 6)
            }
        }
        return best
    }

    private static func computeStableColorId(for commit: GitLogCommit, layoutSlot: Int) -> Int {
        // Keep lane 0 (HEAD / main) always color 0
        if layoutSlot == 1 { return 0 }
        if let primaryRef = commit.refs.first(where: { $0.kind == .localBranch || $0.kind == .worktree || $0.kind == .remoteBranch }) {
            var hash: UInt64 = 14_695_981_039_346_656_037
            for byte in primaryRef.name.utf8 {
                hash ^= UInt64(byte)
                hash &*= 1_099_511_628_211
            }
            return Int((hash % 15) + 1)
        }
        return layoutSlot
    }
}

/// Deterministic IntelliSort (Bek-style) topological reorderer:
/// Keeps every child strictly above all its parents while pulling merged side-branch commits
/// immediately below their merge commit.
public enum GitBekSorter {
    public static func sortOrder(permanentGraph: GitPermanentGraph) -> [Int] {
        let n = permanentGraph.count
        guard n > 1 else { return Array(0..<n) }

        var inDegree = Array(repeating: 0, count: n)
        for i in 0..<n {
            for p in permanentGraph.parents[i] {
                inDegree[p] += 1
            }
        }

        // Priority queue (max-heap by layoutIndex so merged side-branches drain before the main spine continues,
        // tie-breaking by smaller original index = newer commit).
        var heap: [Int] = []
        heap.reserveCapacity(64)

        func isHigherPriority(_ a: Int, _ b: Int) -> Bool {
            let la = permanentGraph.layoutIndex[a]
            let lb = permanentGraph.layoutIndex[b]
            if la != lb { return la > lb }
            return a < b
        }

        func heapPush(_ value: Int) {
            heap.append(value)
            var idx = heap.count - 1
            while idx > 0 {
                let parent = (idx - 1) / 2
                if isHigherPriority(heap[idx], heap[parent]) {
                    heap.swapAt(idx, parent)
                    idx = parent
                } else {
                    break
                }
            }
        }

        func heapPop() -> Int? {
            guard !heap.isEmpty else { return nil }
            let top = heap[0]
            let last = heap.removeLast()
            if !heap.isEmpty {
                heap[0] = last
                var idx = 0
                while true {
                    let left = idx * 2 + 1
                    let right = left + 1
                    var best = idx
                    if left < heap.count && isHigherPriority(heap[left], heap[best]) {
                        best = left
                    }
                    if right < heap.count && isHigherPriority(heap[right], heap[best]) {
                        best = right
                    }
                    if best == idx { break }
                    heap.swapAt(idx, best)
                    idx = best
                }
            }
            return top
        }

        for i in 0..<n where inDegree[i] == 0 {
            heapPush(i)
        }

        var order: [Int] = []
        order.reserveCapacity(n)
        while let node = heapPop() {
            order.append(node)
            for p in permanentGraph.parents[node] {
                inDegree[p] -= 1
                if inDegree[p] == 0 {
                    heapPush(p)
                }
            }
        }

        // Safety net if input had any cycle
        if order.count < n {
            var seen = Array(repeating: false, count: n)
            for idx in order { seen[idx] = true }
            for i in 0..<n where !seen[i] { order.append(i) }
        }
        return order
    }
}

public struct GitVisibleEdge: Sendable, Equatable, Hashable {
    public let upRow: Int
    public let downRow: Int
    public let isDashed: Bool
    public let layoutIndex: Int
    public let colorId: Int
    public let isUnloadedTerminal: Bool

    public init(
        upRow: Int,
        downRow: Int,
        isDashed: Bool,
        layoutIndex: Int,
        colorId: Int,
        isUnloadedTerminal: Bool = false
    ) {
        self.upRow = upRow
        self.downRow = downRow
        self.isDashed = isDashed
        self.layoutIndex = layoutIndex
        self.colorId = colorId
        self.isUnloadedTerminal = isUnloadedTerminal
    }
}

public struct GitVisibleRowEntry: Sendable, Equatable {
    public let permanentNodeIndex: Int?
    public let overlayNode: GitLogOverlayNode?
    public let layoutIndex: Int
    public let colorId: Int
    public let isCollapsedFragment: Bool

    public init(
        permanentNodeIndex: Int?,
        overlayNode: GitLogOverlayNode? = nil,
        layoutIndex: Int,
        colorId: Int,
        isCollapsedFragment: Bool = false
    ) {
        self.permanentNodeIndex = permanentNodeIndex
        self.overlayNode = overlayNode
        self.layoutIndex = layoutIndex
        self.colorId = colorId
        self.isCollapsedFragment = isCollapsedFragment
    }
}

public struct GitVisibleGraph: Sendable {
    public let permanentGraph: GitPermanentGraph
    public let rowEntries: [GitVisibleRowEntry]
    public let edges: [GitVisibleEdge]
    public let upEdgesByRow: [[Int]]
    public let downEdgesByRow: [[Int]]
    public let permanentIndexToRow: [Int: Int]
    public let collapsedFragmentHeads: Set<Int>

    public var rowCount: Int { rowEntries.count }

    public func commit(atRow row: Int) -> GitLogCommit? {
        guard row >= 0, row < rowEntries.count, let permIdx = rowEntries[row].permanentNodeIndex else {
            return nil
        }
        return permanentGraph.commits[permIdx]
    }

    public func overlayNode(atRow row: Int) -> GitLogOverlayNode? {
        guard row >= 0, row < rowEntries.count else { return nil }
        return rowEntries[row].overlayNode
    }

    public func rowIndex(forCommitHash hash: String) -> Int? {
        guard let permIdx = permanentGraph.hashToIndex[hash] else { return nil }
        return permanentIndexToRow[permIdx]
    }

    public func headRowIndex() -> Int? {
        guard let headPerm = permanentGraph.headNodeIndex() else { return nil }
        return permanentIndexToRow[headPerm]
    }

    public func parentRow(of row: Int) -> Int? {
        guard row >= 0, row < downEdgesByRow.count else { return nil }
        return downEdgesByRow[row].compactMap { edgeIdx -> Int? in
            let edge = edges[edgeIdx]
            return edge.isUnloadedTerminal ? nil : edge.downRow
        }.min()
    }

    public func childRow(of row: Int) -> Int? {
        guard row >= 0, row < upEdgesByRow.count else { return nil }
        return upEdgesByRow[row].compactMap { edgeIdx -> Int? in
            let edge = edges[edgeIdx]
            return edge.isUnloadedTerminal ? nil : edge.upRow
        }.max()
    }

    public static func build(
        from permanentGraph: GitPermanentGraph,
        filter: GitLogFilter = GitLogFilter(),
        matchingCommitHashes: Set<String>? = nil,
        collapsedFragmentHeads: Set<Int> = [],
        overlayNodes: [GitLogOverlayNode] = [],
        branchAnnotations: [String: GitLogBranchAnnotation] = [:],
        referenceDate: Date = Date()
    ) -> GitVisibleGraph {
        let n = permanentGraph.count
        guard n > 0 else {
            return GitVisibleGraph(
                permanentGraph: permanentGraph,
                rowEntries: [],
                edges: [],
                upEdgesByRow: [],
                downEdgesByRow: [],
                permanentIndexToRow: [:],
                collapsedFragmentHeads: collapsedFragmentHeads
            )
        }

        // 1. Base ordering (Normal vs IntelliSort)
        let baseOrder: [Int]
        switch filter.graphMode {
        case .normal, .firstParent:
            baseOrder = Array(0..<n)
        case .intelliSort:
            baseOrder = GitBekSorter.sortOrder(permanentGraph: permanentGraph)
        }

        // 2. Branch / range visibility filter
        var allowedByBranch: Set<Int>? = nil
        if let rawBranch = filter.branch?.trimmingCharacters(in: .whitespacesAndNewlines), !rawBranch.isEmpty {
            if let dotsRange = rawBranch.range(of: "..") {
                let leftRef = String(rawBranch[..<dotsRange.lowerBound]).trimmingCharacters(in: .whitespaces)
                let rightRef = String(rawBranch[dotsRange.upperBound...]).trimmingCharacters(in: .whitespaces)
                let included = rightRef.isEmpty ? permanentGraph.headNodeIndex() : permanentGraph.nodeIndex(forRefName: rightRef)
                let excluded = leftRef.isEmpty ? nil : permanentGraph.nodeIndex(forRefName: leftRef)
                if let inc = included {
                    var set = permanentGraph.reachableAncestors(from: [inc])
                    if let exc = excluded {
                        set.subtract(permanentGraph.reachableAncestors(from: [exc]))
                    }
                    allowedByBranch = set
                } else {
                    allowedByBranch = []
                }
            } else if let targetHead = permanentGraph.nodeIndex(forRefName: rawBranch) {
                allowedByBranch = permanentGraph.reachableAncestors(from: [targetHead])
            } else {
                allowedByBranch = []
            }
        }

        // 3. First-parent mode filter
        var allowedByFirstParent: Set<Int>? = nil
        if filter.graphMode == .firstParent {
            var set = Set<Int>()
            let startHeads: [Int]
            if let branchName = filter.branch?.trimmingCharacters(in: .whitespacesAndNewlines),
               !branchName.isEmpty,
               !branchName.contains(".."),
               let h = permanentGraph.nodeIndex(forRefName: branchName) {
                startHeads = [h]
            } else if let head = permanentGraph.headNodeIndex() {
                startHeads = [head]
            } else if let first = permanentGraph.importantHeads.first {
                startHeads = [first]
            } else {
                startHeads = [0]
            }
            for head in startHeads {
                var cur: Int? = head
                while let node = cur, !set.contains(node) {
                    set.insert(node)
                    cur = permanentGraph.parents[node].first
                }
            }
            allowedByFirstParent = set
        }

        // 4. Commit-level predicate filters (Text, User, Date, Paths/matchingCommitHashes, IsolationScope)
        let textQuery = filter.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let compiledRegex: NSRegularExpression?
        if filter.isRegex, !textQuery.isEmpty {
            let opts: NSRegularExpression.Options = filter.matchCase ? [] : [.caseInsensitive]
            compiledRegex = try? NSRegularExpression(pattern: textQuery, options: opts)
        } else {
            compiledRegex = nil
        }

        let userQuery = filter.user?.trimmingCharacters(in: .whitespacesAndNewlines)
        let dateBounds = filter.dateRange.bounds(relativeTo: referenceDate)

        let hasPredicateFilter = !textQuery.isEmpty
            || (userQuery != nil && !userQuery!.isEmpty)
            || filter.dateRange != .all
            || matchingCommitHashes != nil
            || filter.isolationScope != .all

        var worktreeBranchSet = Set<String>()
        for (branch, ann) in branchAnnotations where ann.isWorktree {
            worktreeBranchSet.insert(branch)
        }
        for overlay in overlayNodes where overlay.isWorktree {
            worktreeBranchSet.insert(overlay.branchName)
        }

        var visiblePermNodes = [Int]()
        visiblePermNodes.reserveCapacity(n)
        var visiblePermSet = Set<Int>()

        for nodeIdx in baseOrder {
            if let bSet = allowedByBranch, !bSet.contains(nodeIdx) { continue }
            if let fpSet = allowedByFirstParent, !fpSet.contains(nodeIdx) { continue }

            let commit = permanentGraph.commits[nodeIdx]

            if let allowedHashes = matchingCommitHashes, !allowedHashes.contains(commit.hash) {
                continue
            }

            if !textQuery.isEmpty {
                if !matchesText(commit: commit, query: textQuery, regex: compiledRegex, isRegex: filter.isRegex, matchCase: filter.matchCase) {
                    continue
                }
            }

            if let u = userQuery, !u.isEmpty {
                if !matchesUser(commit: commit, query: u, currentUserAliases: filter.currentUserAliases) {
                    continue
                }
            }

            if let after = dateBounds.after, commit.commitTimestamp < after { continue }
            if let before = dateBounds.before, commit.commitTimestamp > before { continue }

            if filter.isolationScope != .all {
                let isWT = commit.refs.contains { ref in
                    ref.kind == .worktree || worktreeBranchSet.contains(ref.name)
                }
                if filter.isolationScope == .worktreesOnly && !isWT { continue }
                if filter.isolationScope == .localOnly && isWT { continue }
            }

            visiblePermNodes.append(nodeIdx)
            visiblePermSet.insert(nodeIdx)
        }

        // 5. Collapse linear fragments (only when no predicate filter is active)
        var hiddenByCollapse = Set<Int>()
        var collapsedRowHeads = Set<Int>()
        if !hasPredicateFilter && !collapsedFragmentHeads.isEmpty {
            for headIdx in collapsedFragmentHeads where visiblePermSet.contains(headIdx) {
                let chain = linearCollapsibleChain(startingAt: headIdx, in: permanentGraph, visibleSet: visiblePermSet)
                if chain.count >= 2 {
                    collapsedRowHeads.insert(headIdx)
                    // Keep first and last endpoints; hide intermediate linear commits
                    for middle in chain.dropFirst().dropLast() {
                        hiddenByCollapse.insert(middle)
                    }
                }
            }
            if !hiddenByCollapse.isEmpty {
                visiblePermNodes.removeAll { hiddenByCollapse.contains($0) }
                visiblePermSet.subtract(hiddenByCollapse)
            }
        }

        // 6. Build row entries, injecting matching virtual WIP overlay nodes right above their parent commit
        var overlaysByParent: [String: [GitLogOverlayNode]] = [:]
        for overlay in overlayNodes {
            if filter.isolationScope == .localOnly && overlay.isWorktree { continue }
            if filter.isolationScope == .worktreesOnly && !overlay.isWorktree { continue }
            if let branchFilter = filter.branch, !branchFilter.isEmpty, branchFilter != "HEAD", !branchFilter.contains(".."),
               overlay.branchName != branchFilter {
                continue
            }
            overlaysByParent[overlay.parentCommitHash, default: []].append(overlay)
        }

        var rowEntries: [GitVisibleRowEntry] = []
        rowEntries.reserveCapacity(visiblePermNodes.count + overlayNodes.count)
        var permToRow: [Int: Int] = [:]
        permToRow.reserveCapacity(visiblePermNodes.count)
        var overlayParentEdges: [(overlayRow: Int, parentRow: Int, layoutIndex: Int, colorId: Int)] = []

        var nextOverlayLayout = (permanentGraph.layoutIndex.max() ?? 1) + 1
        for permIdx in visiblePermNodes {
            let commit = permanentGraph.commits[permIdx]
            let parentLayout = permanentGraph.layoutIndex[permIdx]
            let parentColor = permanentGraph.colorId[permIdx]
            let injected = overlaysByParent[commit.hash] ?? []
            var pendingOverlays: [(row: Int, layout: Int, color: Int)] = []
            for overlay in injected {
                let oLayout = overlay.isWorktree ? nextOverlayLayout : parentLayout
                if overlay.isWorktree { nextOverlayLayout += 1 }
                let oColor = overlay.isWorktree ? (oLayout % 15) + 1 : parentColor
                let oRow = rowEntries.count
                rowEntries.append(
                    GitVisibleRowEntry(
                        permanentNodeIndex: nil,
                        overlayNode: overlay,
                        layoutIndex: oLayout,
                        colorId: oColor,
                        isCollapsedFragment: false
                    )
                )
                pendingOverlays.append((oRow, oLayout, oColor))
            }

            let commitRow = rowEntries.count
            permToRow[permIdx] = commitRow
            rowEntries.append(
                GitVisibleRowEntry(
                    permanentNodeIndex: permIdx,
                    overlayNode: nil,
                    layoutIndex: parentLayout,
                    colorId: parentColor,
                    isCollapsedFragment: collapsedRowHeads.contains(permIdx)
                )
            )
            for item in pendingOverlays {
                overlayParentEdges.append((item.row, commitRow, item.layout, item.color))
            }
        }

        // 7. Build visible edges (solid direct edges + dashed edges across hidden ancestors)
        var edges: [GitVisibleEdge] = []
        edges.reserveCapacity(rowEntries.count * 2)
        var upEdgesByRow = Array(repeating: [Int](), count: rowEntries.count)
        var downEdgesByRow = Array(repeating: [Int](), count: rowEntries.count)
        var seenEdges = Set<UInt64>()

        func appendEdge(_ edge: GitVisibleEdge) {
            guard edge.upRow < edge.downRow || edge.isUnloadedTerminal else { return }
            let key = (UInt64(UInt32(bitPattern: Int32(edge.upRow))) << 32) | UInt64(UInt32(bitPattern: Int32(edge.downRow)))
            if !edge.isUnloadedTerminal && !seenEdges.insert(key).inserted { return }
            let idx = edges.count
            edges.append(edge)
            downEdgesByRow[edge.upRow].append(idx)
            if !edge.isUnloadedTerminal && edge.downRow < upEdgesByRow.count {
                upEdgesByRow[edge.downRow].append(idx)
            }
        }

        for ov in overlayParentEdges {
            appendEdge(
                GitVisibleEdge(
                    upRow: ov.overlayRow,
                    downRow: ov.parentRow,
                    isDashed: true,
                    layoutIndex: ov.layoutIndex,
                    colorId: ov.colorId
                )
            )
        }

        let needsDashedSearch = hasPredicateFilter || !hiddenByCollapse.isEmpty

        for (row, entry) in rowEntries.enumerated() {
            guard let permIdx = entry.permanentNodeIndex else { continue }
            let rawParents: [Int]
            if filter.graphMode == .firstParent {
                rawParents = permanentGraph.parents[permIdx].first.map { [$0] } ?? []
            } else {
                rawParents = permanentGraph.parents[permIdx]
            }

            if rawParents.isEmpty && permanentGraph.hasUnloadedParent[permIdx] && !hasPredicateFilter {
                appendEdge(
                    GitVisibleEdge(
                        upRow: row,
                        downRow: row,
                        isDashed: true,
                        layoutIndex: entry.layoutIndex,
                        colorId: entry.colorId,
                        isUnloadedTerminal: true
                    )
                )
                continue
            }

            for (parentPosition, pIdx) in rawParents.enumerated() {
                if let targetRow = permToRow[pIdx], targetRow > row {
                    let edgeLayout = parentPosition == 0 ? entry.layoutIndex : permanentGraph.layoutIndex[pIdx]
                    let edgeColor = parentPosition == 0 ? entry.colorId : permanentGraph.colorId[pIdx]
                    appendEdge(
                        GitVisibleEdge(
                            upRow: row,
                            downRow: targetRow,
                            isDashed: false,
                            layoutIndex: edgeLayout,
                            colorId: edgeColor
                        )
                    )
                } else if needsDashedSearch {
                    // Find nearest visible ancestors through hidden commits (bounded BFS for speed)
                    let nearest = findNearestVisibleAncestors(
                        startingAt: pIdx,
                        in: permanentGraph,
                        permToRow: permToRow,
                        minRow: row,
                        maxVisits: 256
                    )
                    for targetRow in nearest {
                        appendEdge(
                            GitVisibleEdge(
                                upRow: row,
                                downRow: targetRow,
                                isDashed: true,
                                layoutIndex: entry.layoutIndex,
                                colorId: entry.colorId
                            )
                        )
                    }
                }
            }
        }

        return GitVisibleGraph(
            permanentGraph: permanentGraph,
            rowEntries: rowEntries,
            edges: edges,
            upEdgesByRow: upEdgesByRow,
            downEdgesByRow: downEdgesByRow,
            permanentIndexToRow: permToRow,
            collapsedFragmentHeads: collapsedFragmentHeads
        )
    }

    public static func linearCollapsibleChain(
        startingAt nodeIndex: Int,
        in graph: GitPermanentGraph,
        visibleSet: Set<Int>
    ) -> [Int] {
        guard nodeIndex >= 0, nodeIndex < graph.count else { return [] }
        var chain: [Int] = [nodeIndex]
        var cur = nodeIndex
        while graph.parents[cur].count == 1 {
            let next = graph.parents[cur][0]
            guard visibleSet.contains(next) else { break }
            chain.append(next)
            // Stop at branch/merge/ref boundaries
            if graph.children[next].count != 1 || graph.parents[next].count != 1 || !graph.commits[next].refs.isEmpty {
                break
            }
            cur = next
        }
        return chain
    }

    private static func findNearestVisibleAncestors(
        startingAt firstHidden: Int,
        in graph: GitPermanentGraph,
        permToRow: [Int: Int],
        minRow: Int,
        maxVisits: Int
    ) -> [Int] {
        var queue: [Int] = [firstHidden]
        var head = 0
        var visited = Set<Int>([firstHidden])
        var found: [Int] = []

        while head < queue.count && visited.count < maxVisits {
            let cur = queue[head]
            head += 1
            if let r = permToRow[cur], r > minRow {
                found.append(r)
                // Do not continue past a visible ancestor (avoids redundant transitive edges)
                continue
            }
            for p in graph.parents[cur] where visited.insert(p).inserted {
                queue.append(p)
            }
        }
        return found
    }

    private static func matchesText(
        commit: GitLogCommit,
        query: String,
        regex: NSRegularExpression?,
        isRegex: Bool,
        matchCase: Bool
    ) -> Bool {
        if isRegex {
            guard let regex else { return false }
            let haystacks = [commit.subject, commit.hash]
            for h in haystacks {
                let range = NSRange(h.startIndex..<h.endIndex, in: h)
                if regex.firstMatch(in: h, range: range) != nil {
                    return true
                }
            }
            return false
        }

        let options: String.CompareOptions = matchCase ? [] : [.caseInsensitive]
        if commit.subject.range(of: query, options: options) != nil { return true }
        if commit.hash.range(of: query, options: [.caseInsensitive]) != nil { return true }
        if commit.refs.contains(where: { $0.name.range(of: query, options: options) != nil }) { return true }
        return false
    }

    private static func matchesUser(
        commit: GitLogCommit,
        query: String,
        currentUserAliases: [String]
    ) -> Bool {
        if query.lowercased() == "me" && !currentUserAliases.isEmpty {
            return currentUserAliases.contains { alias in
                !alias.isEmpty && (
                    commit.authorName.localizedCaseInsensitiveContains(alias)
                        || commit.authorEmail.localizedCaseInsensitiveContains(alias)
                )
            }
        }
        return commit.authorName.localizedCaseInsensitiveContains(query)
            || commit.authorEmail.localizedCaseInsensitiveContains(query)
    }
}

/// Row-level print element generator ported from IntelliJ Platform `PrintElementGeneratorImpl.kt`.
/// Supports long edge truncation (`LONG_EDGE_SIZE = 30`, `VERY_LONG_EDGE_SIZE = 1000`),
/// jump arrows (`targetRowIndex`), weighted recommended width, and a 128-row LRU cache.
public final class GitGraphPrintElementGenerator {
    public static let defaultLongEdgeSize = 30
    public static let defaultVisiblePartSize = 1
    public static let veryLongEdgeSize = 1000
    public static let veryLongEdgePartSize = 250
    public static let cacheCapacity = 128

    public let visibleGraph: GitVisibleGraph
    public let showLongEdges: Bool
    private let longEdgeSize: Int
    private let visiblePartSize: Int
    private let edgeWithArrowSize: Int

    /// Precomputed sweep-line active edges passing through each row (`upRow < row < downRow`),
    /// filtered by long-edge visibility rules.
    private let visibleElementsPerRow: [[RowSlot]]
    public let recommendedLaneCount: Int

    private var rowCache: [Int: GitLogGraphRow] = [:]
    private var cacheOrder: [Int] = []
    private var cachedSelectedBranchColorId: Int? = nil

    private enum RowSlot: Equatable {
        case node(row: Int, layoutIndex: Int, colorId: Int)
        case edge(edgeIndex: Int, layoutIndex: Int, colorId: Int)

        var layoutIndex: Int {
            switch self {
            case .node(_, let l, _), .edge(_, let l, _): return l
            }
        }

        var sortTieBreaker: Int {
            switch self {
            case .node(let r, _, _): return r * 2
            case .edge(let e, _, _): return e * 2 + 1
            }
        }
    }

    public init(visibleGraph: GitVisibleGraph, showLongEdges: Bool = false) {
        self.visibleGraph = visibleGraph
        self.showLongEdges = showLongEdges
        self.longEdgeSize = showLongEdges ? Self.veryLongEdgeSize : Self.defaultLongEdgeSize
        self.visiblePartSize = showLongEdges ? Self.veryLongEdgePartSize : Self.defaultVisiblePartSize
        self.edgeWithArrowSize = showLongEdges ? Self.defaultLongEdgeSize : Int.max

        let rowCount = visibleGraph.rowCount
        var slots = Array(repeating: [RowSlot](), count: rowCount)

        // Add each row's own node first
        for r in 0..<rowCount {
            let entry = visibleGraph.rowEntries[r]
            slots[r].append(.node(row: r, layoutIndex: entry.layoutIndex, colorId: entry.colorId))
        }

        // Sweep edges into the rows where they are visible
        for (edgeIdx, edge) in visibleGraph.edges.enumerated() {
            if edge.isUnloadedTerminal { continue }
            let span = edge.downRow - edge.upRow
            guard span >= 2 else { continue }
            let slot = RowSlot.edge(edgeIndex: edgeIdx, layoutIndex: edge.layoutIndex, colorId: edge.colorId)

            if span < longEdgeSize {
                for r in (edge.upRow + 1)..<edge.downRow {
                    slots[r].append(slot)
                }
            } else {
                // Only render stub segments within `visiblePartSize` of each endpoint
                let topEnd = min(edge.downRow - 1, edge.upRow + visiblePartSize)
                if edge.upRow + 1 <= topEnd {
                    for r in (edge.upRow + 1)...topEnd {
                        slots[r].append(slot)
                    }
                }
                let bottomStart = max(edge.upRow + 1, edge.downRow - visiblePartSize)
                if bottomStart <= edge.downRow - 1 {
                    for r in bottomStart...(edge.downRow - 1) {
                        if r > topEnd {
                            slots[r].append(slot)
                        }
                    }
                }
            }
        }

        // Sort each row's slots stably by layoutIndex so lanes stay aligned across rows
        for r in 0..<rowCount {
            slots[r].sort { lhs, rhs in
                if lhs.layoutIndex != rhs.layoutIndex {
                    return lhs.layoutIndex < rhs.layoutIndex
                }
                return lhs.sortTieBreaker < rhs.sortTieBreaker
            }
        }

        self.visibleElementsPerRow = slots
        self.recommendedLaneCount = Self.computeRecommendedWidth(slots: slots)
    }

    public func graphRow(at rowIndex: Int, selectedBranchColorId: Int? = nil) -> GitLogGraphRow {
        if selectedBranchColorId != cachedSelectedBranchColorId {
            rowCache.removeAll(keepingCapacity: true)
            cacheOrder.removeAll(keepingCapacity: true)
            cachedSelectedBranchColorId = selectedBranchColorId
        }
        if let cached = rowCache[rowIndex] {
            return cached
        }

        let built = buildGraphRow(at: rowIndex, selectedBranchColorId: selectedBranchColorId)
        rowCache[rowIndex] = built
        cacheOrder.append(rowIndex)
        if cacheOrder.count > Self.cacheCapacity {
            let evicted = cacheOrder.removeFirst()
            rowCache.removeValue(forKey: evicted)
        }
        return built
    }

    private func buildGraphRow(at rowIndex: Int, selectedBranchColorId: Int?) -> GitLogGraphRow {
        guard rowIndex >= 0, rowIndex < visibleGraph.rowCount else {
            return GitLogGraphRow(rowIndex: rowIndex, commit: nil, nodes: [], edges: [], maxLaneIndex: 0)
        }

        let entry = visibleGraph.rowEntries[rowIndex]
        let commit = visibleGraph.commit(atRow: rowIndex)
        let currentSlots = visibleElementsPerRow[rowIndex]
        let upPosMap = positionMap(forRow: rowIndex - 1)
        let downPosMap = positionMap(forRow: rowIndex + 1)

        var nodeElements: [GitLogNodePrintElement] = []
        var edgeElements: [GitLogEdgePrintElement] = []

        for (pos, slot) in currentSlots.enumerated() {
            switch slot {
            case .node(let r, _, let colorId):
                let isHead = commit?.refs.contains(where: { $0.kind == .head || $0.isCurrentHead }) ?? false
                let nodeType: GitLogNodePrintType
                if entry.overlayNode != nil {
                    nodeType = .wip
                } else if entry.isCollapsedFragment {
                    nodeType = .outline
                } else if isHead {
                    nodeType = .headOutlineAndFill
                } else {
                    nodeType = .fill
                }
                let isSelected = selectedBranchColorId != nil && selectedBranchColorId == colorId
                nodeElements.append(
                    GitLogNodePrintElement(
                        rowIndex: r,
                        positionInCurrentRow: pos,
                        colorId: colorId,
                        nodeType: nodeType,
                        isSelected: isSelected
                    )
                )

                // Outgoing down edges from this node
                for edgeIdx in visibleGraph.downEdgesByRow[rowIndex] {
                    let edge = visibleGraph.edges[edgeIdx]
                    let lineStyle: GitLogEdgeLineStyle = edge.isDashed ? .dashed : .solid
                    let edgeSel = selectedBranchColorId != nil && selectedBranchColorId == edge.colorId
                    if edge.isUnloadedTerminal {
                        edgeElements.append(
                            GitLogEdgePrintElement(
                                rowIndex: rowIndex,
                                positionInCurrentRow: pos,
                                positionInOtherRow: pos,
                                direction: .down,
                                lineStyle: .dashed,
                                colorId: edge.colorId,
                                hasArrow: true,
                                isTerminal: true,
                                targetRowIndex: nil,
                                edgeUpNodeIndex: edge.upRow,
                                edgeDownNodeIndex: edge.downRow,
                                isSelected: edgeSel
                            )
                        )
                        continue
                    }

                    let arrowDir = arrowDirection(for: edge, atRow: rowIndex)
                    if let downPos = downPosMap.position(forEdge: edgeIdx, fallbackNodeRow: edge.downRow) {
                        edgeElements.append(
                            GitLogEdgePrintElement(
                                rowIndex: rowIndex,
                                positionInCurrentRow: pos,
                                positionInOtherRow: downPos,
                                direction: .down,
                                lineStyle: lineStyle,
                                colorId: edge.colorId,
                                hasArrow: arrowDir == .down,
                                isTerminal: false,
                                targetRowIndex: arrowDir == .down ? edge.downRow : nil,
                                edgeUpNodeIndex: edge.upRow,
                                edgeDownNodeIndex: edge.downRow,
                                isSelected: edgeSel
                            )
                        )
                    }
                }

                // Incoming up edges into this node
                for edgeIdx in visibleGraph.upEdgesByRow[rowIndex] {
                    let edge = visibleGraph.edges[edgeIdx]
                    let lineStyle: GitLogEdgeLineStyle = edge.isDashed ? .dashed : .solid
                    let edgeSel = selectedBranchColorId != nil && selectedBranchColorId == edge.colorId
                    let arrowDir = arrowDirection(for: edge, atRow: rowIndex)
                    if let upPos = upPosMap.position(forEdge: edgeIdx, fallbackNodeRow: edge.upRow) {
                        edgeElements.append(
                            GitLogEdgePrintElement(
                                rowIndex: rowIndex,
                                positionInCurrentRow: pos,
                                positionInOtherRow: upPos,
                                direction: .up,
                                lineStyle: lineStyle,
                                colorId: edge.colorId,
                                hasArrow: arrowDir == .up,
                                isTerminal: false,
                                targetRowIndex: arrowDir == .up ? edge.upRow : nil,
                                edgeUpNodeIndex: edge.upRow,
                                edgeDownNodeIndex: edge.downRow,
                                isSelected: edgeSel
                            )
                        )
                    }
                }

            case .edge(let edgeIdx, _, let colorId):
                let edge = visibleGraph.edges[edgeIdx]
                let lineStyle: GitLogEdgeLineStyle = edge.isDashed ? .dashed : .solid
                let edgeSel = selectedBranchColorId != nil && selectedBranchColorId == colorId
                let arrowDir = arrowDirection(for: edge, atRow: rowIndex)

                if let downPos = downPosMap.position(forEdge: edgeIdx, fallbackNodeRow: edge.downRow) {
                    edgeElements.append(
                        GitLogEdgePrintElement(
                            rowIndex: rowIndex,
                            positionInCurrentRow: pos,
                            positionInOtherRow: downPos,
                            direction: .down,
                            lineStyle: lineStyle,
                            colorId: colorId,
                            hasArrow: arrowDir == .down,
                            isTerminal: false,
                            targetRowIndex: arrowDir == .down ? edge.downRow : nil,
                            edgeUpNodeIndex: edge.upRow,
                            edgeDownNodeIndex: edge.downRow,
                            isSelected: edgeSel
                        )
                    )
                } else if arrowDir == .down {
                    edgeElements.append(
                        GitLogEdgePrintElement(
                            rowIndex: rowIndex,
                            positionInCurrentRow: pos,
                            positionInOtherRow: pos,
                            direction: .down,
                            lineStyle: lineStyle,
                            colorId: colorId,
                            hasArrow: true,
                            isTerminal: true,
                            targetRowIndex: edge.downRow,
                            edgeUpNodeIndex: edge.upRow,
                            edgeDownNodeIndex: edge.downRow,
                            isSelected: edgeSel
                        )
                    )
                }

                if let upPos = upPosMap.position(forEdge: edgeIdx, fallbackNodeRow: edge.upRow) {
                    edgeElements.append(
                        GitLogEdgePrintElement(
                            rowIndex: rowIndex,
                            positionInCurrentRow: pos,
                            positionInOtherRow: upPos,
                            direction: .up,
                            lineStyle: lineStyle,
                            colorId: colorId,
                            hasArrow: arrowDir == .up,
                            isTerminal: false,
                            targetRowIndex: arrowDir == .up ? edge.upRow : nil,
                            edgeUpNodeIndex: edge.upRow,
                            edgeDownNodeIndex: edge.downRow,
                            isSelected: edgeSel
                        )
                    )
                } else if arrowDir == .up {
                    edgeElements.append(
                        GitLogEdgePrintElement(
                            rowIndex: rowIndex,
                            positionInCurrentRow: pos,
                            positionInOtherRow: pos,
                            direction: .up,
                            lineStyle: lineStyle,
                            colorId: colorId,
                            hasArrow: true,
                            isTerminal: true,
                            targetRowIndex: edge.upRow,
                            edgeUpNodeIndex: edge.upRow,
                            edgeDownNodeIndex: edge.downRow,
                            isSelected: edgeSel
                        )
                    )
                }
            }
        }

        let maxLane = max(0, currentSlots.count - 1)
        return GitLogGraphRow(
            rowIndex: rowIndex,
            commit: commit,
            overlayNode: entry.overlayNode,
            nodes: nodeElements,
            edges: edgeElements,
            maxLaneIndex: maxLane,
            isCollapsedFragment: entry.isCollapsedFragment
        )
    }

    private func arrowDirection(for edge: GitVisibleEdge, atRow rowIndex: Int) -> GitLogEdgeDirection? {
        let span = edge.downRow - edge.upRow
        let upOffset = rowIndex - edge.upRow
        let downOffset = edge.downRow - rowIndex

        if span >= longEdgeSize {
            if upOffset == visiblePartSize { return .down }
            if downOffset == visiblePartSize { return .up }
        }
        if span >= edgeWithArrowSize {
            if upOffset == 1 { return .down }
            if downOffset == 1 { return .up }
        }
        return nil
    }

    private struct RowPositionMap {
        let edgePositions: [Int: Int]
        let nodePosition: (row: Int, pos: Int)?

        static let empty = RowPositionMap(edgePositions: [:], nodePosition: nil)

        func position(forEdge edgeIdx: Int, fallbackNodeRow: Int) -> Int? {
            if let p = edgePositions[edgeIdx] { return p }
            if let np = nodePosition, np.row == fallbackNodeRow { return np.pos }
            return nil
        }
    }

    private func positionMap(forRow rowIndex: Int) -> RowPositionMap {
        guard rowIndex >= 0, rowIndex < visibleElementsPerRow.count else { return .empty }
        var edgePos: [Int: Int] = [:]
        var nodePos: (Int, Int)? = nil
        for (pos, slot) in visibleElementsPerRow[rowIndex].enumerated() {
            switch slot {
            case .node(let r, _, _): nodePos = (r, pos)
            case .edge(let e, _, _): edgePos[e] = pos
            }
        }
        return RowPositionMap(edgePositions: edgePos, nodePosition: nodePos)
    }

    private static func computeRecommendedWidth(slots: [[RowSlot]]) -> Int {
        let count = slots.count
        guard count > 0 else { return 1 }
        if count == 1 { return 1 }
        let sample = min(2000, count)
        let k = 0.1
        var sum = 0.0
        var sumSquares = 0.0
        for i in 0..<sample {
            let w = Double(slots[i].count)
            let weight = 2.0 / (Double(sample) * (k + 1.0)) * (1.0 + (k - 1.0) * Double(i) / Double(max(1, sample - 1)))
            sum += w * weight
            sumSquares += w * w * weight
        }
        let variance = max(0.0, sumSquares - sum * sum)
        return max(1, Int((sum + sqrt(variance)).rounded()))
    }
}
