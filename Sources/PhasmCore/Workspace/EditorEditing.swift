import Foundation

public struct EditorEdit: Sendable, Equatable {
    public let replacementRange: NSRange
    public let replacementText: String
    public let selectedRange: NSRange

    public init(replacementRange: NSRange, replacementText: String, selectedRange: NSRange) {
        self.replacementRange = replacementRange
        self.replacementText = replacementText
        self.selectedRange = selectedRange
    }

    public func applying(to text: String) -> String {
        (text as NSString).replacingCharacters(in: replacementRange, with: replacementText)
    }
}

public struct CommentSyntax: Sendable, Equatable {
    public let prefix: String
    public let suffix: String?

    public init(prefix: String, suffix: String? = nil) {
        self.prefix = prefix
        self.suffix = suffix
    }
}

public enum LineMoveDirection: Sendable, Equatable {
    case up
    case down
}

public struct BracketMatch: Sendable, Equatable {
    public let openLocation: Int
    public let closeLocation: Int

    public init(openLocation: Int, closeLocation: Int) {
        self.openLocation = openLocation
        self.closeLocation = closeLocation
    }
}

public enum EditorEditing {
    private static let autoClosePairs: [String: String] = [
        "(": ")",
        "[": "]",
        "{": "}",
        "\"": "\"",
        "'": "'",
        "`": "`",
    ]

    private static let quoteCharacters: Set<String> = ["\"", "'", "`"]
    private static let closingCharacters: Set<String> = [")", "]", "}", "\"", "'", "`"]

    // MARK: - 1. Auto-Close Pairs, Overtype & Pair Backspace

    public static func handleTypedCharacter(
        _ character: String,
        in text: String,
        selection: NSRange
    ) -> EditorEdit? {
        guard character.count == 1 else { return nil }
        let nsText = text as NSString
        let safeSelection = clampedRange(selection, maxLength: nsText.length)

        if safeSelection.length > 0 {
            guard let closer = autoClosePairs[character] else { return nil }
            let selectedText = nsText.substring(with: safeSelection)
            let wrapped = character + selectedText + closer
            let innerSelection = NSRange(
                location: safeSelection.location + character.utf16.count,
                length: safeSelection.length
            )
            return EditorEdit(
                replacementRange: safeSelection,
                replacementText: wrapped,
                selectedRange: innerSelection
            )
        }

        let location = safeSelection.location
        let nextCodeUnit: unichar? = location < nsText.length ? nsText.character(at: location) : nil
        let prevCodeUnit: unichar? = location > 0 ? nsText.character(at: location - 1) : nil

        if closingCharacters.contains(character),
           let charCodeUnit = character.utf16.first,
           nextCodeUnit == charCodeUnit {
            let isEscapedQuote = quoteCharacters.contains(character) && prevCodeUnit == 0x005C
            if !isEscapedQuote {
                return EditorEdit(
                    replacementRange: NSRange(location: location, length: 0),
                    replacementText: "",
                    selectedRange: NSRange(location: location + 1, length: 0)
                )
            }
        }

        guard let closer = autoClosePairs[character] else { return nil }

        if quoteCharacters.contains(character), let prevCodeUnit {
            if prevCodeUnit == 0x005C || isIdentifierCodeUnit(prevCodeUnit) {
                return nil
            }
        }

        return EditorEdit(
            replacementRange: safeSelection,
            replacementText: character + closer,
            selectedRange: NSRange(location: location + character.utf16.count, length: 0)
        )
    }

    public static func handleBackspace(in text: String, selection: NSRange) -> EditorEdit? {
        let nsText = text as NSString
        let safeSelection = clampedRange(selection, maxLength: nsText.length)
        guard safeSelection.length == 0,
              safeSelection.location > 0,
              safeSelection.location < nsText.length
        else { return nil }

        let prev = nsText.character(at: safeSelection.location - 1)
        let next = nsText.character(at: safeSelection.location)

        let isEmptyPair: Bool = switch (prev, next) {
        case (0x0028, 0x0029), // ()
             (0x005B, 0x005D), // []
             (0x007B, 0x007D), // {}
             (0x0022, 0x0022), // ""
             (0x0027, 0x0027), // ''
             (0x0060, 0x0060): // ``
            true
        default:
            false
        }

        guard isEmptyPair else { return nil }
        return EditorEdit(
            replacementRange: NSRange(location: safeSelection.location - 1, length: 2),
            replacementText: "",
            selectedRange: NSRange(location: safeSelection.location - 1, length: 0)
        )
    }

