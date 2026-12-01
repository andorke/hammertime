import AppKit
import HammertimeCore

@MainActor
enum StageMarkdownRenderer {
    static func renderHTML(markdown: String, title: String = "Preview") -> String {
        let bgHex = colorHex(HTColors.mainBackground)
        let cardHex = colorHex(HTColors.islandSurface)
        let borderHex = colorHex(HTColors.islandBorder)
        let fgHex = colorHex(HTColors.textPrimary)
        let mutedHex = colorHex(HTColors.textSecondary)
        let accentHex = colorHex(HTColors.accent)

        let bodyHTML = convertMarkdownToSafeHTML(markdown)
        let safeTitle = escapeHTML(title)

        return """
        <!doctype html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(safeTitle)</title>
        <style>
          :root {
            --bg: \(bgHex);
            --card: \(cardHex);
            --border: \(borderHex);
            --fg: \(fgHex);
            --muted: \(mutedHex);
            --accent: \(accentHex);
          }
          * { box-sizing: border-box; }
          body {
            margin: 0;
            padding: 20px 24px 40px;
            background: var(--bg);
            color: var(--fg);
            font: 13.5px/1.65 -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif;
            word-wrap: break-word;
          }
          h1, h2, h3, h4 { margin: 1.2em 0 0.5em; line-height: 1.3; font-weight: 600; }
          h1 { font-size: 1.55em; border-bottom: 1px solid var(--border); padding-bottom: 6px; }
          h2 { font-size: 1.3em; }
          h3 { font-size: 1.12em; }
          p { margin: 0.6em 0; }
          a { color: var(--accent); text-decoration: none; }
          a:hover { text-decoration: underline; }
          code {
            font: 12px/1.45 "SF Mono", ui-monospace, Menlo, monospace;
            background: var(--card);
            border: 1px solid var(--border);
            border-radius: 4px;
            padding: 1px 5px;
          }
          pre {
            background: var(--card);
            border: 1px solid var(--border);
            border-radius: 8px;
            padding: 12px 14px;
            overflow-x: auto;
          }
          pre code { border: none; padding: 0; background: transparent; }
          blockquote {
            margin: 0.8em 0;
            padding: 4px 12px;
            border-left: 3px solid var(--accent);
            color: var(--muted);
            background: var(--card);
            border-radius: 0 6px 6px 0;
          }
          ul, ol { margin: 0.5em 0; padding-left: 22px; }
          li { margin: 0.25em 0; }
          hr { border: none; border-top: 1px solid var(--border); margin: 1.4em 0; }
        </style>
        </head>
        <body>
        \(bodyHTML)
        </body>
        </html>
        """
    }

