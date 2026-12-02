import Foundation

/// Normalizes raw user prompts from CLI agent transcripts/hooks into concise, readable Russian
/// (or fallback English) session titles, filtering out wrapper tags, slash commands, URLs,
/// and low-signal acknowledgements ("ок", "го", "apply", "подтверждаю", etc.).
public enum SessionTitleFormatter {
    private static let lowSignalExact: Set<String> = [
        "ок", "окей", "ok", "okay",
        "да", "давай", "го", "погнали", "ага", "угу", "yes", "yep", "yeah", "go",
        "нет", "неа", "no", "nope",
        "накати", "поставь туда", "поставь", "делай", "продолжай", "дальше",
        "apply", "го apply", "давай apply", "подтверждаю", "подвтерждаю", "подтвердил",
        "хорошо", "ладно", "супер", "норм", "отлично", "класс", "круто", "готово",
        "спс", "спасибо", "thanks", "thx", "ty", "lgtm", "done",
        "стоп", "стопэ", "стой", "жди", "жди пока", "выключай",
        "коммит", "пуш", "коммит и пуш", "коммит и пуш сделай", "закоммить и запушь",
        "сделай коммит", "запушь", "проверь", "чекни", "глянь",
    ]

    private static let leadingSlashCommands: [String] = [
        "/openspec-propose", "/openspec-apply", "/openspec-update", "/openspec-explore",
        "/openspec-verify", "/openspec-archive", "/openspec",
        "/grill-me", "/teamwork", "/schedule", "/compact", "/browser", "/prompt",
        "/commit", "/swarm", "/boost", "/learn", "/plan", "/goal",
    ]