    // MARK: - 2. Auto-Indent on Enter

    public static func handleNewline(
        in text: String,
        selection: NSRange,
        tabWidth: Int = 4
    ) -> EditorEdit {
        let nsText = text as NSString
        let safeSelection = clampedRange(selection, maxLength: nsText.length)
        let lineRange = nsText.lineRange(for: NSRange(location: safeSelection.location, length: 0))

        var indentEnd = lineRange.location
        while indentEnd < safeSelection.location {
            let ch = nsText.character(at: indentEnd)
            if ch == 0x0020 || ch == 0x0009 {
                indentEnd += 1
            } else {
                break
            }
        }
        let baseIndent = nsText.substring(with: NSRange(location: lineRange.location, length: indentEnd - lineRange.location))
        let indentUnit = baseIndent.contains("\t")
            ? "\t"
            : String(repeating: " ", count: max(1, tabWidth))

        let selectionEnd = NSMaxRange(safeSelection)
        if safeSelection.location > lineRange.location, selectionEnd < nsText.length {
            let prev = nsText.character(at: safeSelection.location - 1)
            let next = nsText.character(at: selectionEnd)
            let isMatchingBracketPair: Bool = switch (prev, next) {
            case (0x007B, 0x007D), // {}
                 (0x0028, 0x0029), // ()
                 (0x005B, 0x005D): // []
                true
            default:
                false
            }

            if isMatchingBracketPair {
                let innerIndent = baseIndent + indentUnit
                let inserted = "\n" + innerIndent + "\n" + baseIndent
                let caretLocation = safeSelection.location + 1 + innerIndent.utf16.count
                return EditorEdit(
                    replacementRange: safeSelection,
                    replacementText: inserted,
                    selectedRange: NSRange(location: caretLocation, length: 0)
                )
            }
        }

        let beforeRange = NSRange(location: lineRange.location, length: safeSelection.location - lineRange.location)
        let trimmedBefore = nsText.substring(with: beforeRange).trimmingCharacters(in: .whitespaces)
        let shouldIncreaseIndent: Bool = if let last = trimmedBefore.last {
            last == "{" || last == "(" || last == "[" || last == ":"
        } else {
            false
        }

        let targetIndent = shouldIncreaseIndent ? (baseIndent + indentUnit) : baseIndent
        let inserted = "\n" + targetIndent
        return EditorEdit(
            replacementRange: safeSelection,
            replacementText: inserted,
            selectedRange: NSRange(location: safeSelection.location + inserted.utf16.count, length: 0)
        )
    }

    // MARK: - 3. Toggle Line Comment

    public static func commentSyntax(
        forExtension fileExtension: String?,
        fileName: String? = nil,
        languageDisplayName: String? = nil
    ) -> CommentSyntax {
        if let languageDisplayName {
            switch languageDisplayName.lowercased() {
            case "python", "bash", "ruby", "toml", "yaml":
                return CommentSyntax(prefix: "#")
            case "sql", "lua":
                return CommentSyntax(prefix: "--")
            case "html", "xml", "markdown":
                return CommentSyntax(prefix: "<!--", suffix: "-->")
            case "css":
                return CommentSyntax(prefix: "/*", suffix: "*/")
            case "swift", "rust", "go", "c", "c++", "c#", "java", "javascript", "typescript", "php", "json":
                return CommentSyntax(prefix: "//")
            default:
                break
            }
        }

        if let fileName {
            switch fileName.lowercased() {
            case "makefile", "dockerfile", ".bashrc", ".bash_profile", ".zshrc", ".zprofile", ".zshenv",
                 "gemfile", "rakefile", "podfile", "vagrantfile":
                return CommentSyntax(prefix: "#")
            default:
                break
            }
        }

        switch fileExtension?.lowercased() {
        case "py", "pyw", "pyi", "sh", "bash", "zsh", "ksh", "fish",
             "yaml", "yml", "toml", "rb", "rake", "gemspec", "pl", "pm",
             "r", "mk", "cmake", "conf", "ini", "env", "tf", "tfvars":
            return CommentSyntax(prefix: "#")
        case "sql", "lua", "hs", "elm":
            return CommentSyntax(prefix: "--")
        case "html", "htm", "xml", "svg", "xhtml", "plist", "md", "markdown":
            return CommentSyntax(prefix: "<!--", suffix: "-->")
        case "css", "scss", "less":
            return CommentSyntax(prefix: "/*", suffix: "*/")
        default:
            return CommentSyntax(prefix: "//")
        }
    }

