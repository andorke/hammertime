import Foundation

public enum GitGutterLineKind: Sendable, Equatable {
    case added
    case modified
    case deleted
}

public enum GitGutterDiff {
    public static func markers(from diff: GitFileDiff) -> [Int: GitGutterLineKind] {
        var result: [Int: GitGutterLineKind] = [:]

        for hunk in diff.hunks {
            var lastNewLine = max(0, hunk.newStart - 1)
            var index = 0

            while index < hunk.lines.count {
                let line = hunk.lines[index]
                switch line.kind {
                case .context:
                    if let newLine = line.newLineNumber {
                        lastNewLine = newLine
                    }
                    index += 1

                case .deleted:
                    var deletedCount = 0
                    while index < hunk.lines.count, hunk.lines[index].kind == .deleted {
                        deletedCount += 1
                        index += 1
                    }

                    var addedLines: [GitDiffLine] = []
                    while index < hunk.lines.count, hunk.lines[index].kind == .added {
                        addedLines.append(hunk.lines[index])
                        index += 1
                    }

                    if addedLines.isEmpty {
                        if let nextNewLine = nextNewLineNumber(in: hunk.lines, startingAt: index) {
                            result[nextNewLine] = .deleted
                        } else {
                            result[max(1, lastNewLine)] = .deleted
                        }
                    } else {
                        let modifiedCount = min(deletedCount, addedLines.count)
                        for (offset, addedLine) in addedLines.enumerated() {
                            guard let newLine = addedLine.newLineNumber else { continue }
                            result[newLine] = offset < modifiedCount ? .modified : .added
                            lastNewLine = newLine
                        }
                    }

                case .added:
                    if let newLine = line.newLineNumber {
                        result[newLine] = .added
                        lastNewLine = newLine
                    }
                    index += 1
                }
            }
        }

        return result
    }

    private static func nextNewLineNumber(in lines: [GitDiffLine], startingAt startIndex: Int) -> Int? {
        var cursor = startIndex
        while cursor < lines.count {
            if let newLine = lines[cursor].newLineNumber {
                return newLine
            }
            cursor += 1
        }
        return nil
    }
}
