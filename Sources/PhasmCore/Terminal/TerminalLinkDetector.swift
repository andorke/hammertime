import Foundation

public struct TerminalFileLink: Sendable, Equatable {
    public let path: String
    public let line: Int?
    public let column: Int?
    public let range: Range<String.Index>

    public init(
        path: String,
        line: Int? = nil,
        column: Int? = nil,
        range: Range<String.Index>
    ) {
        self.path = path
        self.line = line
        self.column = column
        self.range = range
    }

    public func resolvedCandidates(
        workingDirectory: URL,
        repositoryRoot: URL? = nil
    ) -> [URL] {
        if path.hasPrefix("/") {
            return [URL(fileURLWithPath: path).standardizedFileURL]
        }

        var candidates: [URL] = []
        let cwdCandidate = workingDirectory.appendingPathComponent(path).standardizedFileURL
        candidates.append(cwdCandidate)

        if let repositoryRoot {
            let repoCandidate = repositoryRoot.appendingPathComponent(path).standardizedFileURL
            if repoCandidate != cwdCandidate {
                candidates.append(repoCandidate)
            }
        }
        return candidates
    }

    public func resolve(
        workingDirectory: URL,
        repositoryRoot: URL? = nil,
        fileExists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }
    ) -> URL? {
        let candidates = resolvedCandidates(
            workingDirectory: workingDirectory,
            repositoryRoot: repositoryRoot
        )
        return candidates.first(where: fileExists) ?? candidates.first
    }
}

public enum TerminalLinkDetector {
    public static func detectLinks(in line: String) -> [TerminalFileLink] {
        let linkRegex = /((?:\/|\.\.?\/)?[A-Za-z0-9._-]+(?:\/[A-Za-z0-9._-]+)*\.[A-Za-z0-9]{1,16}):(\d+)(?::(\d+))?/
        var results: [TerminalFileLink] = []

        for match in line.matches(of: linkRegex) {
            let fullRange = match.range
            if !hasValidLeadingBoundary(in: line, at: fullRange.lowerBound) {
                continue
            }
            if isPartOfURL(in: line, matchStart: fullRange.lowerBound) {
                continue
            }

            let rawPath = String(match.output.1)
            guard let lineNumber = Int(match.output.2), lineNumber > 0 else {
                continue
            }
            let columnNumber = match.output.3.flatMap { Int($0) }.flatMap { $0 > 0 ? $0 : nil }

            results.append(
                TerminalFileLink(
                    path: rawPath,
                    line: lineNumber,
                    column: columnNumber,
                    range: fullRange
                )
            )
        }

        return results
    }

    public static func detectLink(in line: String, aroundColumn column: Int) -> TerminalFileLink? {
        let links = detectLinks(in: line)
        guard !links.isEmpty else { return nil }
        guard column >= 0 else { return links.first }

        var bestLink = links[0]
        var bestDistance = Int.max

        for link in links {
            let start = line.distance(from: line.startIndex, to: link.range.lowerBound)
            let end = line.distance(from: line.startIndex, to: link.range.upperBound)
            if column >= start && column < end {
                return link
            }
            let lastIndex = max(start, end - 1)
            let distance = column < start ? (start - column) : (column - lastIndex)
            if distance < bestDistance {
                bestDistance = distance
                bestLink = link
            }
        }

        return bestLink
    }

    public static func parseFileURL(_ rawURL: String) -> (path: String, line: Int?, column: Int?)? {
        guard let url = URL(string: rawURL), url.isFileURL else {
            return nil
        }

        var path = url.path
        guard !path.isEmpty else {
            return nil
        }

        var line: Int?
        var column: Int?

        if let fragment = url.fragment, !fragment.isEmpty {
            if let match = fragment.wholeMatch(of: /L?(\d+)(?:[:Cc](\d+))?/) {
                if let parsedLine = Int(match.output.1), parsedLine > 0 {
                    line = parsedLine
                    if let colSub = match.output.2, let parsedCol = Int(colSub), parsedCol > 0 {
                        column = parsedCol
                    }
                }
            }
        }

        if line == nil, let pathMatch = path.wholeMatch(of: /(.+?):(\d+)(?::(\d+))?/) {
            if let parsedLine = Int(pathMatch.output.2), parsedLine > 0 {
                path = String(pathMatch.output.1)
                line = parsedLine
                if let colSub = pathMatch.output.3, let parsedCol = Int(colSub), parsedCol > 0 {
                    column = parsedCol
                }
            }
        }

        return (path: path, line: line, column: column)
    }

    private static func hasValidLeadingBoundary(in line: String, at index: String.Index) -> Bool {
        guard index > line.startIndex else { return true }
        let prev = line[line.index(before: index)]
        return !(prev.isLetter || prev.isNumber || prev == "_" || prev == ":" || prev == "/" || prev == "." || prev == "-")
    }

    private static func isPartOfURL(in line: String, matchStart: String.Index) -> Bool {
        let prefix = line[..<matchStart]
        if let lastSpace = prefix.lastIndex(where: \.isWhitespace) {
            let tokenPrefix = prefix[prefix.index(after: lastSpace)...]
            return tokenPrefix.contains("://")
        }
        return prefix.contains("://")
    }
}