    public static func toggleLineComment(
        in text: String,
        selection: NSRange,
        syntax: CommentSyntax
    ) -> EditorEdit {
        let nsText = text as NSString
        let safeSelection = clampedRange(selection, maxLength: nsText.length)
        let lines = splitLines(in: nsText)
        let (firstIdx, lastIdx) = intersectedLineIndices(in: lines, selection: safeSelection)

        let affectedStart = lines[firstIdx].contentStart
        let affectedEnd = lines[lastIdx].contentEnd
        let affectedRange = NSRange(location: affectedStart, length: affectedEnd - affectedStart)

        let targetIndices = Array(firstIdx...lastIdx)
        let nonEmptyIndices = targetIndices.filter { idx in
            !lines[idx].content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }

        let shouldUncomment: Bool
        if nonEmptyIndices.isEmpty {
            shouldUncomment = false
        } else {
            shouldUncomment = nonEmptyIndices.allSatisfy { idx in
                isLineCommented(lines[idx].content, syntax: syntax)
            }
        }

        var updatedContents: [String] = []
        updatedContents.reserveCapacity(targetIndices.count)

        var firstLinePrefixDelta = 0
        var firstLineEditOffset = affectedStart
        var firstLineSuffixStartOffset: Int?
        var firstLineSuffixDelta = 0
        var totalDelta = 0

        if shouldUncomment {
            for (offset, idx) in targetIndices.enumerated() {
                let line = lines[idx]
                if line.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    updatedContents.append(line.content)
                    continue
                }
                let result = uncommentLine(line.content, syntax: syntax)
                updatedContents.append(result.line)
                if offset == 0 {
                    firstLineEditOffset = line.contentStart + result.editLocalOffset
                    firstLinePrefixDelta = result.prefixDelta
                    if let localSuffixStart = result.suffixStartOffset {
                        firstLineSuffixStartOffset = line.contentStart + localSuffixStart
                        firstLineSuffixDelta = result.suffixDelta
                    }
                }
                totalDelta += result.totalDelta
            }
        } else {
            let indicesToComment = nonEmptyIndices.isEmpty ? [firstIdx] : nonEmptyIndices
            let commonIndent = indicesToComment.map { leadingWhitespaceUTF16Length(of: lines[$0].content) }.min() ?? 0
            let commentSet = Set(indicesToComment)

            for (offset, idx) in targetIndices.enumerated() {
                let line = lines[idx]
                if !commentSet.contains(idx) {
                    updatedContents.append(line.content)
                    continue
                }
                let (newLine, delta) = commentLine(line.content, atUTF16Indent: commonIndent, syntax: syntax)
                updatedContents.append(newLine)
                if offset == 0 {
                    firstLineEditOffset = line.contentStart + min(commonIndent, line.content.utf16.count)
                    firstLinePrefixDelta = syntax.prefix.utf16.count + 1
                }
                totalDelta += delta
            }
        }

        let replacementText = updatedContents.joined(separator: "\n")
        let newTextLength = nsText.length - affectedRange.length + replacementText.utf16.count

        func adjustFirstLinePosition(_ position: Int, shiftAtBoundary: Bool) -> Int {
            var adjusted = position
            let shouldShiftPrefix = shiftAtBoundary ? (position >= firstLineEditOffset) : (position > firstLineEditOffset)
            if shouldShiftPrefix {
                adjusted = max(firstLineEditOffset, position + firstLinePrefixDelta)
            }
            if let suffixStart = firstLineSuffixStartOffset, firstLineSuffixDelta < 0 {
                let suffixEnd = suffixStart - firstLineSuffixDelta
                if position >= suffixEnd {
                    adjusted += firstLineSuffixDelta
                } else if position > suffixStart {
                    adjusted -= (position - suffixStart)
                }
            }
            return adjusted
        }