    private static func convertMarkdownToSafeHTML(_ markdown: String) -> String {
        let lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
        var out: [String] = []
        var inCodeFence = false
        var codeBuffer: [String] = []
        var inUnorderedList = false
        var inOrderedList = false

        func closeLists() {
            if inUnorderedList { out.append("</ul>"); inUnorderedList = false }
            if inOrderedList { out.append("</ol>"); inOrderedList = false }
        }

        for rawLine in lines {
            let line = String(rawLine)
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("```") {
                if inCodeFence {
                    out.append("<pre><code>\(escapeHTML(codeBuffer.joined(separator: "\n")))</code></pre>")
                    codeBuffer.removeAll()
                    inCodeFence = false
                } else {
                    closeLists()
                    inCodeFence = true
                }
                continue
            }

            if inCodeFence {
                codeBuffer.append(line)
                continue
            }

            if trimmed.isEmpty {
                closeLists()
                continue
            }

            if trimmed == "---" || trimmed == "***" || trimmed == "___" {
                closeLists()
                out.append("<hr>")
                continue
            }

            if trimmed.hasPrefix("#### ") {
                closeLists()
                out.append("<h4>\(formatInline(String(trimmed.dropFirst(5))))</h4>")
                continue
            }
            if trimmed.hasPrefix("### ") {
                closeLists()
                out.append("<h3>\(formatInline(String(trimmed.dropFirst(4))))</h3>")
                continue
            }
            if trimmed.hasPrefix("## ") {
                closeLists()
                out.append("<h2>\(formatInline(String(trimmed.dropFirst(3))))</h2>")
                continue
            }
            if trimmed.hasPrefix("# ") {
                closeLists()
                out.append("<h1>\(formatInline(String(trimmed.dropFirst(2))))</h1>")
                continue
            }

            if trimmed.hasPrefix("> ") {
                closeLists()
                out.append("<blockquote>\(formatInline(String(trimmed.dropFirst(2))))</blockquote>")
                continue
            }

            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                if inOrderedList { out.append("</ol>"); inOrderedList = false }
                if !inUnorderedList { out.append("<ul>"); inUnorderedList = true }
                out.append("<li>\(formatInline(String(trimmed.dropFirst(2))))</li>")
                continue
            }

            if let dotIdx = trimmed.firstIndex(of: "."),
               dotIdx > trimmed.startIndex,
               trimmed[..<dotIdx].allSatisfy(\.isNumber),
               trimmed.index(after: dotIdx) < trimmed.endIndex,
               trimmed[trimmed.index(after: dotIdx)] == " " {
                if inUnorderedList { out.append("</ul>"); inUnorderedList = false }
                if !inOrderedList { out.append("<ol>"); inOrderedList = true }
                let after = trimmed.index(dotIdx, offsetBy: 2)
                out.append("<li>\(formatInline(String(trimmed[after...])))</li>")
                continue
            }

            closeLists()
            out.append("<p>\(formatInline(trimmed))</p>")
        }

        if inCodeFence {
            out.append("<pre><code>\(escapeHTML(codeBuffer.joined(separator: "\n")))</code></pre>")
        }
        closeLists()
        return out.joined(separator: "\n")
    }

    private static func formatInline(_ raw: String) -> String {
        // Escape all HTML first so raw tags cannot inject scripts/markup
        var text = escapeHTML(raw)

        // Inline code: `code`
        text = replaceRegex(in: text, pattern: "`([^`]+)`") { match in
            "<code>\(match[1])</code>"
        }

        // Bold: **text**
        text = replaceRegex(in: text, pattern: "\\*\\*([^*]+)\\*\\*") { match in
            "<strong>\(match[1])</strong>"
        }

        // Links: [label](url) — permit only http, https, or relative # anchors
        text = replaceRegex(in: text, pattern: "\\[([^\\]]+)\\]\\(([^\\)]+)\\)") { match in
            let label = match[1]
            let href = match[2].trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = href.lowercased()
            if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("#") {
                return "<a href=\"\(href)\">\(label)</a>"
            }
            return label
        }

        return text
    }

    private static func replaceRegex(
        in input: String,
        pattern: String,
        transform: ([String]) -> String
    ) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return input }
        let ns = input as NSString
        let matches = regex.matches(in: input, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return input }
        var result = ""
        var cursor = 0
        for m in matches {
            if m.range.location > cursor {
                result += ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
            }
            var groups: [String] = []
            for i in 0..<m.numberOfRanges {
                let r = m.range(at: i)
                groups.append(r.location == NSNotFound ? "" : ns.substring(with: r))
            }
            result += transform(groups)
            cursor = m.range.location + m.range.length
        }
        if cursor < ns.length {
            result += ns.substring(from: cursor)
        }
        return result
    }

    static func escapeHTML(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    private static func colorHex(_ color: NSColor) -> String {
        let appearance = NSApp.effectiveAppearance
        let resolved = color.resolvedColor(for: appearance).usingColorSpace(.sRGB) ?? color
        let r = Int(round(min(max(resolved.redComponent, 0), 1) * 255))
        let g = Int(round(min(max(resolved.greenComponent, 0), 1) * 255))
        let b = Int(round(min(max(resolved.blueComponent, 0), 1) * 255))
        return String(format: "#%02x%02x%02x", r, g, b)
    }
}
