import Foundation

public enum GitLogParser {
    public static let recordSeparator = "\u{1e}"
    public static let fieldSeparator = "\u{1f}"

    /// `%x1e%H%x1f%P%x1f%ct%x1f%at%x1f%an%x1f%ae%x1f%cn%x1f%ce%x1f%D%x1f%s`
    public static let firstBlockFormat = "%x1e%H%x1f%P%x1f%ct%x1f%at%x1f%an%x1f%ae%x1f%cn%x1f%ce%x1f%D%x1f%s"

    /// Lightweight skeleton format for full graph background scan: `%x1e%H%x1f%P%x1f%ct%x1f%D%x1f%an`
    public static let skeletonFormat = "%x1e%H%x1f%P%x1f%ct%x1f%D%x1f%an"

    /// Lazy metadata batch format: `%x1e%H%x1f%at%x1f%an%x1f%ae%x1f%cn%x1f%ce%x1f%s`
    public static let metadataBatchFormat = "%x1e%H%x1f%at%x1f%an%x1f%ae%x1f%cn%x1f%ce%x1f%s"

    /// Single commit header/body format: `%H%x1f%P%x1f%at%x1f%ct%x1f%an%x1f%ae%x1f%cn%x1f%ce%x1f%s%x1f%b`
    public static let commitDetailsHeaderFormat = "%H%x1f%P%x1f%at%x1f%ct%x1f%an%x1f%ae%x1f%cn%x1f%ce%x1f%s%x1f%b"

    public static func parseFirstBlock(_ output: String) -> [GitLogCommit] {
        guard !output.isEmpty else { return [] }
        var commits: [GitLogCommit] = []
        let records = output.split(separator: Character(recordSeparator), omittingEmptySubsequences: true)
        commits.reserveCapacity(records.count)

        for rawRecord in records {
            let trimmed = trimTrailingNewlines(rawRecord)
            let fields = splitFields(trimmed)
            guard fields.count >= 10 else { continue }
            let hash = fields[0]
            guard !hash.isEmpty else { continue }
            let parents = fields[1].split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            let commitTime = Int64(fields[2]) ?? 0
            let authorTime = Int64(fields[3]) ?? commitTime
            let refs = parseDecorations(fields[8], commitHash: hash)

            commits.append(
                GitLogCommit(
                    hash: hash,
                    parentHashes: parents,
                    commitTimestamp: commitTime,
                    authorTimestamp: authorTime,
                    authorName: fields[4],
                    authorEmail: fields[5],
                    committerName: fields[6],
                    committerEmail: fields[7],
                    subject: fields[9],
                    refs: refs,
                    isMetadataLoaded: true
                )
            )
        }
        return commits
    }

    public static func parseFullGraphSkeleton(_ output: String) -> [GitLogCommit] {
        guard !output.isEmpty else { return [] }
        var commits: [GitLogCommit] = []
        let records = output.split(separator: Character(recordSeparator), omittingEmptySubsequences: true)
        commits.reserveCapacity(records.count)

        for rawRecord in records {
            let trimmed = trimTrailingNewlines(rawRecord)
            let fields = splitFields(trimmed)
            guard fields.count >= 5 else { continue }
            let hash = fields[0]
            guard !hash.isEmpty else { continue }
            let parents = fields[1].split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            let commitTime = Int64(fields[2]) ?? 0
            let refs = parseDecorations(fields[3], commitHash: hash)
            let authorName = fields[4]

            commits.append(
                GitLogCommit(
                    hash: hash,
                    parentHashes: parents,
                    commitTimestamp: commitTime,
                    authorTimestamp: commitTime,
                    authorName: authorName,
                    subject: "",
                    refs: refs,
                    isMetadataLoaded: false
                )
            )
        }
        return commits
    }

