import Foundation

enum HookCommandParser {
    static func executablePath(from command: String) -> String? {
        var idx = command.startIndex
        let end = command.endIndex

        while idx < end, command[idx].isWhitespace {
            idx = command.index(after: idx)
        }
        guard idx < end else { return nil }

        var result = ""
        var inSingleQuote = false
        var inDoubleQuote = false

        while idx < end {
            let ch = command[idx]
            if inSingleQuote {
                if ch == "'" {
                    inSingleQuote = false
                } else {
                    result.append(ch)
                }
                idx = command.index(after: idx)
            } else if inDoubleQuote {
                if ch == "\"" {
                    inDoubleQuote = false
                    idx = command.index(after: idx)
                } else if ch == "\\" {
                    let next = command.index(after: idx)
                    if next < end {
                        let escaped = command[next]
                        if escaped == "\"" || escaped == "\\" || escaped == "$" || escaped == "`" {
                            result.append(escaped)
                        } else {
                            result.append("\\")
                            result.append(escaped)
                        }
                        idx = command.index(after: next)
                    } else {
                        return nil
                    }
                } else {
                    result.append(ch)
                    idx = command.index(after: idx)
                }
            } else {
                if ch.isWhitespace {
                    break
                } else if ch == "'" {
                    inSingleQuote = true
                    idx = command.index(after: idx)
                } else if ch == "\"" {
                    inDoubleQuote = true
                    idx = command.index(after: idx)
                } else if ch == "\\" {
                    let next = command.index(after: idx)
                    if next < end {
                        result.append(command[next])
                        idx = command.index(after: next)
                    } else {
                        return nil
                    }
                } else {
                    result.append(ch)
                    idx = command.index(after: idx)
                }
            }
        }

        guard !inSingleQuote, !inDoubleQuote, !result.isEmpty else {
            return nil
        }
        return result
    }

    static func matchesExpectedExecutable(
        command: String,
        expectedExecutablePath: String?,
        isExecutable: (String) -> Bool
    ) -> Bool {
        guard let expectedExecutablePath else {
            return true
        }
        guard let parsedPath = executablePath(from: command) else {
            return false
        }
        let standardizedParsed = URL(fileURLWithPath: parsedPath).standardizedFileURL.path
        let standardizedExpected = URL(fileURLWithPath: expectedExecutablePath).standardizedFileURL.path
        return standardizedParsed == standardizedExpected && isExecutable(standardizedParsed)
    }
}
