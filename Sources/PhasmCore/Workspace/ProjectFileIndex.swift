import Foundation

public struct ProjectFileEntry: Sendable, Equatable {
    public let url: URL
    public let relativePath: String
    public let fileName: String

    public init(url: URL, relativePath: String, fileName: String? = nil) {
        let standardized = url.standardizedFileURL
        self.url = standardized
        self.relativePath = relativePath
        self.fileName = fileName ?? standardized.lastPathComponent
    }
}

public enum ProjectFileIndex {
    public static func collectFiles(
        in rootURL: URL,
        ignoredNames: Set<String> = FileTreeScanner.defaultIgnoredNames,
        limit: Int = 10_000
    ) -> [ProjectFileEntry] {
        guard limit > 0 else { return [] }
        let standardizedRoot = rootURL.standardizedFileURL
        let resolvedRootPath = standardizedRoot.resolvingSymlinksInPath().path
        let prefix = resolvedRootPath.hasSuffix("/") ? resolvedRootPath : resolvedRootPath + "/"

        let keys: [URLResourceKey] = [.isDirectoryKey, .nameKey]
        guard let enumerator = FileManager.default.enumerator(
            at: standardizedRoot,
            includingPropertiesForKeys: keys,
            options: [],
            errorHandler: { _, _ in true }
        ) else {
            return []
        }

        var entries: [ProjectFileEntry] = []
        for case let itemURL as URL in enumerator {
            let values = try? itemURL.resourceValues(forKeys: Set(keys))
            let name = values?.name ?? itemURL.lastPathComponent
            let isDirectory = values?.isDirectory ?? false

            if ignoredNames.contains(name) {
                if isDirectory {
                    enumerator.skipDescendants()
                }
                continue
            }

            if isDirectory {
                continue
            }

            let resolvedPath = itemURL.resolvingSymlinksInPath().path
            let relativePath: String
            if resolvedPath.hasPrefix(prefix) {
                relativePath = String(resolvedPath.dropFirst(prefix.count))
            } else {
                relativePath = name
            }

            entries.append(
                ProjectFileEntry(
                    url: itemURL,
                    relativePath: relativePath,
                    fileName: name
                )
            )
            if entries.count >= limit {
                break
            }
        }

        return entries.sorted { lhs, rhs in
            let cmp = lhs.relativePath.localizedCaseInsensitiveCompare(rhs.relativePath)
            if cmp != .orderedSame {
                return cmp == .orderedAscending
            }
            return lhs.relativePath < rhs.relativePath
        }
    }
}

public enum FuzzyMatcher {
    public static func score(query: String, candidate: String) -> Int? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return 0 }

        let queryChars = Array(trimmed)
        let candidateChars = Array(candidate)
        let qCount = queryChars.count
        let cCount = candidateChars.count
        guard qCount <= cCount else { return nil }

        let queryLower = queryChars.map { Character($0.lowercased()) }
        let candidateLower = candidateChars.map { Character($0.lowercased()) }

        guard isSubsequence(queryLower, in: candidateLower) else { return nil }

        if candidate.caseInsensitiveCompare(trimmed) == .orderedSame {
            return 10_000 + (candidate == trimmed ? 100 : 0)
        }

        let boundaryBonuses = computeBoundaryBonuses(for: candidateChars)
        let negInf = Int.min / 4

        // DP over (query index, candidate index, whether previous char was matched consecutively)
        var prevMatch = [Int](repeating: negInf, count: cCount)
        var prevBest = [Int](repeating: negInf, count: cCount)

        for c in 0..<cCount {
            if candidateLower[c] == queryLower[0] {
                var val = 10 + boundaryBonuses[c]
                if candidateChars[c] == queryChars[0] { val += 4 }
                if c == 0 { val += 20 }
                val -= c // prefer earlier match
                prevMatch[c] = val
            }
            prevBest[c] = c == 0 ? prevMatch[0] : max(prevBest[c - 1], prevMatch[c])
        }

        for q in 1..<qCount {
            var currMatch = [Int](repeating: negInf, count: cCount)
            var currBest = [Int](repeating: negInf, count: cCount)

            for c in q..<cCount {
                if candidateLower[c] == queryLower[q] {
                    let exactCase = candidateChars[c] == queryChars[q] ? 4 : 0
                    let fromConsecutive = prevMatch[c - 1] > negInf
                        ? prevMatch[c - 1] + 22 + boundaryBonuses[c] + exactCase
                        : negInf
                    let fromGap = prevBest[c - 1] > negInf
                        ? prevBest[c - 1] + 5 + boundaryBonuses[c] + exactCase
                        : negInf
                    currMatch[c] = max(fromConsecutive, fromGap)
                }
                currBest[c] = max(currBest[c - 1], currMatch[c])
            }

            prevMatch = currMatch
            prevBest = currBest
        }

        guard let bestEndScore = prevBest.last, bestEndScore > negInf else {
            return nil
        }

        // Prefix bonus and slight length penalty to prefer concise filenames
        var finalScore = bestEndScore - (cCount / 4)
        if candidateLower.starts(with: queryLower) {
            finalScore += 45
        }
        return finalScore
    }

    public static func score(query: String, entry: ProjectFileEntry) -> Int? {
        let fileNameScore = score(query: query, candidate: entry.fileName).map { $0 + 30 }
        let pathScore = score(query: query, candidate: entry.relativePath)

        switch (fileNameScore, pathScore) {
        case (.some(let f), .some(let p)):
            return max(f, p)
        case (.some(let f), .none):
            return f
        case (.none, .some(let p)):
            return p
        case (.none, .none):
            return nil
        }
    }

    public static func filterAndRank(
        query: String,
        entries: [ProjectFileEntry],
        limit: Int = 100
    ) -> [ProjectFileEntry] {
        guard limit > 0 else { return [] }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return Array(entries.prefix(limit))
        }

        let scored: [(entry: ProjectFileEntry, score: Int)] = entries.compactMap { entry in
            guard let s = score(query: trimmed, entry: entry) else { return nil }
            return (entry, s)
        }

        let sorted = scored.sorted { lhs, rhs in
            if lhs.score != rhs.score {
                return lhs.score > rhs.score
            }
            if lhs.entry.fileName.count != rhs.entry.fileName.count {
                return lhs.entry.fileName.count < rhs.entry.fileName.count
            }
            return lhs.entry.relativePath.localizedCaseInsensitiveCompare(rhs.entry.relativePath) == .orderedAscending
        }

        return Array(sorted.prefix(limit).map(\.entry))
    }

    private static func isSubsequence(_ needle: [Character], in haystack: [Character]) -> Bool {
        var nIndex = 0
        for ch in haystack {
            if ch == needle[nIndex] {
                nIndex += 1
                if nIndex == needle.count {
                    return true
                }
            }
        }
        return false
    }

    private static func computeBoundaryBonuses(for chars: [Character]) -> [Int] {
        var bonuses = [Int](repeating: 0, count: chars.count)
        for i in chars.indices {
            if i == 0 {
                bonuses[i] = 28
                continue
            }
            let prev = chars[i - 1]
            let curr = chars[i]
            if prev == "/" {
                bonuses[i] = 28
            } else if prev == "_" || prev == "-" || prev == "." || prev == " " {
                bonuses[i] = 22
            } else if prev.isLowercase && curr.isUppercase {
                bonuses[i] = 20
            } else if !prev.isNumber && curr.isNumber {
                bonuses[i] = 14
            }
        }
        return bonuses
    }
}