    public static func containsCyrillic(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            let v = scalar.value
            return (v >= 0x0400 && v <= 0x04FF) || (v >= 0x0500 && v <= 0x052F)
        }
    }

    public static func isLowSignalPrompt(_ raw: String) -> Bool {
        guard let cleaned = cleanPromptText(raw) else { return true }
        let normalized = cleaned
            .lowercased()
            .trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines))
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        if normalized.isEmpty { return true }
        if lowSignalExact.contains(normalized) { return true }
        let alnumCount = normalized.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.count
        if alnumCount < 4 { return true }
        return false
    }

    /// Strips agent XML wrappers (`<USER_REQUEST>`, `<CONTEXT_SUMMARY>`, `<ADDITIONAL_METADATA>`),
    /// leading slash commands, list markers, and leading raw URLs when text follows.
    public static func cleanPromptText(_ raw: String?) -> String? {
        guard var text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return nil
        }

        // If wrapped in <USER_REQUEST>...</USER_REQUEST>, extract the inner request body.
        if let startRange = text.range(of: "<USER_REQUEST>") {
            let afterStart = text[startRange.upperBound...]
            if let endRange = afterStart.range(of: "</USER_REQUEST>") {
                text = String(afterStart[..<endRange.lowerBound])
            } else {
                text = String(afterStart)
            }
        }

        // Strip trailing <ADDITIONAL_METADATA> or <CONTEXT_SUMMARY> blocks if any remain.
        for marker in ["<ADDITIONAL_METADATA>", "<CONTEXT_SUMMARY>"] {
            if let range = text.range(of: marker) {
                let prefix = String(text[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !prefix.isEmpty {
                    text = prefix
                }
            }
        }

        // Collapse newlines/tabs into single spaces.
        text = text
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !text.isEmpty else { return nil }

        // Strip leading slash command if followed by real prompt text.
        let lower = text.lowercased()
        for cmd in leadingSlashCommands {
            if lower.hasPrefix(cmd + " ") {
                let rest = String(text.dropFirst(cmd.count)).trimmingCharacters(in: .whitespaces)
                if !rest.isEmpty {
                    text = rest
                }
                break
            }
        }

        // Strip leading list numbering/bullets (e.g. "1. ", "1) ", "- ", "• ", "> ").
        text = stripLeadingListMarkers(text)

        // Strip leading raw URL if meaningful text follows after it.
        if let firstSpace = text.firstIndex(of: " ") {
            let firstToken = String(text[..<firstSpace]).lowercased()
            if firstToken.hasPrefix("http://") || firstToken.hasPrefix("https://") {
                let rest = String(text[text.index(after: firstSpace)...]).trimmingCharacters(in: .whitespaces)
                if rest.count >= 4 {
                    text = stripLeadingListMarkers(rest)
                }
            }
        }

        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// Formats a cleaned prompt into a crisp single-line title truncated cleanly on a word boundary.
    public static func format(_ raw: String?, maxLength: Int = 46) -> String? {
        guard var cleaned = cleanPromptText(raw) else { return nil }
        cleaned = capitalizeFirstLetter(cleaned)
        guard cleaned.count > maxLength else { return cleaned }

        let targetCount = max(1, maxLength - 1)
        let prefix = String(cleaned.prefix(targetCount))
        let cut: String
        if let lastSpace = prefix.lastIndex(of: " "),
           prefix.distance(from: lastSpace, to: prefix.endIndex) <= 14,
           prefix.distance(from: prefix.startIndex, to: lastSpace) >= max(8, targetCount / 2) {
            cut = String(prefix[..<lastSpace])
        } else {
            cut = prefix
        }
        let trimmed = cut.trimmingCharacters(in: CharacterSet(charactersIn: " ,:;-–—([\"'"))
        return (trimmed.isEmpty ? prefix : trimmed) + "…"
    }

    /// Picks the best human-readable title from ordered candidates (newest/most relevant first):
    /// 1) First meaningful Cyrillic candidate
    /// 2) First meaningful non-Cyrillic candidate
    /// 3) First Cyrillic candidate (even short, e.g. "Всем привет")
    /// 4) Fallback title (e.g. DB auto-title)
    public static func selectBestTitle(
        candidates: [String?],
        fallbackTitle: String? = nil,
        maxLength: Int = 46
    ) -> String? {
        let cleanedCandidates = candidates.compactMap { cleanPromptText($0) }
        if let cyrillicMeaningful = cleanedCandidates.first(where: { containsCyrillic($0) && !isLowSignalPrompt($0) }) {
            return format(cyrillicMeaningful, maxLength: maxLength)
        }
        if let anyMeaningful = cleanedCandidates.first(where: { !isLowSignalPrompt($0) }) {
            // If fallback itself has Cyrillic and is meaningful, prefer Cyrillic fallback over English prompt.
            if let fb = cleanPromptText(fallbackTitle), containsCyrillic(fb), !isLowSignalPrompt(fb) {
                return format(fb, maxLength: maxLength)
            }
            return format(anyMeaningful, maxLength: maxLength)
        }
        if let anyCyrillic = cleanedCandidates.first(where: { containsCyrillic($0) }) {
            return format(anyCyrillic, maxLength: maxLength)
        }
        if let fb = format(fallbackTitle, maxLength: maxLength) {
            return fb
        }
        return cleanedCandidates.first.flatMap { format($0, maxLength: maxLength) }
    }

    private static func stripLeadingListMarkers(_ input: String) -> String {
        var text = input.trimmingCharacters(in: .whitespaces)
        for _ in 0..<2 {
            if text.hasPrefix("- ") || text.hasPrefix("• ") || text.hasPrefix("> ") || text.hasPrefix("* ") {
                text = String(text.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                continue
            }
            // Match "1. " or "1) " or "12. "
            var idx = text.startIndex
            var digits = 0
            while idx < text.endIndex && text[idx].isNumber && digits < 3 {
                idx = text.index(after: idx)
                digits += 1
            }
            if digits > 0, idx < text.endIndex, (text[idx] == "." || text[idx] == ")") {
                let afterPunct = text.index(after: idx)
                if afterPunct < text.endIndex && text[afterPunct] == " " {
                    text = String(text[text.index(after: afterPunct)...]).trimmingCharacters(in: .whitespaces)
                    continue
                }
            }
            break
        }
        return text
    }

    private static func capitalizeFirstLetter(_ text: String) -> String {
        guard let first = text.first else { return text }
        let upper = String(first).uppercased()
        return upper + text.dropFirst()
    }
}