        let newSelection: NSRange
        if safeSelection.length == 0 {
            let rawLoc = adjustFirstLinePosition(safeSelection.location, shiftAtBoundary: true)
            newSelection = NSRange(location: min(max(0, rawLoc), newTextLength), length: 0)
        } else {
            let newStart = adjustFirstLinePosition(safeSelection.location, shiftAtBoundary: false)
            let rawEnd = NSMaxRange(safeSelection) + totalDelta
            let clampedStart = min(max(0, newStart), newTextLength)
            let clampedEnd = min(max(clampedStart, rawEnd), newTextLength)
            newSelection = NSRange(location: clampedStart, length: clampedEnd - clampedStart)
        }

        return EditorEdit(
            replacementRange: affectedRange,
            replacementText: replacementText,
            selectedRange: newSelection
        )
    }

    // MARK: - 4. Move Lines Up / Down

    public static func moveLines(
        _ direction: LineMoveDirection,
        in text: String,
        selection: NSRange
    ) -> EditorEdit? {
        let nsText = text as NSString
        let safeSelection = clampedRange(selection, maxLength: nsText.length)
        let lines = splitLines(in: nsText)
        let (firstIdx, lastIdx) = intersectedLineIndices(in: lines, selection: safeSelection)

        switch direction {
        case .up:
            guard firstIdx > 0 else { return nil }
            let neighbor = lines[firstIdx - 1]
            let blockText = lines[firstIdx...lastIdx].map(\.content).joined(separator: "\n")
            let replacementRange = NSRange(
                location: neighbor.contentStart,
                length: lines[lastIdx].contentEnd - neighbor.contentStart
            )
            let replacementText = blockText + "\n" + neighbor.content
            let shift = -(neighbor.contentLength + 1)
            let newLoc = max(0, safeSelection.location + shift)
            let newEnd = min(nsText.length, max(newLoc, NSMaxRange(safeSelection) + shift))
            return EditorEdit(
                replacementRange: replacementRange,
                replacementText: replacementText,
                selectedRange: NSRange(location: newLoc, length: newEnd - newLoc)
            )

        case .down:
            guard lastIdx < lines.count - 1 else { return nil }
            let neighbor = lines[lastIdx + 1]
            let blockText = lines[firstIdx...lastIdx].map(\.content).joined(separator: "\n")
            let replacementRange = NSRange(
                location: lines[firstIdx].contentStart,
                length: neighbor.contentEnd - lines[firstIdx].contentStart
            )
            let replacementText = neighbor.content + "\n" + blockText
            let shift = neighbor.contentLength + 1
            let newLoc = min(nsText.length, safeSelection.location + shift)
            let newEnd = min(nsText.length, max(newLoc, NSMaxRange(safeSelection) + shift))
            return EditorEdit(
                replacementRange: replacementRange,
                replacementText: replacementText,
                selectedRange: NSRange(location: newLoc, length: newEnd - newLoc)
            )
        }
    }

    // MARK: - 5. Matching Bracket Finder

    public static func findMatchingBracket(
        in text: String,
        caretLocation: Int,
        maxScanDistance: Int = 50_000
    ) -> BracketMatch? {
        let nsText = text as NSString
        guard nsText.length >= 2 else { return nil }
        let clampedCaret = min(max(0, caretLocation), nsText.length)

        if clampedCaret > 0,
           let match = matchBracket(at: clampedCaret - 1, in: nsText, maxScanDistance: maxScanDistance) {
            return match
        }
        if clampedCaret < nsText.length,
           let match = matchBracket(at: clampedCaret, in: nsText, maxScanDistance: maxScanDistance) {
            return match
        }
        return nil
    }

    // MARK: - Private Helpers

    private struct LineSpan {
        let contentStart: Int
        let contentLength: Int
        let content: String

        var contentEnd: Int { contentStart + contentLength }
    }

    private static func splitLines(in nsText: NSString) -> [LineSpan] {
        var result: [LineSpan] = []
        var lineStart = 0
        let total = nsText.length

        var index = 0
        while index < total {
            if nsText.character(at: index) == 0x000A {
                let len = index - lineStart
                let content = nsText.substring(with: NSRange(location: lineStart, length: len))
                result.append(LineSpan(contentStart: lineStart, contentLength: len, content: content))
                lineStart = index + 1
            }
            index += 1
        }

        let tailLen = total - lineStart
        let tailContent = nsText.substring(with: NSRange(location: lineStart, length: tailLen))
        result.append(LineSpan(contentStart: lineStart, contentLength: tailLen, content: tailContent))
        return result
    }

    private static func intersectedLineIndices(in lines: [LineSpan], selection: NSRange) -> (Int, Int) {
        let startLoc = selection.location
        let endLoc: Int
        if selection.length > 0 {
            let rawEnd = NSMaxRange(selection)
            // Exclude a trailing line when the selection ends right at the start of that line
            if let trailingLineIdx = lines.firstIndex(where: { $0.contentStart == rawEnd }), trailingLineIdx > 0 {
                endLoc = max(startLoc, rawEnd - 1)
            } else {
                endLoc = rawEnd
            }
        } else {
            endLoc = startLoc
        }

        var firstIdx = 0
        var lastIdx = lines.count - 1

        for (idx, line) in lines.enumerated() {
            if startLoc >= line.contentStart && startLoc <= line.contentEnd {
                firstIdx = idx
                break
            }
        }
        for (idx, line) in lines.enumerated() {
            if endLoc >= line.contentStart && endLoc <= line.contentEnd {
                lastIdx = idx
                break
            }
        }

        return (firstIdx, max(firstIdx, lastIdx))
    }

    private static func isLineCommented(_ line: String, syntax: CommentSyntax) -> Bool {
        let core = line.hasSuffix("\r") ? line.dropLast() : Substring(line)
        let trimmedLeading = core.drop(while: { $0 == " " || $0 == "\t" })
        guard trimmedLeading.hasPrefix(syntax.prefix) else { return false }
        if let suffix = syntax.suffix {
            let trimmedBoth = trimmedLeading.reversed().drop(while: { $0 == " " || $0 == "\t" })
            let suffixReversed = suffix.reversed()
            guard trimmedBoth.starts(with: suffixReversed) else { return false }
            return trimmedLeading.count >= syntax.prefix.count + suffix.count
        }
        return true
    }

    private static func commentLine(
        _ line: String,
        atUTF16Indent indent: Int,
        syntax: CommentSyntax
    ) -> (String, Int) {
        let hasCR = line.hasSuffix("\r")
        let core = hasCR ? String(line.dropLast()) : line
        let cr = hasCR ? "\r" : ""
        let nsCore = core as NSString
        let insertOffset = min(indent, nsCore.length)
        let leading = nsCore.substring(to: insertOffset)
        let rest = nsCore.substring(from: insertOffset)

        if let suffix = syntax.suffix {
            let updated = leading + syntax.prefix + " " + rest + " " + suffix + cr
            return (updated, updated.utf16.count - (line as NSString).length)
        } else {
            let updated = leading + syntax.prefix + " " + rest + cr
            return (updated, updated.utf16.count - (line as NSString).length)
        }
    }

    private static func uncommentLine(
        _ line: String,
        syntax: CommentSyntax
    ) -> (line: String, editLocalOffset: Int, prefixDelta: Int, suffixStartOffset: Int?, suffixDelta: Int, totalDelta: Int) {
        let hasCR = line.hasSuffix("\r")
        let core = hasCR ? String(line.dropLast()) : line
        let cr = hasCR ? "\r" : ""
        let nsCore = core as NSString
        let indentLen = leadingWhitespaceUTF16Length(of: core)
        let leading = nsCore.substring(to: indentLen)
        var body = nsCore.substring(from: indentLen)

        let prefixRemovedUTF16: Int
        if body.hasPrefix(syntax.prefix + " ") {
            body.removeFirst(syntax.prefix.count + 1)
            prefixRemovedUTF16 = syntax.prefix.utf16.count + 1
        } else if body.hasPrefix(syntax.prefix) {
            body.removeFirst(syntax.prefix.count)
            prefixRemovedUTF16 = syntax.prefix.utf16.count
        } else {
            prefixRemovedUTF16 = 0
        }

        var suffixStartOffset: Int?
        var suffixRemovedUTF16 = 0
        if let suffix = syntax.suffix {
            var trailingWhitespace = ""
            while let last = body.last, last == " " || last == "\t" {
                trailingWhitespace.insert(body.removeLast(), at: trailingWhitespace.startIndex)
            }
            let bodyBeforeSuffixUTF16 = body.utf16.count
            if body.hasSuffix(" " + suffix) {
                body.removeLast(suffix.count + 1)
                suffixRemovedUTF16 = suffix.utf16.count + 1
            } else if body.hasSuffix(suffix) {
                body.removeLast(suffix.count)
                suffixRemovedUTF16 = suffix.utf16.count
            }
            if suffixRemovedUTF16 > 0 {
                suffixStartOffset = indentLen + prefixRemovedUTF16 + (bodyBeforeSuffixUTF16 - suffixRemovedUTF16)
            }
            body += trailingWhitespace
        }

        let updated = leading + body + cr
        let totalDelta = -(prefixRemovedUTF16 + suffixRemovedUTF16)
        return (updated, indentLen, -prefixRemovedUTF16, suffixStartOffset, -suffixRemovedUTF16, totalDelta)
    }

    private static func leadingWhitespaceUTF16Length(of line: String) -> Int {
        let nsLine = line as NSString
        var idx = 0
        while idx < nsLine.length {
            let ch = nsLine.character(at: idx)
            if ch == 0x0020 || ch == 0x0009 {
                idx += 1
            } else {
                break
            }
        }
        return idx
    }

    private static func matchBracket(
        at position: Int,
        in nsText: NSString,
        maxScanDistance: Int
    ) -> BracketMatch? {
        let ch = nsText.character(at: position)
        let openAndClose: (open: unichar, close: unichar, forward: Bool)? = switch ch {
        case 0x0028: (0x0028, 0x0029, true)  // (
        case 0x0029: (0x0028, 0x0029, false) // )
        case 0x005B: (0x005B, 0x005D, true)  // [
        case 0x005D: (0x005B, 0x005D, false) // ]
        case 0x007B: (0x007B, 0x007D, true)  // {
        case 0x007D: (0x007B, 0x007D, false) // }
        default: nil
        }

        guard let (openChar, closeChar, forward) = openAndClose else { return nil }
        var depth = 1

        if forward {
            let upperBound = min(nsText.length, position + 1 + maxScanDistance)
            var idx = position + 1
            while idx < upperBound {
                let current = nsText.character(at: idx)
                if current == openChar {
                    depth += 1
                } else if current == closeChar {
                    depth -= 1
                    if depth == 0 {
                        return BracketMatch(openLocation: position, closeLocation: idx)
                    }
                }
                idx += 1
            }
        } else {
            let lowerBound = max(0, position - maxScanDistance)
            var idx = position - 1
            while idx >= lowerBound {
                let current = nsText.character(at: idx)
                if current == closeChar {
                    depth += 1
                } else if current == openChar {
                    depth -= 1
                    if depth == 0 {
                        return BracketMatch(openLocation: idx, closeLocation: position)
                    }
                }
                idx -= 1
            }
        }

        return nil
    }

    private static func isIdentifierCodeUnit(_ codeUnit: unichar) -> Bool {
        if codeUnit == 0x005F { // '_'
            return true
        }
        guard let scalar = UnicodeScalar(codeUnit) else { return false }
        return CharacterSet.alphanumerics.contains(scalar)
    }

    private static func clampedRange(_ range: NSRange, maxLength: Int) -> NSRange {
        guard range.location != NSNotFound else {
            return NSRange(location: 0, length: 0)
        }
        let loc = min(max(0, range.location), maxLength)
        let len = min(max(0, range.length), maxLength - loc)
        return NSRange(location: loc, length: len)
    }
}
