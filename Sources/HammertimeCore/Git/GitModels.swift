import Foundation

public struct GitStashEntry: Identifiable, Sendable, Equatable {
    public var id: String { reference }
    public let index: Int
    public let reference: String
    public let branch: String?
    public let message: String

    public init(
        index: Int,
        reference: String,
        branch: String? = nil,
        message: String
    ) {
        self.index = index
        self.reference = reference
        self.branch = branch
        self.message = message
    }
}

public enum GitStashParser {
    public static func parse(_ output: String) -> [GitStashEntry] {
        var entries: [GitStashEntry] = []

        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = String(rawLine)
            guard !line.isEmpty else { continue }

            let parts = line.split(separator: "\u{1F}", maxSplits: 1, omittingEmptySubsequences: false)
            let reference = String(parts[0]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !reference.isEmpty else { continue }

            let subject = parts.count > 1
                ? String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
                : ""
            let index = parseIndex(from: reference) ?? entries.count
            let (branch, message) = parseSubject(subject)

            entries.append(
                GitStashEntry(
                    index: index,
                    reference: reference,
                    branch: branch,
                    message: message.isEmpty ? reference : message
                )
            )
        }

        return entries
    }

    private static func parseIndex(from reference: String) -> Int? {
        guard let openBrace = reference.firstIndex(of: "{"),
              let closeBrace = reference.lastIndex(of: "}"),
              openBrace < closeBrace
        else {
            return nil
        }
        let numberSlice = reference[reference.index(after: openBrace)..<closeBrace]
        return Int(numberSlice)
    }

    private static func parseSubject(_ subject: String) -> (branch: String?, message: String) {
        guard !subject.isEmpty else { return (nil, "") }

        let prefixes = ["WIP on ", "On "]
        for prefix in prefixes where subject.hasPrefix(prefix) {
            let remainder = subject.dropFirst(prefix.count)
            if let separatorRange = remainder.range(of: ": ") {
                let rawBranch = String(remainder[..<separatorRange.lowerBound])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let rawMessage = String(remainder[separatorRange.upperBound...])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let branch = (rawBranch.isEmpty || rawBranch == "(no branch)") ? nil : rawBranch
                return (branch, rawMessage.isEmpty ? subject : rawMessage)
            }
        }

        return (nil, subject)
    }
}