    public static func parseMetadataBatch(_ output: String) -> [GitLogCommitMetadata] {
        guard !output.isEmpty else { return [] }
        var items: [GitLogCommitMetadata] = []
        let records = output.split(separator: Character(recordSeparator), omittingEmptySubsequences: true)
        items.reserveCapacity(records.count)

        for rawRecord in records {
            let trimmed = trimTrailingNewlines(rawRecord)
            let fields = splitFields(trimmed)
            guard fields.count >= 7 else { continue }
            let hash = fields[0]
            guard !hash.isEmpty else { continue }
            items.append(
                GitLogCommitMetadata(
                    hash: hash,
                    authorTimestamp: Int64(fields[1]) ?? 0,
                    authorName: fields[2],
                    authorEmail: fields[3],
                    committerName: fields[4],
                    committerEmail: fields[5],
                    subject: fields[6]
                )
            )
        }
        return items
    }

    public static func parseDecorations(_ raw: String, commitHash: String) -> [GitLogRef] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        var refs: [GitLogRef] = []
        for token in trimmed.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }) where !token.isEmpty {
            if let arrowRange = token.range(of: " -> ") {
                let lhs = String(token[..<arrowRange.lowerBound]).trimmingCharacters(in: .whitespaces)
                let rhs = String(token[arrowRange.upperBound...]).trimmingCharacters(in: .whitespaces)
                if lhs == "HEAD" {
                    refs.append(GitLogRef(name: "HEAD", fullName: "HEAD", kind: .head, commitHash: commitHash, isCurrentHead: true))
                    if let parsed = parseSingleRefToken(rhs, commitHash: commitHash, isCurrentHead: true) {
                        refs.append(parsed)
                    }
                }
                continue
            }

            if token == "HEAD" {
                refs.append(GitLogRef(name: "HEAD", fullName: "HEAD", kind: .head, commitHash: commitHash, isCurrentHead: true))
                continue
            }

            if let parsed = parseSingleRefToken(token, commitHash: commitHash, isCurrentHead: false) {
                refs.append(parsed)
            }
        }

        return refs.sorted { lhs, rhs in
            if lhs.kind.sortPriority != rhs.kind.sortPriority {
                return lhs.kind.sortPriority < rhs.kind.sortPriority
            }
            if lhs.isCurrentHead != rhs.isCurrentHead {
                return lhs.isCurrentHead
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    private static func parseSingleRefToken(_ token: String, commitHash: String, isCurrentHead: Bool) -> GitLogRef? {
        if token.hasPrefix("tag: ") {
            let rawTag = String(token.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            let shortName = rawTag.hasPrefix("refs/tags/") ? String(rawTag.dropFirst("refs/tags/".count)) : rawTag
            let fullName = rawTag.hasPrefix("refs/tags/") ? rawTag : "refs/tags/\(shortName)"
            guard !shortName.isEmpty else { return nil }
            return GitLogRef(name: shortName, fullName: fullName, kind: .tag, commitHash: commitHash)
        }
        if token.hasPrefix("refs/heads/") {
            let shortName = String(token.dropFirst("refs/heads/".count))
            guard !shortName.isEmpty else { return nil }
            return GitLogRef(name: shortName, fullName: token, kind: .localBranch, commitHash: commitHash, isCurrentHead: isCurrentHead)
        }
        if token.hasPrefix("refs/remotes/") {
            let shortName = String(token.dropFirst("refs/remotes/".count))
            // Skip symbolic remote HEAD pointers like origin/HEAD
            if shortName.hasSuffix("/HEAD") || shortName == "HEAD" || shortName.isEmpty {
                return nil
            }
            return GitLogRef(name: shortName, fullName: token, kind: .remoteBranch, commitHash: commitHash)
        }
        if token.hasPrefix("refs/tags/") {
            let shortName = String(token.dropFirst("refs/tags/".count))
            guard !shortName.isEmpty else { return nil }
            return GitLogRef(name: shortName, fullName: token, kind: .tag, commitHash: commitHash)
        }
        if token.hasPrefix("refs/stash") {
            return nil
        }
        // Fallback for non-full decorate output (e.g. "main" or "origin/main")
        if token.hasSuffix("/HEAD") {
            return nil
        }
        return GitLogRef(name: token, fullName: "refs/heads/\(token)", kind: .localBranch, commitHash: commitHash, isCurrentHead: isCurrentHead)
    }

    /// Groups refs on a commit following IntelliJ's GitRefManager / LabelPainter rules:
    /// - Detached HEAD shows a standalone `HEAD` badge.
    /// - Attached HEAD marks the active local branch with `isCurrentHead = true` (avoiding duplicate `HEAD` + `main` noise).
    /// - Matching local `<name>` + remote `origin/<name>` (or any single matching remote `<remote>/<name>`) merge into one combined badge (`<name>` with `isCombinedLocalRemote = true`).
    /// - Tags are included when `showTagNames` is enabled or grouped as compact tag markers.
    public static func groupRefBadges(
        from refs: [GitLogRef],
        showTagNames: Bool = true
    ) -> [GitLogRefGroup] {
        guard !refs.isEmpty else { return [] }

        let heads = refs.filter { $0.kind == .head }
        let worktrees = refs.filter { $0.kind == .worktree }
        let locals = refs.filter { $0.kind == .localBranch }
        let remotes = refs.filter { $0.kind == .remoteBranch }
        let tags = refs.filter { $0.kind == .tag }

        var groups: [GitLogRefGroup] = []
        var consumedRemoteIDs: Set<String> = []

        let hasAttachedLocalHead = locals.contains(where: \.isCurrentHead)
        if !heads.isEmpty && !hasAttachedLocalHead {
            groups.append(
                GitLogRefGroup(
                    kind: .head,
                    displayName: "HEAD",
                    refs: heads,
                    isCombinedLocalRemote: false,
                    isCurrentHead: true
                )
            )
        }

        for wt in worktrees {
            groups.append(
                GitLogRefGroup(
                    kind: .worktree,
                    displayName: wt.name,
                    refs: [wt],
                    isCombinedLocalRemote: false,
                    isCurrentHead: wt.isCurrentHead
                )
            )
        }

        for local in locals {
            let matchingRemotes = remotes.filter { remote in
                guard !consumedRemoteIDs.contains(remote.id) else { return false }
                guard let slash = remote.name.firstIndex(of: "/") else { return false }
                let remoteBranchPart = String(remote.name[remote.name.index(after: slash)...])
                return remoteBranchPart == local.name
            }

            if !matchingRemotes.isEmpty {
                for r in matchingRemotes { consumedRemoteIDs.insert(r.id) }
                let combinedRefs = (local.isCurrentHead ? heads : []) + [local] + matchingRemotes
                let remotePrefix = matchingRemotes.count == 1 ? matchingRemotes[0].name : "\(matchingRemotes.count) remotes"
                let display = matchingRemotes.count == 1 && matchingRemotes[0].name == "origin/\(local.name)"
                    ? "\(local.name) & origin"
                    : "\(local.name) & \(remotePrefix)"
                groups.append(
                    GitLogRefGroup(
                        kind: .localBranch,
                        displayName: display,
                        refs: combinedRefs,
                        isCombinedLocalRemote: true,
                        isCurrentHead: local.isCurrentHead
                    )
                )
            } else {
                let groupRefs = (local.isCurrentHead ? heads : []) + [local]
                groups.append(
                    GitLogRefGroup(
                        kind: .localBranch,
                        displayName: local.name,
                        refs: groupRefs,
                        isCombinedLocalRemote: false,
                        isCurrentHead: local.isCurrentHead
                    )
                )
            }
        }

        for remote in remotes where !consumedRemoteIDs.contains(remote.id) {
            groups.append(
                GitLogRefGroup(
                    kind: .remoteBranch,
                    displayName: remote.name,
                    refs: [remote],
                    isCombinedLocalRemote: false,
                    isCurrentHead: false
                )
            )
        }

        if !tags.isEmpty {
            if showTagNames {
                for tag in tags {
                    groups.append(
                        GitLogRefGroup(
                            kind: .tag,
                            displayName: tag.name,
                            refs: [tag],
                            isCombinedLocalRemote: false,
                            isCurrentHead: false
                        )
                    )
                }
            } else {
                groups.append(
                    GitLogRefGroup(
                        kind: .tag,
                        displayName: tags.count == 1 ? "" : "+\(tags.count)",
                        refs: tags,
                        isCombinedLocalRemote: false,
                        isCurrentHead: false
                    )
                )
            }
        }

        return groups
    }

    public static func parseNameStatus(_ output: String, commitHash: String) -> [GitLogChangedFile] {
        guard !output.isEmpty else { return [] }
        var files: [GitLogChangedFile] = []
        var seen: Set<String> = []

        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = String(rawLine)
            guard !line.isEmpty else { continue }
            let parts = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard parts.count >= 2 else { continue }
            let statusToken = parts[0]
            guard let firstChar = statusToken.first,
                  let kind = GitFileChangeKind(porcelainCode: firstChar) else { continue }

            let path: String
            let originalPath: String?
            if (kind == .renamed || kind == .copied), parts.count >= 3 {
                originalPath = GitStatusParser.unquoteGitPath(parts[1])
                path = GitStatusParser.unquoteGitPath(parts[2])
            } else {
                originalPath = nil
                path = GitStatusParser.unquoteGitPath(parts[1])
            }

            let dedupKey = "\(path)|\(originalPath ?? "")|\(kind.rawValue)"
            guard seen.insert(dedupKey).inserted else { continue }

            files.append(
                GitLogChangedFile(
                    path: path,
                    originalPath: originalPath,
                    kind: kind,
                    sourceCommitHashes: [commitHash]
                )
            )
        }
        return files
    }

    public static func parseCommitDetails(
        headerOutput: String,
        nameStatusOutput: String,
        parentFileDiffs: [[GitLogChangedFile]] = []
    ) -> GitLogCommitDetails? {
        let trimmed = headerOutput.trimmingCharacters(in: .newlines)
        guard !trimmed.isEmpty else { return nil }
        let fields = splitFields(Substring(trimmed))
        guard fields.count >= 9 else { return nil }
        let hash = fields[0]
        guard !hash.isEmpty else { return nil }
        let parents = fields[1].split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        let authorTime = Int64(fields[2]) ?? 0
        let commitTime = Int64(fields[3]) ?? authorTime
        let body = fields.count >= 10 ? fields[9].trimmingCharacters(in: .whitespacesAndNewlines) : ""
        let files = parseNameStatus(nameStatusOutput, commitHash: hash)

        return GitLogCommitDetails(
            hash: hash,
            parentHashes: parents,
            subject: fields[8],
            body: body,
            authorName: fields[4],
            authorEmail: fields[5],
            authorTimestamp: authorTime,
            committerName: fields[6],
            committerEmail: fields[7],
            commitTimestamp: commitTime,
            files: files,
            parentFileDiffs: parentFileDiffs
        )
    }

    /// Parses `git for-each-ref --format=%(HEAD)%x1f%(refname)%x1f%(refname:short)%x1f%(objectname)`
    public static func parseBranchInventory(
        forEachRefOutput: String,
        headRef: String?,
        headHash: String?
    ) -> GitLogBranchInventory {
        var locals: [GitLogBranchItem] = []
        var remotes: [GitLogBranchItem] = []
        var tags: [GitLogBranchItem] = []

        for rawLine in forEachRefOutput.split(whereSeparator: \.isNewline) {
            let fields = splitFields(rawLine)
            guard fields.count >= 4 else { continue }
            let isCurrent = fields[0] == "*"
            let fullName = fields[1]
            let shortName = fields[2]
            let hash = fields[3]

            if fullName.hasPrefix("refs/heads/") {
                locals.append(
                    GitLogBranchItem(
                        name: shortName,
                        fullName: fullName,
                        kind: .localBranch,
                        commitHash: hash,
                        isCurrent: isCurrent
                    )
                )
            } else if fullName.hasPrefix("refs/remotes/") {
                if shortName.hasSuffix("/HEAD") || shortName == "HEAD" { continue }
                remotes.append(
                    GitLogBranchItem(
                        name: shortName,
                        fullName: fullName,
                        kind: .remoteBranch,
                        commitHash: hash
                    )
                )
            } else if fullName.hasPrefix("refs/tags/") {
                tags.append(
                    GitLogBranchItem(
                        name: shortName,
                        fullName: fullName,
                        kind: .tag,
                        commitHash: hash
                    )
                )
            }
        }

        let isDetached = (headRef == nil || headRef == "HEAD") && headHash != nil
        return GitLogBranchInventory(
            headRef: headRef,
            headHash: headHash,
            isDetachedHead: isDetached,
            localBranches: locals.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending },
            remoteBranches: remotes.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending },
            tags: tags.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        )
    }

    public static func buildBranchTree(
        from items: [GitLogBranchItem],
        groupByDirectory: Bool
    ) -> [GitLogBranchTreeNode] {
        guard groupByDirectory else {
            return items.map { item in
                GitLogBranchTreeNode(
                    id: item.id,
                    title: item.name,
                    fullPath: item.name,
                    item: item,
                    children: []
                )
            }
        }

        final class BuilderNode {
            let segment: String
            let fullPath: String
            var item: GitLogBranchItem?
            var children: [String: BuilderNode] = [:]

            init(segment: String, fullPath: String) {
                self.segment = segment
                self.fullPath = fullPath
            }

            func freeze(prefix: String) -> GitLogBranchTreeNode {
                let sortedChildren = children.values
                    .map { $0.freeze(prefix: prefix) }
                    .sorted { lhs, rhs in
                        if lhs.isFolder != rhs.isFolder {
                            return lhs.isFolder
                        }
                        return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
                    }
                return GitLogBranchTreeNode(
                    id: item?.id ?? "folder:\(prefix):\(fullPath)",
                    title: segment,
                    fullPath: fullPath,
                    item: item,
                    children: sortedChildren
                )
            }
        }

        let root = BuilderNode(segment: "", fullPath: "")
        let kindPrefix = items.first?.kind.rawValue ?? "ref"

        for item in items {
            let segments = item.name.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
            guard !segments.isEmpty else { continue }
            var cursor = root
            var pathSoFar = ""
            for (idx, seg) in segments.enumerated() {
                pathSoFar = pathSoFar.isEmpty ? seg : "\(pathSoFar)/\(seg)"
                let isLeaf = idx == segments.count - 1
                let key = isLeaf ? "leaf:\(seg)" : "dir:\(seg)"
                let next: BuilderNode
                if let existing = cursor.children[key] {
                    next = existing
                } else {
                    next = BuilderNode(segment: seg, fullPath: pathSoFar)
                    cursor.children[key] = next
                }
                if isLeaf {
                    next.item = item
                }
                cursor = next
            }
        }

        return root.freeze(prefix: kindPrefix).children
    }

    private static func trimTrailingNewlines(_ substring: Substring) -> Substring {
        var end = substring.endIndex
        while end > substring.startIndex {
            let prev = substring.index(before: end)
            let ch = substring[prev]
            if ch == "\n" || ch == "\r" {
                end = prev
            } else {
                break
            }
        }
        return substring[substring.startIndex..<end]
    }

    private static func splitFields(_ record: Substring) -> [String] {
        var result: [String] = []
        let sep = Character(fieldSeparator)
        var start = record.startIndex
        var idx = start
        while idx < record.endIndex {
            if record[idx] == sep {
                result.append(String(record[start..<idx]))
                idx = record.index(after: idx)
                start = idx
            } else {
                idx = record.index(after: idx)
            }
        }
        result.append(String(record[start..<record.endIndex]))
        return result
    }
}
