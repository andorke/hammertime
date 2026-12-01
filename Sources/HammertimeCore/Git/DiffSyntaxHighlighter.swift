import Foundation

public enum SyntaxLanguage: String, Sendable, Equatable, Hashable, CaseIterable {
    case kotlin
    case swift
    case json
    case java
    case rust
    case scala
    case python
    case bash
    case markdown
    case javascript
    case typescript
    case css
    case html
    case go
    case c
    case cpp
    case objc
    case csharp
    case ruby
    case php
    case sql
    case yaml
    case toml
    case xml
    case groovy
    case dockerfile
    case makefile
    case proto
    case graphql
    case hcl
    case dart
    case zig
    case lua
    case elixir
    case nix
    case ini

    public var displayName: String {
        switch self {
        case .kotlin: "Kotlin"
        case .swift: "Swift"
        case .json: "JSON"
        case .java: "Java"
        case .rust: "Rust"
        case .scala: "Scala"
        case .python: "Python"
        case .bash: "Bash"
        case .markdown: "Markdown"
        case .javascript: "JavaScript"
        case .typescript: "TypeScript"
        case .css: "CSS"
        case .html: "HTML"
        case .go: "Go"
        case .c: "C"
        case .cpp: "C++"
        case .objc: "Objective-C"
        case .csharp: "C#"
        case .ruby: "Ruby"
        case .php: "PHP"
        case .sql: "SQL"
        case .yaml: "YAML"
        case .toml: "TOML"
        case .xml: "XML"
        case .groovy: "Groovy"
        case .dockerfile: "Dockerfile"
        case .makefile: "Makefile"
        case .proto: "Protobuf"
        case .graphql: "GraphQL"
        case .hcl: "HCL"
        case .dart: "Dart"
        case .zig: "Zig"
        case .lua: "Lua"
        case .elixir: "Elixir"
        case .nix: "Nix"
        case .ini: "INI"
        }
    }

    public static func detect(for fileURL: URL) -> SyntaxLanguage? {
        detect(fileName: fileURL.lastPathComponent)
    }

    public static func detect(fileName: String) -> SyntaxLanguage? {
        let lowerName = fileName.lowercased()
        if lowerName.isEmpty { return nil }

        // Exact / prefix filenames first
        switch lowerName {
        case "dockerfile", "containerfile":
            return .dockerfile
        case "makefile", "gnumakefile", "bsdmakefile":
            return .makefile
        case "jenkinsfile":
            return .groovy
        case "gemfile", "rakefile", "podfile", "vagrantfile", "fastfile", "appfile", "matchfile", "gymfile", "brewfile":
            return .ruby
        case "package.resolved":
            return .json
        case "cargo.lock":
            return .toml
        case ".bashrc", ".bash_profile", ".zshrc", ".zprofile", ".zshenv", ".profile", ".kshrc":
            return .bash
        case ".gitconfig", ".editorconfig", ".npmrc", ".yarnrc", ".env":
            return .ini
        default:
            break
        }

        if lowerName.hasPrefix("dockerfile.") || lowerName.hasPrefix("containerfile.") {
            return .dockerfile
        }
        if lowerName.hasPrefix(".env.") {
            return .ini
        }
        if lowerName.hasSuffix(".gradle.kts") {
            return .kotlin
        }

        guard let dotIndex = lowerName.lastIndex(of: "."), dotIndex < lowerName.index(before: lowerName.endIndex) else {
            return nil
        }
        let ext = String(lowerName[lowerName.index(after: dotIndex)...])
        return fromExtension(ext)
    }

    public static func fromFenceTag(_ rawTag: String) -> SyntaxLanguage? {
        let cleaned = rawTag
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "," || $0 == "{" })
            .first
            .map(String.init) ?? ""
        guard !cleaned.isEmpty else { return nil }
        if let exact = SyntaxLanguage(rawValue: cleaned) {
            return exact
        }
        switch cleaned {
        case "kt", "kts": return .kotlin
        case "js", "jsx", "mjs", "cjs", "node": return .javascript
        case "ts", "tsx", "mts", "cts": return .typescript
        case "py", "py3", "python3": return .python
        case "rb": return .ruby
        case "rs": return .rust
        case "sh", "shell", "zsh", "fish", "console", "shellsession": return .bash
        case "yml": return .yaml
        case "md", "mdx": return .markdown
        case "c++", "cc", "cxx", "hpp": return .cpp
        case "c#", "cs", "dotnet": return .csharp
        case "objective-c", "objectivec", "obj-c", "mm": return .objc
        case "golang": return .go
        case "docker": return .dockerfile
        case "make", "mk": return .makefile
        case "protobuf": return .proto
        case "gql": return .graphql
        case "terraform", "tf": return .hcl
        case "jsonc", "json5": return .json
        case "scss", "sass", "less": return .css
        case "htm", "vue", "svelte", "astro": return .html
        case "svg", "plist", "xhtml": return .xml
        case "gradle": return .groovy
        case "ex", "exs": return .elixir
        case "dotenv", "env", "properties", "conf", "cfg", "toml-ini": return .ini
        default:
            return fromExtension(cleaned)
        }
    }

    private static func fromExtension(_ ext: String) -> SyntaxLanguage? {
        switch ext {
        case "kt", "kts": return .kotlin
        case "swift": return .swift
        case "json", "jsonc", "json5", "jsonl", "arb", "webmanifest": return .json
        case "java": return .java
        case "rs": return .rust
        case "scala", "sc", "sbt": return .scala
        case "py", "pyw", "pyi", "pyx": return .python
        case "sh", "bash", "zsh", "ksh", "fish": return .bash
        case "md", "markdown", "mdx": return .markdown
        case "js", "jsx", "mjs", "cjs": return .javascript
        case "ts", "tsx", "mts", "cts": return .typescript
        case "css", "scss", "sass", "less": return .css
        case "html", "htm", "vue", "svelte", "astro": return .html
        case "go": return .go
        case "c", "h": return .c
        case "cpp", "cc", "cxx", "hpp", "hh", "hxx", "ipp": return .cpp
        case "m", "mm": return .objc
        case "cs": return .csharp
        case "rb", "rake", "gemspec", "podspec": return .ruby
        case "php", "phtml": return .php
        case "sql": return .sql
        case "yaml", "yml": return .yaml
        case "toml": return .toml
        case "xml", "svg", "plist", "xhtml", "xaml", "csproj", "fsproj", "vbproj", "storyboard", "xib": return .xml
        case "groovy", "gradle": return .groovy
        case "dockerfile": return .dockerfile
        case "mk", "mak": return .makefile
        case "proto": return .proto
        case "graphql", "gql": return .graphql
        case "tf", "tfvars", "hcl": return .hcl
        case "dart": return .dart
        case "zig": return .zig
        case "lua": return .lua
        case "ex", "exs": return .elixir
        case "nix": return .nix
        case "ini", "cfg", "conf", "properties", "env", "xcconfig": return .ini
        default: return nil
        }
    }
}

public enum SyntaxTokenKind: Sendable, Equatable, Hashable {
    case keyword
    case type
    case function
    case string
    case comment
    case number
    case constant
    case property
    case tag
    case punctuation
}

public struct SyntaxToken: Sendable, Equatable {
    public let range: NSRange
    public let kind: SyntaxTokenKind

    public init(range: NSRange, kind: SyntaxTokenKind) {
        self.range = range
        self.kind = kind
    }
}

public enum DiffIntralineMatcher {
    /// Computes changed UTF-16 ranges between paired old/new lines.
    /// Returns `(nil, nil)` when lines are identical, too long, or differ almost entirely.
    public static func changedRanges(old: String, new: String) -> (old: NSRange?, new: NSRange?) {
        guard old != new else { return (nil, nil) }
        let oldUnits = Array(old.utf16)
        let newUnits = Array(new.utf16)
        let maxLen = max(oldUnits.count, newUnits.count)
        guard maxLen > 0, maxLen <= 2048 else { return (nil, nil) }

        let minLen = min(oldUnits.count, newUnits.count)
        var prefix = 0
        while prefix < minLen && oldUnits[prefix] == newUnits[prefix] {
            prefix += 1
        }
        // Avoid splitting a UTF-16 surrogate pair
        if prefix > 0, isHighSurrogate(oldUnits[prefix - 1]) {
            prefix -= 1
        }

        var suffix = 0
        let remainingMin = min(oldUnits.count - prefix, newUnits.count - prefix)
        while suffix < remainingMin
            && oldUnits[oldUnits.count - 1 - suffix] == newUnits[newUnits.count - 1 - suffix]
        {
            suffix += 1
        }
        if suffix > 0, isLowSurrogate(oldUnits[oldUnits.count - suffix]) {
            suffix -= 1
        }

        let oldChangedLen = oldUnits.count - prefix - suffix
        let newChangedLen = newUnits.count - prefix - suffix

        // Require meaningful shared context so completely unrelated lines don't turn noisy.
        let sharedLen = prefix + suffix
        if sharedLen < 2 && Double(sharedLen) / Double(maxLen) < 0.2 {
            return (nil, nil)
        }
        if Double(max(oldChangedLen, newChangedLen)) / Double(maxLen) > 0.85 && sharedLen < 4 {
            return (nil, nil)
        }

        let oldRange = oldChangedLen > 0 ? NSRange(location: prefix, length: oldChangedLen) : nil
        let newRange = newChangedLen > 0 ? NSRange(location: prefix, length: newChangedLen) : nil
        return (oldRange, newRange)
    }

    /// Computes intraline change ranges aligned with a unified hunk's `[GitDiffLine]`.
    public static func unifiedIntralineRanges(for lines: [GitDiffLine]) -> [NSRange?] {
        var result: [NSRange?] = Array(repeating: nil, count: lines.count)
        var i = 0
        while i < lines.count {
            guard lines[i].kind == .deleted else {
                i += 1
                continue
            }
            let delStart = i
            while i < lines.count && lines[i].kind == .deleted {
                i += 1
            }
            let delEnd = i
            let addStart = i
            while i < lines.count && lines[i].kind == .added {
                i += 1
            }
            let addEnd = i

            let delCount = delEnd - delStart
            let addCount = addEnd - addStart
            if delCount > 0 && delCount == addCount {
                for offset in 0..<delCount {
                    let pair = changedRanges(
                        old: lines[delStart + offset].content,
                        new: lines[addStart + offset].content
                    )
                    result[delStart + offset] = pair.old
                    result[addStart + offset] = pair.new
                }
            }
        }
        return result
    }

    private static func isHighSurrogate(_ unit: UInt16) -> Bool {
        unit >= 0xD800 && unit <= 0xDBFF
    }

    private static func isLowSurrogate(_ unit: UInt16) -> Bool {
        unit >= 0xDC00 && unit <= 0xDFFF
    }
}

public enum DiffSyntaxHighlighter {
    private struct LexerState: Sendable, Equatable {
        var blockCommentDepth: Int = 0
        var inHTMLComment: Bool = false
        var multiLineQuote: UInt16 = 0 // 0 = none, 34 = """, 39 = ''', 96 = `
        var markdownFenceChar: UInt16 = 0 // 0 = none, 96 = `, 126 = ~
        var markdownFenceCount: Int = 0
        var markdownFenceLanguage: SyntaxLanguage? = nil
    }

    /// Highlights unified hunk lines by keeping separate parser states for old (deleted+context)
    /// and new (added+context) streams so deleted code never corrupts highlighting of added code.
    public static func highlightHunkLines(
        _ lines: [GitDiffLine],
        language: SyntaxLanguage?
    ) -> [[SyntaxToken]] {
        guard let language else {
            return Array(repeating: [], count: lines.count)
        }
        var oldState = LexerState()
        var newState = LexerState()
        var result: [[SyntaxToken]] = []
        result.reserveCapacity(lines.count)

        for line in lines {
            switch line.kind {
            case .context:
                let tokens = highlightLine(line.content, language: language, state: &newState)
                oldState = newState
                result.append(tokens)
            case .deleted:
                let tokens = highlightLine(line.content, language: language, state: &oldState)
                result.append(tokens)
            case .added:
                let tokens = highlightLine(line.content, language: language, state: &newState)
                result.append(tokens)
            }
        }

        return result
    }

    /// Highlights a contiguous list of source lines (such as one side of a side-by-side diff).
    public static func highlightLines(
        _ lines: [String],
        language: SyntaxLanguage?
    ) -> [[SyntaxToken]] {
        guard let language else {
            return Array(repeating: [], count: lines.count)
        }
        var state = LexerState()
        return lines.map { highlightLine($0, language: language, state: &state) }
    }

    // MARK: - Line Dispatch

    private static func highlightLine(
        _ line: String,
        language: SyntaxLanguage,
        state: inout LexerState
    ) -> [SyntaxToken] {
        let units = Array(line.utf16)
        guard !units.isEmpty else { return [] }
        // Guard extremely long minified lines against excessive work
        guard units.count <= 4096 else { return [] }

        switch language {
        case .json:
            return tokenizeJSON(units, state: &state)
        case .html, .xml:
            return tokenizeMarkup(units, state: &state)
        case .css:
            return tokenizeCSS(units, state: &state)
        case .markdown:
            return tokenizeMarkdown(units, state: &state)
        case .bash:
            return tokenizeBash(units)
        case .yaml:
            return tokenizeYAML(units)
        case .toml:
            return tokenizeTOML(units, state: &state)
        case .ini:
            return tokenizeINI(units)
        case .dockerfile:
            return tokenizeDockerfile(units)
        case .makefile:
            return tokenizeMakefile(units)
        default:
            return tokenizeCode(units, spec: codeSpec(for: language), state: &state)
        }
    }

    // MARK: - General Code Lexer

    private struct CodeLanguageSpec: Sendable {
        let keywords: Set<String>
        let builtinTypes: Set<String>
        let constants: Set<String>
        let hasSlashSlash: Bool
        let hasBlockComment: Bool
        let nestedBlockComments: Bool
        let hasHashComment: Bool
        let hasDashDashComment: Bool
        let hasTripleDoubleQuote: Bool
        let hasTripleSingleQuote: Bool
        let hasSingleQuoteString: Bool
        let hasBacktickString: Bool
        let hasRustFeatures: Bool
        let hasAtAnnotation: Bool
        let hasHashDirective: Bool
        let hasDollarVariable: Bool
        let caseInsensitiveKeywords: Bool
    }

    private static func tokenizeCode(
        _ u: [UInt16],
        spec: CodeLanguageSpec,
        state: inout LexerState
    ) -> [SyntaxToken] {
        let n = u.count
        var i = 0
        var tokens: [SyntaxToken] = []
        var prevNonSpaceUnit: UInt16 = 0
        var prevIdentifierWasDeclKeyword = false

        // Resume active block comment
        if state.blockCommentDepth > 0 {
            let start = 0
            while i < n && state.blockCommentDepth > 0 {
                if spec.nestedBlockComments && i + 1 < n && u[i] == 47 && u[i + 1] == 42 {
                    state.blockCommentDepth += 1
                    i += 2
                } else if i + 1 < n && u[i] == 42 && u[i + 1] == 47 {
                    state.blockCommentDepth -= 1
                    i += 2
                } else {
                    i += 1
                }
            }
            tokens.append(SyntaxToken(range: NSRange(location: start, length: i - start), kind: .comment))
        }

        // Resume active multi-line string (""", ''', or `)
        if state.multiLineQuote != 0 && i < n {
            let q = state.multiLineQuote
            let start = i
            if q == 96 {
                while i < n {
                    if u[i] == 92 && i + 1 < n {
                        i += 2
                        continue
                    }
                    if u[i] == 96 {
                        i += 1
                        state.multiLineQuote = 0
                        break
                    }
                    i += 1
                }
            } else {
                while i < n {
                    if u[i] == 92 && i + 1 < n {
                        i += 2
                        continue
                    }
                    if i + 2 < n && u[i] == q && u[i + 1] == q && u[i + 2] == q {
                        i += 3
                        state.multiLineQuote = 0
                        break
                    }
                    i += 1
                }
            }
            tokens.append(SyntaxToken(range: NSRange(location: start, length: i - start), kind: .string))
        }

        while i < n {
            let ch = u[i]

            if isWhitespace(ch) {
                i += 1
                continue
            }

            // Line comments: //
            if spec.hasSlashSlash && ch == 47 && i + 1 < n && u[i + 1] == 47 {
                tokens.append(SyntaxToken(range: NSRange(location: i, length: n - i), kind: .comment))
                break
            }

            // Block comments: /* ... */
            if spec.hasBlockComment && ch == 47 && i + 1 < n && u[i + 1] == 42 {
                let start = i
                i += 2
                state.blockCommentDepth = 1
                while i < n && state.blockCommentDepth > 0 {
                    if spec.nestedBlockComments && i + 1 < n && u[i] == 47 && u[i + 1] == 42 {
                        state.blockCommentDepth += 1
                        i += 2
                    } else if i + 1 < n && u[i] == 42 && u[i + 1] == 47 {
                        state.blockCommentDepth -= 1
                        i += 2
                    } else {
                        i += 1
                    }
                }
                tokens.append(SyntaxToken(range: NSRange(location: start, length: i - start), kind: .comment))
                continue
            }

            // Hash comments (#)
            if spec.hasHashComment && ch == 35 {
                tokens.append(SyntaxToken(range: NSRange(location: i, length: n - i), kind: .comment))
                break
            }

            // Dash-dash comments (SQL / Lua)
            if spec.hasDashDashComment && ch == 45 && i + 1 < n && u[i + 1] == 45 {
                tokens.append(SyntaxToken(range: NSRange(location: i, length: n - i), kind: .comment))
                break
            }

            // Rust attributes #[...] / #![...]
            if spec.hasRustFeatures && ch == 35 && i + 1 < n && (u[i + 1] == 91 || (u[i + 1] == 33 && i + 2 < n && u[i + 2] == 91)) {
                let start = i
                i += (u[i + 1] == 33) ? 3 : 2
                var depth = 1
                while i < n && depth > 0 {
                    if u[i] == 91 { depth += 1 }
                    else if u[i] == 93 { depth -= 1 }
                    i += 1
                }
                tokens.append(SyntaxToken(range: NSRange(location: start, length: i - start), kind: .constant))
                prevNonSpaceUnit = 93
                prevIdentifierWasDeclKeyword = false
                continue
            }

            // Hash directives (#include, #if, #available, #expect, #pragma)
            if spec.hasHashDirective && ch == 35 && i + 1 < n && isIdentStart(u[i + 1]) {
                let start = i
                i += 1
                while i < n && isIdentContinue(u[i]) { i += 1 }
                tokens.append(SyntaxToken(range: NSRange(location: start, length: i - start), kind: .keyword))
                prevNonSpaceUnit = 35
                prevIdentifierWasDeclKeyword = false
                continue
            }

            // Annotations / decorators (@MainActor, @Composable, @Override, @property)
            if spec.hasAtAnnotation && ch == 64 && i + 1 < n && isIdentStart(u[i + 1]) {
                let start = i
                i += 1
                while i < n && (isIdentContinue(u[i]) || u[i] == 46) { i += 1 }
                tokens.append(SyntaxToken(range: NSRange(location: start, length: i - start), kind: .constant))
                prevNonSpaceUnit = 64
                prevIdentifierWasDeclKeyword = false
                continue
            }

            // Dollar variables ($foo in PHP / Groovy)
            if spec.hasDollarVariable && ch == 36 && i + 1 < n && isIdentStart(u[i + 1]) {
                let start = i
                i += 1
                while i < n && isIdentContinue(u[i]) { i += 1 }
                tokens.append(SyntaxToken(range: NSRange(location: start, length: i - start), kind: .property))
                prevNonSpaceUnit = 36
                prevIdentifierWasDeclKeyword = false
                continue
            }

            // Rust raw strings: r#"..."# or r"..."
            if spec.hasRustFeatures && ch == 114 && i + 1 < n && (u[i + 1] == 34 || u[i + 1] == 35) {
                let start = i
                var j = i + 1
                var hashes = 0
                while j < n && u[j] == 35 {
                    hashes += 1
                    j += 1
                }
                if j < n && u[j] == 34 {
                    j += 1
                    while j < n {
                        if u[j] == 34 {
                            var matchedHashes = 0
                            var k = j + 1
                            while matchedHashes < hashes && k < n && u[k] == 35 {
                                matchedHashes += 1
                                k += 1
                            }
                            if matchedHashes == hashes {
                                j = k
                                break
                            }
                        }
                        j += 1
                    }
                    tokens.append(SyntaxToken(range: NSRange(location: start, length: j - start), kind: .string))
                    i = j
                    prevNonSpaceUnit = 34
                    prevIdentifierWasDeclKeyword = false
                    continue
                }
            }

            // Prefixed strings: Python (f"...", r"...", b"...", u"...", fr"...", rf"...", br"...", rb"...", and triple-quoted)
            // and Scala (s"...", f"...", raw"...")
            if let prefixLen = stringPrefixLength(u, at: i, allowSingleQuote: spec.hasSingleQuoteString) {
                let start = i
                let quoteIndex = i + prefixLen
                let quote = u[quoteIndex]
                let isTriple = (quote == 34 && spec.hasTripleDoubleQuote
                                || quote == 39 && spec.hasTripleSingleQuote)
                    && quoteIndex + 2 < n && u[quoteIndex + 1] == quote && u[quoteIndex + 2] == quote
                if isTriple {
                    i = quoteIndex + 3
                    var closed = false
                    while i < n {
                        if u[i] == 92 && i + 1 < n {
                            i += 2
                            continue
                        }
                        if i + 2 < n && u[i] == quote && u[i + 1] == quote && u[i + 2] == quote {
                            i += 3
                            closed = true
                            break
                        }
                        i += 1
                    }
                    if !closed {
                        state.multiLineQuote = quote
                    }
                } else {
                    i = quoteIndex + 1
                    while i < n {
                        if u[i] == 92 && i + 1 < n {
                            i += 2
                            continue
                        }
                        if u[i] == quote {
                            i += 1
                            break
                        }
                        i += 1
                    }
                }
                tokens.append(SyntaxToken(range: NSRange(location: start, length: i - start), kind: .string))
                prevNonSpaceUnit = quote
                prevIdentifierWasDeclKeyword = false
                continue
            }

            // Triple double-quoted strings """..."""
            if spec.hasTripleDoubleQuote && ch == 34 && i + 2 < n && u[i + 1] == 34 && u[i + 2] == 34 {
                let start = i
                i += 3
                var closed = false
                while i < n {
                    if u[i] == 92 && i + 1 < n {
                        i += 2
                        continue
                    }
                    if i + 2 < n && u[i] == 34 && u[i + 1] == 34 && u[i + 2] == 34 {
                        i += 3
                        closed = true
                        break
                    }
                    i += 1
                }
                if !closed {
                    state.multiLineQuote = 34
                }
                tokens.append(SyntaxToken(range: NSRange(location: start, length: i - start), kind: .string))
                prevNonSpaceUnit = 34
                prevIdentifierWasDeclKeyword = false
                continue
            }

            // Triple single-quoted strings '''...'''
            if spec.hasTripleSingleQuote && ch == 39 && i + 2 < n && u[i + 1] == 39 && u[i + 2] == 39 {
                let start = i
                i += 3
                var closed = false
                while i < n {
                    if u[i] == 92 && i + 1 < n {
                        i += 2
                        continue
                    }
                    if i + 2 < n && u[i] == 39 && u[i + 1] == 39 && u[i + 2] == 39 {
                        i += 3
                        closed = true
                        break
                    }
                    i += 1
                }
                if !closed {
                    state.multiLineQuote = 39
                }
                tokens.append(SyntaxToken(range: NSRange(location: start, length: i - start), kind: .string))
                prevNonSpaceUnit = 39
                prevIdentifierWasDeclKeyword = false
                continue
            }

            // Double-quoted strings "..."
            if ch == 34 {
                let start = i
                i += 1
                while i < n {
                    if u[i] == 92 && i + 1 < n {
                        i += 2
                        continue
                    }
                    if u[i] == 34 {
                        i += 1
                        break
                    }
                    i += 1
                }
                tokens.append(SyntaxToken(range: NSRange(location: start, length: i - start), kind: .string))
                prevNonSpaceUnit = 34
                prevIdentifierWasDeclKeyword = false
                continue
            }

            // Backtick template/raw strings `...`
            if spec.hasBacktickString && ch == 96 {
                let start = i
                i += 1
                var closed = false
                while i < n {
                    if u[i] == 92 && i + 1 < n {
                        i += 2
                        continue
                    }
                    if u[i] == 96 {
                        i += 1
                        closed = true
                        break
                    }
                    i += 1
                }
                if !closed {
                    state.multiLineQuote = 96
                }
                tokens.append(SyntaxToken(range: NSRange(location: start, length: i - start), kind: .string))
                prevNonSpaceUnit = 96
                prevIdentifierWasDeclKeyword = false
                continue
            }

            // Single-quoted strings / chars / Rust lifetimes
            if ch == 39 {
                if spec.hasRustFeatures {
                    // Check char literal ('a', '\n', '\u{...}') vs lifetime ('static, 'a)
                    if i + 2 < n && u[i + 1] != 92 && u[i + 2] == 39 {
                        tokens.append(SyntaxToken(range: NSRange(location: i, length: 3), kind: .string))
                        i += 3
                        prevNonSpaceUnit = 39
                        prevIdentifierWasDeclKeyword = false
                        continue
                    }
                    if i + 1 < n && u[i + 1] == 92 {
                        let start = i
                        i += 2
                        while i < n && u[i] != 39 { i += 1 }
                        if i < n { i += 1 }
                        tokens.append(SyntaxToken(range: NSRange(location: start, length: i - start), kind: .string))
                        prevNonSpaceUnit = 39
                        prevIdentifierWasDeclKeyword = false
                        continue
                    }
                    if i + 1 < n && isIdentStart(u[i + 1]) {
                        let start = i
                        i += 1
                        while i < n && isIdentContinue(u[i]) { i += 1 }
                        tokens.append(SyntaxToken(range: NSRange(location: start, length: i - start), kind: .type))
                        prevNonSpaceUnit = 39
                        prevIdentifierWasDeclKeyword = false
                        continue
                    }
                } else if spec.hasSingleQuoteString {
                    let start = i
                    i += 1
                    while i < n {
                        if u[i] == 92 && i + 1 < n {
                            i += 2
                            continue
                        }
                        if u[i] == 39 {
                            i += 1
                            break
                        }
                        i += 1
                    }
                    tokens.append(SyntaxToken(range: NSRange(location: start, length: i - start), kind: .string))
                    prevNonSpaceUnit = 39
                    prevIdentifierWasDeclKeyword = false
                    continue
                }
            }

            // Numbers (hex 0x, bin 0b, oct 0o, decimal, floats, exponents, suffixes)
            if isDigit(ch) || (ch == 46 && i + 1 < n && isDigit(u[i + 1]) && !isIdentContinue(prevNonSpaceUnit)) {
                let start = i
                i = scanNumber(u, from: i)
                tokens.append(SyntaxToken(range: NSRange(location: start, length: i - start), kind: .number))
                prevNonSpaceUnit = u[i - 1]
                prevIdentifierWasDeclKeyword = false
                continue
            }

            // Identifiers, keywords, types, functions, properties, constants
            if isIdentStart(ch) {
                let start = i
                i += 1
                while i < n && isIdentContinue(u[i]) {
                    i += 1
                }
                let word = asciiWord(u, start: start, end: i)
                let lookup = spec.caseInsensitiveKeywords ? word.lowercased() : word

                // Rust macros: println!, vec!, format!
                if spec.hasRustFeatures && i < n && u[i] == 33 && (i + 1 >= n || u[i + 1] != 61) {
                    i += 1
                    tokens.append(SyntaxToken(range: NSRange(location: start, length: i - start), kind: .function))
                    prevNonSpaceUnit = 33
                    prevIdentifierWasDeclKeyword = false
                    continue
                }

                // Lookahead past spaces for '(' or '<...>('
                var look = i
                while look < n && (u[look] == 32 || u[look] == 9) { look += 1 }
                let followedByOpenParen = (look < n && u[look] == 40)

                let kind: SyntaxTokenKind?
                if spec.keywords.contains(lookup) {
                    kind = .keyword
                    prevIdentifierWasDeclKeyword = isFunctionDeclKeyword(lookup)
                } else if spec.constants.contains(lookup) {
                    kind = .constant
                    prevIdentifierWasDeclKeyword = false
                } else if spec.builtinTypes.contains(lookup) {
                    kind = .type
                    prevIdentifierWasDeclKeyword = false
                } else if prevIdentifierWasDeclKeyword {
                    kind = .function
                    prevIdentifierWasDeclKeyword = false
                } else if followedByOpenParen {
                    kind = isPascalCase(word) ? .type : .function
                    prevIdentifierWasDeclKeyword = false
                } else if prevNonSpaceUnit == 46 {
                    kind = .property
                    prevIdentifierWasDeclKeyword = false
                } else if isAllCapsConstant(word) {
                    kind = .constant
                    prevIdentifierWasDeclKeyword = false
                } else if isPascalCase(word) {
                    kind = .type
                    prevIdentifierWasDeclKeyword = false
                } else {
                    kind = nil
                    prevIdentifierWasDeclKeyword = false
                }

                if let kind {
                    tokens.append(SyntaxToken(range: NSRange(location: start, length: i - start), kind: kind))
                }
                prevNonSpaceUnit = u[i - 1]
                continue
            }

            // Punctuation & operators
            if isPunctuationOrOperator(ch) {
                let start = i
                i += 1
                tokens.append(SyntaxToken(range: NSRange(location: start, length: 1), kind: .punctuation))
                prevNonSpaceUnit = ch
                if ch != 46 {
                    prevIdentifierWasDeclKeyword = false
                }
                continue
            }

            prevNonSpaceUnit = ch
            prevIdentifierWasDeclKeyword = false
            i += 1
        }

        return tokens
    }

    // MARK: - JSON / JSONC / JSON5

    private static func tokenizeJSON(_ u: [UInt16], state: inout LexerState) -> [SyntaxToken] {
        let n = u.count
        var i = 0
        var tokens: [SyntaxToken] = []

        if state.blockCommentDepth > 0 {
            let start = 0
            while i < n && state.blockCommentDepth > 0 {
                if i + 1 < n && u[i] == 42 && u[i + 1] == 47 {
                    state.blockCommentDepth = 0
                    i += 2
                } else {
                    i += 1
                }
            }
            tokens.append(SyntaxToken(range: NSRange(location: start, length: i - start), kind: .comment))
        }

        while i < n {
            let ch = u[i]
            if isWhitespace(ch) {
                i += 1
                continue
            }
            if ch == 47 && i + 1 < n && u[i + 1] == 47 {
                tokens.append(SyntaxToken(range: NSRange(location: i, length: n - i), kind: .comment))
                break
            }
            if ch == 47 && i + 1 < n && u[i + 1] == 42 {
                let start = i
                i += 2
                state.blockCommentDepth = 1
                while i < n {
                    if i + 1 < n && u[i] == 42 && u[i + 1] == 47 {
                        state.blockCommentDepth = 0
                        i += 2
                        break
                    }
                    i += 1
                }
                tokens.append(SyntaxToken(range: NSRange(location: start, length: i - start), kind: .comment))
                continue
            }
            if ch == 34 || ch == 39 {
                let quote = ch
                let start = i
                i += 1
                while i < n {
                    if u[i] == 92 && i + 1 < n {
                        i += 2
                        continue
                    }
                    if u[i] == quote {
                        i += 1
                        break
                    }
                    i += 1
                }
                var look = i
                while look < n && isWhitespace(u[look]) { look += 1 }
                let isKey = (look < n && u[look] == 58) // ':'
                tokens.append(SyntaxToken(range: NSRange(location: start, length: i - start), kind: isKey ? .property : .string))
                continue
            }
            if isDigit(ch) || (ch == 45 && i + 1 < n && isDigit(u[i + 1])) {
                let start = i
                if ch == 45 { i += 1 }
                i = scanNumber(u, from: i)
                tokens.append(SyntaxToken(range: NSRange(location: start, length: i - start), kind: .number))
                continue
            }
            if isIdentStart(ch) {
                let start = i
                i += 1
                while i < n && isIdentContinue(u[i]) { i += 1 }
                let word = asciiWord(u, start: start, end: i)
                var look = i
                while look < n && isWhitespace(u[look]) { look += 1 }
                if look < n && u[look] == 58 {
                    tokens.append(SyntaxToken(range: NSRange(location: start, length: i - start), kind: .property))
                } else if word == "true" || word == "false" || word == "null" || word == "NaN" || word == "Infinity" {
                    tokens.append(SyntaxToken(range: NSRange(location: start, length: i - start), kind: .constant))
                }
                continue
            }
            if isPunctuationOrOperator(ch) {
                tokens.append(SyntaxToken(range: NSRange(location: i, length: 1), kind: .punctuation))
            }
            i += 1
        }
        return tokens
    }

    // MARK: - HTML / XML / SVG / Vue / Svelte

    private static func tokenizeMarkup(_ u: [UInt16], state: inout LexerState) -> [SyntaxToken] {
        let n = u.count
        var i = 0
        var tokens: [SyntaxToken] = []

        if state.inHTMLComment {
            let start = 0
            while i < n {
                if i + 2 < n && u[i] == 45 && u[i + 1] == 45 && u[i + 2] == 62 {
                    i += 3
                    state.inHTMLComment = false
                    break
                }
                i += 1
            }
            tokens.append(SyntaxToken(range: NSRange(location: start, length: i - start), kind: .comment))
        }

        while i < n {
            if u[i] == 60 { // '<'
                // HTML comment <!-- ... -->
                if i + 3 < n && u[i + 1] == 33 && u[i + 2] == 45 && u[i + 3] == 45 {
                    let start = i
                    i += 4
                    var closed = false
                    while i < n {
                        if i + 2 < n && u[i] == 45 && u[i + 1] == 45 && u[i + 2] == 62 {
                            i += 3
                            closed = true
                            break
                        }
                        i += 1
                    }
                    if !closed { state.inHTMLComment = true }
                    tokens.append(SyntaxToken(range: NSRange(location: start, length: i - start), kind: .comment))
                    continue
                }

                // <!DOCTYPE ...> or <?xml ...?>
                if i + 1 < n && (u[i + 1] == 33 || u[i + 1] == 63) {
                    let start = i
                    i += 2
                    while i < n && u[i] != 62 { i += 1 }
                    if i < n { i += 1 }
                    tokens.append(SyntaxToken(range: NSRange(location: start, length: i - start), kind: .keyword))
                    continue
                }

                // Tag opening: < or </
                let bracketStart = i
                i += 1
                if i < n && u[i] == 47 { i += 1 }
                tokens.append(SyntaxToken(range: NSRange(location: bracketStart, length: i - bracketStart), kind: .punctuation))

                // Tag name
                if i < n && isMarkupNameStart(u[i]) {
                    let tagStart = i
                    while i < n && isMarkupNameChar(u[i]) { i += 1 }
                    tokens.append(SyntaxToken(range: NSRange(location: tagStart, length: i - tagStart), kind: .tag))
                }

                // Attributes until '>'
                while i < n && u[i] != 62 {
                    let c = u[i]
                    if isWhitespace(c) {
                        i += 1
                        continue
                    }
                    if c == 47 && i + 1 < n && u[i + 1] == 62 {
                        tokens.append(SyntaxToken(range: NSRange(location: i, length: 2), kind: .punctuation))
                        i += 2
                        break
                    }
                    if c == 61 { // '='
                        tokens.append(SyntaxToken(range: NSRange(location: i, length: 1), kind: .punctuation))
                        i += 1
                        continue
                    }
                    if c == 34 || c == 39 {
                        let q = c
                        let sStart = i
                        i += 1
                        while i < n && u[i] != q { i += 1 }
                        if i < n { i += 1 }
                        tokens.append(SyntaxToken(range: NSRange(location: sStart, length: i - sStart), kind: .string))
                        continue
                    }
                    if isMarkupAttrStart(c) {
                        let aStart = i
                        while i < n && isMarkupAttrChar(u[i]) { i += 1 }
                        tokens.append(SyntaxToken(range: NSRange(location: aStart, length: i - aStart), kind: .property))
                        continue
                    }
                    i += 1
                }
                if i < n && u[i] == 62 {
                    tokens.append(SyntaxToken(range: NSRange(location: i, length: 1), kind: .punctuation))
                    i += 1
                }
                continue
            }

            // HTML entity &amp; / &#123;
            if u[i] == 38 {
                let start = i
                var j = i + 1
                while j < n && j - start <= 12 && u[j] != 59 && !isWhitespace(u[j]) && u[j] != 60 {
                    j += 1
                }
                if j < n && u[j] == 59 && j > start + 1 {
                    tokens.append(SyntaxToken(range: NSRange(location: start, length: j - start + 1), kind: .constant))
                    i = j + 1
                    continue
                }
            }

            i += 1
        }
        return tokens
    }

    // MARK: - CSS / SCSS / LESS

    private static func tokenizeCSS(_ u: [UInt16], state: inout LexerState) -> [SyntaxToken] {
        let n = u.count
        var i = 0
        var tokens: [SyntaxToken] = []

        if state.blockCommentDepth > 0 {
            let start = 0
            while i < n {
                if i + 1 < n && u[i] == 42 && u[i + 1] == 47 {
                    state.blockCommentDepth = 0
                    i += 2
                    break
                }
                i += 1
            }
            tokens.append(SyntaxToken(range: NSRange(location: start, length: i - start), kind: .comment))
        }

        while i < n {
            let ch = u[i]
            if isWhitespace(ch) { i += 1; continue }

            // SCSS/LESS line comment
            if ch == 47 && i + 1 < n && u[i + 1] == 47 {
                tokens.append(SyntaxToken(range: NSRange(location: i, length: n - i), kind: .comment))
                break
            }
            // /* ... */ comment
            if ch == 47 && i + 1 < n && u[i + 1] == 42 {
                let start = i
                i += 2
                state.blockCommentDepth = 1
                while i < n {
                    if i + 1 < n && u[i] == 42 && u[i + 1] == 47 {
                        state.blockCommentDepth = 0
                        i += 2
                        break
                    }
                    i += 1
                }
                tokens.append(SyntaxToken(range: NSRange(location: start, length: i - start), kind: .comment))
                continue
            }
            // Strings
            if ch == 34 || ch == 39 {
                let q = ch
                let start = i
                i += 1
                while i < n {
                    if u[i] == 92 && i + 1 < n { i += 2; continue }
                    if u[i] == q { i += 1; break }
                    i += 1
                }
                tokens.append(SyntaxToken(range: NSRange(location: start, length: i - start), kind: .string))
                continue
            }
            // At-rules (@media, @import, @keyframes)
            if ch == 64 && i + 1 < n && isCSSIdentChar(u[i + 1]) {
                let start = i
                i += 1
                while i < n && isCSSIdentChar(u[i]) { i += 1 }
                tokens.append(SyntaxToken(range: NSRange(location: start, length: i - start), kind: .keyword))
                continue
            }
            // !important
            if ch == 33 && i + 1 < n && isIdentStart(u[i + 1]) {
                let start = i
                i += 1
                while i < n && isIdentContinue(u[i]) { i += 1 }
                tokens.append(SyntaxToken(range: NSRange(location: start, length: i - start), kind: .keyword))
                continue
            }
            // Hex color (#fff, #1e293b) or ID selector (#header)
            if ch == 35 && i + 1 < n && isCSSIdentChar(u[i + 1]) {
                let start = i
                i += 1
                while i < n && isCSSIdentChar(u[i]) { i += 1 }
                let len = i - start - 1
                let allHex = (len == 3 || len == 4 || len == 6 || len == 8)
                    && (start + 1..<i).allSatisfy { isHexDigit(u[$0]) }
                tokens.append(SyntaxToken(range: NSRange(location: start, length: i - start), kind: allHex ? .number : .type))
                continue
            }
            // Class selector (.btn-primary)
            if ch == 46 && i + 1 < n && isCSSIdentStart(u[i + 1]) {
                let start = i
                i += 1
                while i < n && isCSSIdentChar(u[i]) { i += 1 }
                tokens.append(SyntaxToken(range: NSRange(location: start, length: i - start), kind: .type))
                continue
            }
            // Numbers with CSS units (12px, 1.5rem, 100%, 0.2s)
            if isDigit(ch) || (ch == 45 && i + 1 < n && isDigit(u[i + 1])) {
                let start = i
                if ch == 45 { i += 1 }
                while i < n && (isDigit(u[i]) || u[i] == 46) { i += 1 }
                while i < n && (isAsciiLetter(u[i]) || u[i] == 37) { i += 1 } // unit or %
                tokens.append(SyntaxToken(range: NSRange(location: start, length: i - start), kind: .number))
                continue
            }
            // SCSS $var or CSS --custom-prop or property / function / selector
            if ch == 36 && i + 1 < n && isCSSIdentChar(u[i + 1]) {
                let start = i
                i += 1
                while i < n && isCSSIdentChar(u[i]) { i += 1 }
                tokens.append(SyntaxToken(range: NSRange(location: start, length: i - start), kind: .property))
                continue
            }
            if isCSSIdentStart(ch) || (ch == 45 && i + 1 < n && (u[i + 1] == 45 || isAsciiLetter(u[i + 1]))) {
                let start = i
                i += 1
                while i < n && isCSSIdentChar(u[i]) { i += 1 }
                var look = i
                while look < n && (u[look] == 32 || u[look] == 9) { look += 1 }
                if look < n && u[look] == 58 && !(look + 1 < n && u[look + 1] == 58) {
                    // property: value (not pseudo-element ::before)
                    tokens.append(SyntaxToken(range: NSRange(location: start, length: i - start), kind: .property))
                } else if look < n && u[look] == 40 {
                    tokens.append(SyntaxToken(range: NSRange(location: start, length: i - start), kind: .function))
                } else if u[start] == 45 && start + 1 < i && u[start + 1] == 45 {
                    tokens.append(SyntaxToken(range: NSRange(location: start, length: i - start), kind: .property))
                } else {
                    let word = asciiWord(u, start: start, end: i).lowercased()
                    if cssKeywords.contains(word) {
                        tokens.append(SyntaxToken(range: NSRange(location: start, length: i - start), kind: .constant))
                    }
                }
                continue
            }
            if isPunctuationOrOperator(ch) {
                tokens.append(SyntaxToken(range: NSRange(location: i, length: 1), kind: .punctuation))
            }
            i += 1
        }
        return tokens
    }

    // MARK: - Markdown (with nested fenced code highlighting!)

    private static func tokenizeMarkdown(_ u: [UInt16], state: inout LexerState) -> [SyntaxToken] {
        let n = u.count
        var i = 0
        while i < n && (u[i] == 32 || u[i] == 9) { i += 1 }

        // Check code fence line (``` or ~~~)
        if i + 2 < n && (u[i] == 96 || u[i] == 126) {
            let fenceChar = u[i]
            let fenceStart = i
            var count = 0
            while i < n && u[i] == fenceChar {
                count += 1
                i += 1
            }
            if count >= 3 {
                var tokens = [SyntaxToken(range: NSRange(location: fenceStart, length: count), kind: .comment)]
                if state.markdownFenceChar == 0 {
                    // Opening fence
                    let langStart = i
                    let tag = String(utf16CodeUnits: Array(u[langStart..<n]), count: n - langStart)
                    state.markdownFenceChar = fenceChar
                    state.markdownFenceCount = count
                    state.markdownFenceLanguage = SyntaxLanguage.fromFenceTag(tag)
                    if n > langStart {
                        tokens.append(SyntaxToken(range: NSRange(location: langStart, length: n - langStart), kind: .type))
                    }
                } else if state.markdownFenceChar == fenceChar && count >= state.markdownFenceCount {
                    // Closing fence
                    state.markdownFenceChar = 0
                    state.markdownFenceCount = 0
                    state.markdownFenceLanguage = nil
                    state.blockCommentDepth = 0
                    state.inHTMLComment = false
                    state.multiLineQuote = 0
                }
                return tokens
            }
        }

        // Inside fenced code block: delegate to embedded language!
        if state.markdownFenceChar != 0 {
            if let innerLang = state.markdownFenceLanguage, innerLang != .markdown {
                let text = String(utf16CodeUnits: u, count: n)
                return highlightLine(text, language: innerLang, state: &state)
            }
            return [SyntaxToken(range: NSRange(location: 0, length: n), kind: .string)]
        }

        var tokens: [SyntaxToken] = []

        // Heading (# ... ###### ...)
        if i < n && u[i] == 35 {
            var h = i
            while h < n && u[h] == 35 { h += 1 }
            if h - i <= 6 && (h == n || u[h] == 32 || u[h] == 9) {
                return [SyntaxToken(range: NSRange(location: i, length: n - i), kind: .tag)]
            }
        }

        // Blockquote (> ...)
        if i < n && u[i] == 62 {
            return [SyntaxToken(range: NSRange(location: i, length: n - i), kind: .comment)]
        }

        // Horizontal rule (---, ***, ___)
        if i + 2 < n && (u[i] == 45 || u[i] == 42 || u[i] == 95) {
            let marker = u[i]
            var count = 0
            var onlyRule = true
            for k in i..<n {
                if u[k] == marker { count += 1 }
                else if !isWhitespace(u[k]) { onlyRule = false; break }
            }
            if onlyRule && count >= 3 {
                return [SyntaxToken(range: NSRange(location: i, length: n - i), kind: .punctuation)]
            }
        }

        // Bullet / task / numbered list marker
        if i < n && (u[i] == 45 || u[i] == 42 || u[i] == 43) && i + 1 < n && (u[i + 1] == 32 || u[i + 1] == 9) {
            tokens.append(SyntaxToken(range: NSRange(location: i, length: 1), kind: .keyword))
            i += 2
            if i + 2 < n && u[i] == 91 && u[i + 2] == 93 {
                tokens.append(SyntaxToken(range: NSRange(location: i, length: 3), kind: .constant))
                i += 3
            }
        } else if i < n && isDigit(u[i]) {
            var d = i
            while d < n && isDigit(u[d]) { d += 1 }
            if d < n && (u[d] == 46 || u[d] == 41) && d + 1 < n && u[d + 1] == 32 {
                tokens.append(SyntaxToken(range: NSRange(location: i, length: d - i + 1), kind: .keyword))
                i = d + 2
            }
        }

        // Inline spans: `code`, **bold**, [label](url), <url>
        while i < n {
            if u[i] == 96 { // inline code
                let start = i
                var ticks = 0
                while i < n && u[i] == 96 { ticks += 1; i += 1 }
                while i < n {
                    if u[i] == 96 {
                        var closeTicks = 0
                        while i < n && u[i] == 96 { closeTicks += 1; i += 1 }
                        if closeTicks == ticks { break }
                    } else {
                        i += 1
                    }
                }
                tokens.append(SyntaxToken(range: NSRange(location: start, length: i - start), kind: .string))
                continue
            }
            if u[i] == 42 && i + 1 < n && u[i + 1] == 42 { // **bold**
                let start = i
                i += 2
                var found = false
                while i + 1 < n {
                    if u[i] == 42 && u[i + 1] == 42 {
                        i += 2
                        found = true
                        break
                    }
                    i += 1
                }
                if found {
                    tokens.append(SyntaxToken(range: NSRange(location: start, length: i - start), kind: .constant))
                    continue
                }
                i = start + 2
                continue
            }
            if u[i] == 91 { // [text](url)
                let labelStart = i
                var j = i + 1
                while j < n && u[j] != 93 { j += 1 }
                if j + 1 < n && u[j] == 93 && u[j + 1] == 40 {
                    var k = j + 2
                    while k < n && u[k] != 41 { k += 1 }
                    if k < n && u[k] == 41 {
                        tokens.append(SyntaxToken(range: NSRange(location: labelStart, length: j - labelStart + 1), kind: .property))
                        tokens.append(SyntaxToken(range: NSRange(location: j + 1, length: k - j), kind: .function))
                        i = k + 1
                        continue
                    }
                }
            }
            i += 1
        }

        return tokens
    }

    // MARK: - Bash / Shell

    private static func tokenizeBash(_ u: [UInt16]) -> [SyntaxToken] {
        let n = u.count
        var i = 0
        var tokens: [SyntaxToken] = []
        var atCommandStart = true

        while i < n {
            let ch = u[i]
            if isWhitespace(ch) { i += 1; continue }

            // Comment (#) when at start or preceded by whitespace
            if ch == 35 && (i == 0 || isWhitespace(u[i - 1])) {
                tokens.append(SyntaxToken(range: NSRange(location: i, length: n - i), kind: .comment))
                break
            }
            // Single-quoted literal string
            if ch == 39 {
                let start = i
                i += 1
                while i < n && u[i] != 39 { i += 1 }
                if i < n { i += 1 }
                tokens.append(SyntaxToken(range: NSRange(location: start, length: i - start), kind: .string))
                atCommandStart = false
                continue
            }
            // Double-quoted string with $VAR / ${VAR} highlights inside
            if ch == 34 {
                let strStart = i
                i += 1
                var segStart = strStart
                while i < n {
                    if u[i] == 92 && i + 1 < n { i += 2; continue }
                    if u[i] == 34 {
                        i += 1
                        tokens.append(SyntaxToken(range: NSRange(location: segStart, length: i - segStart), kind: .string))
                        break
                    }
                    if u[i] == 36 && i + 1 < n && (u[i + 1] == 123 || isIdentStart(u[i + 1])) {
                        if i > segStart {
                            tokens.append(SyntaxToken(range: NSRange(location: segStart, length: i - segStart), kind: .string))
                        }
                        let vStart = i
                        i += 1
                        if u[i] == 123 {
                            i += 1
                            while i < n && u[i] != 125 { i += 1 }
                            if i < n { i += 1 }
                        } else {
                            while i < n && isIdentContinue(u[i]) { i += 1 }
                        }
                        tokens.append(SyntaxToken(range: NSRange(location: vStart, length: i - vStart), kind: .property))
                        segStart = i
                        continue
                    }
                    i += 1
                }
                if segStart < i && (tokens.last.map { NSMaxRange($0.range) < i } ?? true) {
                    tokens.append(SyntaxToken(range: NSRange(location: segStart, length: i - segStart), kind: .string))
                }
                atCommandStart = false
                continue
            }
            // Variable expansion ($VAR, ${VAR}, $1, $@, $?)
            if ch == 36 {
                let start = i
                i += 1
                if i < n && u[i] == 123 {
                    i += 1
                    while i < n && u[i] != 125 { i += 1 }
                    if i < n { i += 1 }
                } else if i < n && (u[i] == 40) {
                    tokens.append(SyntaxToken(range: NSRange(location: start, length: 2), kind: .punctuation))
                    i += 1
                    atCommandStart = true
                    continue
                } else if i < n && (isIdentStart(u[i]) || isDigit(u[i]) || u[i] == 64 || u[i] == 42 || u[i] == 63 || u[i] == 35 || u[i] == 36) {
                    i += 1
                    while i < n && isIdentContinue(u[i]) { i += 1 }
                }
                tokens.append(SyntaxToken(range: NSRange(location: start, length: i - start), kind: .property))
                atCommandStart = false
                continue
            }
            // Flags (-rf, --no-install)
            if ch == 45 && !atCommandStart && (i == 0 || isWhitespace(u[i - 1])) && i + 1 < n && (u[i + 1] == 45 || isAsciiLetter(u[i + 1])) {
                let start = i
                i += 1
                while i < n && (isIdentContinue(u[i]) || u[i] == 45) { i += 1 }
                tokens.append(SyntaxToken(range: NSRange(location: start, length: i - start), kind: .constant))
                continue
            }
            // Operators resetting command position (|, &&, ||, ;)
            if ch == 124 || ch == 59 || ch == 38 || ch == 62 || ch == 60 {
                let start = i
                i += 1
                if i < n && (u[i] == ch || u[i] == 38) { i += 1 }
                tokens.append(SyntaxToken(range: NSRange(location: start, length: i - start), kind: .punctuation))
                if ch == 124 || ch == 59 || ch == 38 {
                    atCommandStart = true
                }
                continue
            }
            if isDigit(ch) && (i == 0 || isWhitespace(u[i - 1]) || u[i - 1] == 61) {
                let start = i
                i = scanNumber(u, from: i)
                tokens.append(SyntaxToken(range: NSRange(location: start, length: i - start), kind: .number))
                atCommandStart = false
                continue
            }
            if isIdentStart(ch) {
                let start = i
                i += 1
                while i < n && (isIdentContinue(u[i]) || u[i] == 45) { i += 1 }
                let word = asciiWord(u, start: start, end: i)
                if i < n && u[i] == 61 { // VAR=value
                    tokens.append(SyntaxToken(range: NSRange(location: start, length: i - start), kind: .property))
                    tokens.append(SyntaxToken(range: NSRange(location: i, length: 1), kind: .punctuation))
                    i += 1
                    continue
                }
                if bashKeywords.contains(word) {
                    tokens.append(SyntaxToken(range: NSRange(location: start, length: i - start), kind: .keyword))
                    atCommandStart = (word == "then" || word == "do" || word == "else" || word == "elif")
                } else if atCommandStart && bashBuiltins.contains(word) {
                    tokens.append(SyntaxToken(range: NSRange(location: start, length: i - start), kind: .function))
                    atCommandStart = false
                } else if word == "true" || word == "false" {
                    tokens.append(SyntaxToken(range: NSRange(location: start, length: i - start), kind: .constant))
                    atCommandStart = false
                } else {
                    atCommandStart = false
                }
                continue
            }
            if isPunctuationOrOperator(ch) {
                tokens.append(SyntaxToken(range: NSRange(location: i, length: 1), kind: .punctuation))
            }
            i += 1
        }
        return tokens
    }

    // MARK: - YAML / TOML / INI / Dockerfile / Makefile

    private static func tokenizeYAML(_ u: [UInt16]) -> [SyntaxToken] {
        let n = u.count
        var i = 0
        while i < n && (u[i] == 32 || u[i] == 9) { i += 1 }
        guard i < n else { return [] }
        if u[i] == 35 {
            return [SyntaxToken(range: NSRange(location: i, length: n - i), kind: .comment)]
        }
        if i + 2 < n && ((u[i] == 45 && u[i + 1] == 45 && u[i + 2] == 45) || (u[i] == 46 && u[i + 1] == 46 && u[i + 2] == 46)) {
            return [SyntaxToken(range: NSRange(location: i, length: 3), kind: .punctuation)]
        }

        var tokens: [SyntaxToken] = []
        if u[i] == 45 && (i + 1 == n || u[i + 1] == 32) {
            tokens.append(SyntaxToken(range: NSRange(location: i, length: 1), kind: .punctuation))
            i += 1
            while i < n && u[i] == 32 { i += 1 }
        }

        // Check key: value
        var colonPos: Int? = nil
        var j = i
        while j < n {
            if u[j] == 34 || u[j] == 39 || u[j] == 35 { break }
            if u[j] == 58 && (j + 1 == n || u[j + 1] == 32 || u[j + 1] == 9) {
                colonPos = j
                break
            }
            j += 1
        }
        if let colon = colonPos, colon > i {
            tokens.append(SyntaxToken(range: NSRange(location: i, length: colon - i), kind: .property))
            tokens.append(SyntaxToken(range: NSRange(location: colon, length: 1), kind: .punctuation))
            i = colon + 1
        }

        tokenizeConfigValue(u, from: i, allowHashComment: true, allowSemicolonComment: false, into: &tokens)
        return tokens
    }

    private static func tokenizeTOML(_ u: [UInt16], state: inout LexerState) -> [SyntaxToken] {
        let n = u.count
        var i = 0
        if state.multiLineQuote == 34 {
            while i < n {
                if u[i] == 92 && i + 1 < n { i += 2; continue }
                if i + 2 < n && u[i] == 34 && u[i + 1] == 34 && u[i + 2] == 34 {
                    i += 3
                    state.multiLineQuote = 0
                    break
                }
                i += 1
            }
            return [SyntaxToken(range: NSRange(location: 0, length: i), kind: .string)]
        }

        while i < n && (u[i] == 32 || u[i] == 9) { i += 1 }
        guard i < n else { return [] }
        if u[i] == 35 {
            return [SyntaxToken(range: NSRange(location: i, length: n - i), kind: .comment)]
        }
        // [section] or [[array]]
        if u[i] == 91 {
            let start = i
            while i < n && u[i] != 35 { i += 1 }
            var end = i
            while end > start && isWhitespace(u[end - 1]) { end -= 1 }
            var tokens = [SyntaxToken(range: NSRange(location: start, length: end - start), kind: .tag)]
            if i < n && u[i] == 35 {
                tokens.append(SyntaxToken(range: NSRange(location: i, length: n - i), kind: .comment))
            }
            return tokens
        }

        var tokens: [SyntaxToken] = []
        // key = value
        var eqPos: Int? = nil
        var j = i
        while j < n {
            if u[j] == 35 { break }
            if u[j] == 61 { eqPos = j; break }
            j += 1
        }
        if let eq = eqPos, eq > i {
            var keyEnd = eq
            while keyEnd > i && isWhitespace(u[keyEnd - 1]) { keyEnd -= 1 }
            if keyEnd > i {
                tokens.append(SyntaxToken(range: NSRange(location: i, length: keyEnd - i), kind: .property))
            }
            tokens.append(SyntaxToken(range: NSRange(location: eq, length: 1), kind: .punctuation))
            i = eq + 1
            // Check triple-quoted value start
            var k = i
            while k < n && isWhitespace(u[k]) { k += 1 }
            if k + 2 < n && u[k] == 34 && u[k + 1] == 34 && u[k + 2] == 34 {
                let sStart = k
                k += 3
                var closed = false
                while k < n {
                    if u[k] == 92 && k + 1 < n { k += 2; continue }
                    if k + 2 < n && u[k] == 34 && u[k + 1] == 34 && u[k + 2] == 34 {
                        k += 3
                        closed = true
                        break
                    }
                    k += 1
                }
                if !closed { state.multiLineQuote = 34 }
                tokens.append(SyntaxToken(range: NSRange(location: sStart, length: k - sStart), kind: .string))
                return tokens
            }
        }

        tokenizeConfigValue(u, from: i, allowHashComment: true, allowSemicolonComment: false, into: &tokens)
        return tokens
    }

    private static func tokenizeINI(_ u: [UInt16]) -> [SyntaxToken] {
        let n = u.count
        var i = 0
        while i < n && (u[i] == 32 || u[i] == 9) { i += 1 }
        guard i < n else { return [] }
        if u[i] == 35 || u[i] == 59 {
            return [SyntaxToken(range: NSRange(location: i, length: n - i), kind: .comment)]
        }
        if u[i] == 91 {
            return [SyntaxToken(range: NSRange(location: i, length: n - i), kind: .tag)]
        }
        var tokens: [SyntaxToken] = []
        var j = i
        while j < n && u[j] != 61 && u[j] != 58 { j += 1 }
        if j < n && j > i {
            var keyEnd = j
            while keyEnd > i && isWhitespace(u[keyEnd - 1]) { keyEnd -= 1 }
            if keyEnd > i {
                tokens.append(SyntaxToken(range: NSRange(location: i, length: keyEnd - i), kind: .property))
            }
            tokens.append(SyntaxToken(range: NSRange(location: j, length: 1), kind: .punctuation))
            tokenizeConfigValue(u, from: j + 1, allowHashComment: true, allowSemicolonComment: true, into: &tokens)
        }
        return tokens
    }

    private static func tokenizeConfigValue(
        _ u: [UInt16],
        from startIndex: Int,
        allowHashComment: Bool,
        allowSemicolonComment: Bool,
        into tokens: inout [SyntaxToken]
    ) {
        let n = u.count
        var i = startIndex
        while i < n {
            let ch = u[i]
            if isWhitespace(ch) { i += 1; continue }
            if (allowHashComment && ch == 35) || (allowSemicolonComment && ch == 59) {
                tokens.append(SyntaxToken(range: NSRange(location: i, length: n - i), kind: .comment))
                break
            }
            if ch == 34 || ch == 39 {
                let q = ch
                let s = i
                i += 1
                while i < n {
                    if u[i] == 92 && i + 1 < n { i += 2; continue }
                    if u[i] == q { i += 1; break }
                    i += 1
                }
                tokens.append(SyntaxToken(range: NSRange(location: s, length: i - s), kind: .string))
                continue
            }
            if isDigit(ch) || (ch == 45 && i + 1 < n && isDigit(u[i + 1])) {
                let s = i
                if ch == 45 { i += 1 }
                i = scanNumber(u, from: i)
                tokens.append(SyntaxToken(range: NSRange(location: s, length: i - s), kind: .number))
                continue
            }
            if isIdentStart(ch) {
                let s = i
                i += 1
                while i < n && (isIdentContinue(u[i]) || u[i] == 45) { i += 1 }
                let word = asciiWord(u, start: s, end: i).lowercased()
                if word == "true" || word == "false" || word == "null" || word == "yes" || word == "no" || word == "on" || word == "off" {
                    tokens.append(SyntaxToken(range: NSRange(location: s, length: i - s), kind: .constant))
                }
                continue
            }
            if ch == 38 || ch == 42 { // YAML anchor/alias
                let s = i
                i += 1
                while i < n && (isIdentContinue(u[i]) || u[i] == 45) { i += 1 }
                if i > s + 1 {
                    tokens.append(SyntaxToken(range: NSRange(location: s, length: i - s), kind: .type))
                    continue
                }
            }
            if isPunctuationOrOperator(ch) {
                tokens.append(SyntaxToken(range: NSRange(location: i, length: 1), kind: .punctuation))
            }
            i += 1
        }
    }

    private static func tokenizeDockerfile(_ u: [UInt16]) -> [SyntaxToken] {
        let n = u.count
        var i = 0
        while i < n && (u[i] == 32 || u[i] == 9) { i += 1 }
        guard i < n else { return [] }
        if u[i] == 35 {
            return [SyntaxToken(range: NSRange(location: i, length: n - i), kind: .comment)]
        }
        var tokens: [SyntaxToken] = []
        if isIdentStart(u[i]) {
            let start = i
            while i < n && isIdentContinue(u[i]) { i += 1 }
            let word = asciiWord(u, start: start, end: i).uppercased()
            if dockerfileInstructions.contains(word) {
                tokens.append(SyntaxToken(range: NSRange(location: start, length: i - start), kind: .keyword))
            }
        }
        let rest = tokenizeBash(Array(u[i..<n]))
        for t in rest {
            tokens.append(SyntaxToken(range: NSRange(location: t.range.location + i, length: t.range.length), kind: t.kind))
        }
        return tokens
    }

    private static func tokenizeMakefile(_ u: [UInt16]) -> [SyntaxToken] {
        let n = u.count
        var i = 0
        while i < n && u[i] == 32 { i += 1 }
        guard i < n else { return [] }
        if u[i] == 35 {
            return [SyntaxToken(range: NSRange(location: i, length: n - i), kind: .comment)]
        }
        // Tab-indented recipe line -> Bash highlighting
        if u[0] == 9 {
            return tokenizeBash(u)
        }
        var tokens: [SyntaxToken] = []
        var j = i
        while j < n && u[j] != 58 && u[j] != 61 && u[j] != 35 { j += 1 }
        if j < n && u[j] == 58 && !(j + 1 < n && u[j + 1] == 61) && j > i {
            tokens.append(SyntaxToken(range: NSRange(location: i, length: j - i), kind: .function))
            tokens.append(SyntaxToken(range: NSRange(location: j, length: 1), kind: .punctuation))
            i = j + 1
        } else if j < n && (u[j] == 61 || (u[j] == 58 && j + 1 < n && u[j + 1] == 61)) && j > i {
            tokens.append(SyntaxToken(range: NSRange(location: i, length: j - i), kind: .property))
            let opLen = u[j] == 58 ? 2 : 1
            tokens.append(SyntaxToken(range: NSRange(location: j, length: opLen), kind: .punctuation))
            i = j + opLen
        }
        while i < n {
            if u[i] == 35 {
                tokens.append(SyntaxToken(range: NSRange(location: i, length: n - i), kind: .comment))
                break
            }
            if u[i] == 36 && i + 1 < n {
                let start = i
                i += 1
                if u[i] == 40 || u[i] == 123 {
                    let close: UInt16 = (u[i] == 40) ? 41 : 125
                    i += 1
                    while i < n && u[i] != close { i += 1 }
                    if i < n { i += 1 }
                } else {
                    i += 1
                }
                tokens.append(SyntaxToken(range: NSRange(location: start, length: i - start), kind: .property))
                continue
            }
            i += 1
        }
        return tokens
    }

    // MARK: - Helpers

    private static func stringPrefixLength(_ u: [UInt16], at index: Int, allowSingleQuote: Bool) -> Int? {
        let n = u.count
        guard index + 1 < n else { return nil }
        func isQuote(_ c: UInt16) -> Bool {
            c == 34 || (allowSingleQuote && c == 39)
        }
        // Check 3-char "raw" prefix (Scala raw"...")
        if index + 3 < n && u[index] == 114 && u[index + 1] == 97 && u[index + 2] == 119 && isQuote(u[index + 3]) {
            return 3
        }
        // Check 2-char Python string prefixes: fr, rf, br, rb (case-insensitive)
        if index + 2 < n && isQuote(u[index + 2]) {
            let c1 = lowerASCII(u[index])
            let c2 = lowerASCII(u[index + 1])
            if (c1 == 102 && c2 == 114) || (c1 == 114 && c2 == 102)
                || (c1 == 98 && c2 == 114) || (c1 == 114 && c2 == 98) {
                return 2
            }
        }
        // Check 1-char prefixes: f, r, b, u, s (Python / Scala)
        if isQuote(u[index + 1]) {
            let c1 = lowerASCII(u[index])
            if c1 == 102 || c1 == 114 || c1 == 98 || c1 == 117 || c1 == 115 {
                return 1
            }
        }
        return nil
    }

    private static func lowerASCII(_ c: UInt16) -> UInt16 {
        (c >= 65 && c <= 90) ? c + 32 : c
    }

    private static func scanNumber(_ u: [UInt16], from start: Int) -> Int {
        let n = u.count
        var i = start
        if u[i] == 48 && i + 1 < n && (u[i + 1] == 120 || u[i + 1] == 88 || u[i + 1] == 98 || u[i + 1] == 66 || u[i + 1] == 111 || u[i + 1] == 79) {
            i += 2
            while i < n && (isHexDigit(u[i]) || u[i] == 95) { i += 1 }
        } else {
            while i < n && (isDigit(u[i]) || u[i] == 95) { i += 1 }
            if i + 1 < n && u[i] == 46 && isDigit(u[i + 1]) {
                i += 1
                while i < n && (isDigit(u[i]) || u[i] == 95) { i += 1 }
            }
            if i < n && (u[i] == 101 || u[i] == 69) {
                var e = i + 1
                if e < n && (u[e] == 43 || u[e] == 45) { e += 1 }
                if e < n && isDigit(u[e]) {
                    i = e
                    while i < n && (isDigit(u[i]) || u[i] == 95) { i += 1 }
                }
            }
        }
        // Numeric type suffix (u32, i64, usize, f32, L, UL, f, d, etc.)
        while i < n && (isAsciiLetter(u[i]) || isDigit(u[i])) { i += 1 }
        return i
    }

    private static func asciiWord(_ u: [UInt16], start: Int, end: Int) -> String {
        String(utf16CodeUnits: Array(u[start..<end]), count: end - start)
    }

    private static func isWhitespace(_ c: UInt16) -> Bool {
        c == 32 || c == 9 || c == 13 || c == 10
    }

    private static func isDigit(_ c: UInt16) -> Bool {
        c >= 48 && c <= 57
    }

    private static func isHexDigit(_ c: UInt16) -> Bool {
        (c >= 48 && c <= 57) || (c >= 65 && c <= 70) || (c >= 97 && c <= 102)
    }

    private static func isAsciiLetter(_ c: UInt16) -> Bool {
        (c >= 65 && c <= 90) || (c >= 97 && c <= 122)
    }

    private static func isIdentStart(_ c: UInt16) -> Bool {
        isAsciiLetter(c) || c == 95
    }

    private static func isIdentContinue(_ c: UInt16) -> Bool {
        isAsciiLetter(c) || isDigit(c) || c == 95
    }

    private static func isCSSIdentStart(_ c: UInt16) -> Bool {
        isAsciiLetter(c) || c == 95
    }

    private static func isCSSIdentChar(_ c: UInt16) -> Bool {
        isAsciiLetter(c) || isDigit(c) || c == 95 || c == 45
    }

    private static func isMarkupNameStart(_ c: UInt16) -> Bool {
        isAsciiLetter(c) || c == 95
    }

    private static func isMarkupNameChar(_ c: UInt16) -> Bool {
        isAsciiLetter(c) || isDigit(c) || c == 95 || c == 45 || c == 58 || c == 46
    }

    private static func isMarkupAttrStart(_ c: UInt16) -> Bool {
        isAsciiLetter(c) || c == 95 || c == 64 || c == 58 || c == 35
    }

    private static func isMarkupAttrChar(_ c: UInt16) -> Bool {
        isAsciiLetter(c) || isDigit(c) || c == 95 || c == 45 || c == 58 || c == 46 || c == 64
    }

    private static func isPunctuationOrOperator(_ c: UInt16) -> Bool {
        switch c {
        case 40, 41, 91, 93, 123, 125, 44, 58, 59, 46, 61, 43, 45, 42, 47, 37, 33, 63, 60, 62, 38, 124, 94, 126:
            return true
        default:
            return false
        }
    }

    private static func isFunctionDeclKeyword(_ word: String) -> Bool {
        word == "func" || word == "fun" || word == "fn" || word == "def" || word == "function" || word == "defn"
    }

    private static func isPascalCase(_ word: String) -> Bool {
        guard let first = word.utf8.first, first >= 65 && first <= 90, word.utf8.count >= 2 else {
            return false
        }
        return word.utf8.contains { $0 >= 97 && $0 <= 122 }
    }

    private static func isAllCapsConstant(_ word: String) -> Bool {
        let bytes = word.utf8
        guard bytes.count >= 2 else { return false }
        var hasUpper = false
        for b in bytes {
            if b >= 65 && b <= 90 {
                hasUpper = true
            } else if (b >= 48 && b <= 57) || b == 95 {
                continue
            } else {
                return false
            }
        }
        return hasUpper
    }

    // MARK: - Language Specs

    private static let bashKeywords: Set<String> = [
        "if", "then", "elif", "else", "fi", "for", "in", "do", "done", "while", "until",
        "case", "esac", "select", "function", "local", "export", "readonly", "declare",
        "typeset", "return", "exit", "set", "unset", "shift", "trap", "eval", "exec",
        "source", "break", "continue", "coproc", "time",
    ]

    private static let bashBuiltins: Set<String> = [
        "echo", "printf", "cd", "pwd", "test", "read", "git", "rg", "grep", "awk", "sed",
        "curl", "jq", "find", "xargs", "mkdir", "rm", "cp", "mv", "chmod", "chown", "ln",
        "cat", "head", "tail", "wc", "sort", "uniq", "cut", "tr", "tee", "kill", "wait",
        "swift", "xcodebuild", "docker", "kubectl", "npm", "pnpm", "yarn", "cargo", "python3",
        "uv", "pip", "gradle", "gradlew", "brew", "ssh", "scp", "rsync", "tar", "zip", "unzip",
    ]

    private static let cssKeywords: Set<String> = [
        "auto", "none", "inherit", "initial", "unset", "revert", "block", "inline", "flex",
        "grid", "inline-flex", "inline-block", "relative", "absolute", "fixed", "sticky",
        "hidden", "visible", "scroll", "solid", "dashed", "dotted", "center", "left", "right",
        "top", "bottom", "transparent", "currentcolor", "bold", "normal", "italic", "nowrap",
        "wrap", "column", "row", "pointer", "default", "ease", "ease-in", "ease-out", "ease-in-out", "linear",
    ]

    private static let dockerfileInstructions: Set<String> = [
        "FROM", "RUN", "CMD", "LABEL", "MAINTAINER", "EXPOSE", "ENV", "ADD", "COPY",
        "ENTRYPOINT", "VOLUME", "USER", "WORKDIR", "ARG", "ONBUILD", "STOPSIGNAL",
        "HEALTHCHECK", "SHELL", "AS",
    ]

    private static func codeSpec(for language: SyntaxLanguage) -> CodeLanguageSpec {
        switch language {
        case .kotlin:
            return CodeLanguageSpec(
                keywords: [
                    "abstract", "actual", "annotation", "as", "break", "by", "catch", "class",
                    "companion", "const", "constructor", "continue", "crossinline", "data", "do",
                    "else", "enum", "expect", "external", "final", "finally", "for", "fun", "get",
                    "if", "import", "in", "infix", "init", "inline", "inner", "interface", "internal",
                    "is", "lateinit", "noinline", "object", "open", "operator", "out", "override",
                    "package", "private", "protected", "public", "reified", "return", "sealed", "set",
                    "suspend", "tailrec", "throw", "try", "typealias", "typeof", "val", "value", "var",
                    "vararg", "when", "where", "while",
                ],
                builtinTypes: [
                    "Any", "Unit", "Nothing", "Boolean", "Byte", "Short", "Int", "Long", "Float",
                    "Double", "Char", "String", "UByte", "UShort", "UInt", "ULong", "Array", "List",
                    "MutableList", "Set", "MutableSet", "Map", "MutableMap", "Pair", "Triple",
                    "Sequence", "Result", "Flow", "StateFlow", "SharedFlow", "Deferred", "Job",
                ],
                constants: ["true", "false", "null", "this", "super", "it"],
                hasSlashSlash: true, hasBlockComment: true, nestedBlockComments: true,
                hasHashComment: false, hasDashDashComment: false,
                hasTripleDoubleQuote: true, hasTripleSingleQuote: false,
                hasSingleQuoteString: true, hasBacktickString: true,
                hasRustFeatures: false, hasAtAnnotation: true, hasHashDirective: false,
                hasDollarVariable: false, caseInsensitiveKeywords: false
            )

        case .swift:
            return CodeLanguageSpec(
                keywords: [
                    "actor", "any", "as", "associatedtype", "async", "await", "borrowing", "break",
                    "case", "catch", "class", "consuming", "continue", "convenience", "default",
                    "defer", "deinit", "didSet", "do", "dynamic", "else", "enum", "extension",
                    "fallthrough", "fileprivate", "final", "for", "func", "get", "guard", "if",
                    "import", "in", "indirect", "infix", "init", "inout", "internal", "is", "isolated",
                    "lazy", "let", "macro", "mutating", "nonisolated", "nonmutating", "open",
                    "operator", "optional", "override", "package", "postfix", "precedencegroup",
                    "prefix", "private", "protocol", "public", "repeat", "required", "rethrows",
                    "return", "sending", "set", "some", "static", "struct", "subscript", "switch",
                    "throw", "throws", "try", "typealias", "unowned", "var", "weak", "where",
                    "while", "willSet",
                ],
                builtinTypes: [
                    "Any", "AnyObject", "Bool", "Character", "Data", "Date", "Dictionary", "Double",
                    "Error", "Float", "Int", "Int8", "Int16", "Int32", "Int64", "Never", "Optional",
                    "Result", "Set", "String", "Substring", "Task", "UInt", "UInt8", "UInt16",
                    "UInt32", "UInt64", "URL", "UUID", "Void", "CGFloat", "NSRange", "Sendable",
                    "Equatable", "Hashable", "Codable", "Identifiable", "MainActor",
                ],
                constants: ["true", "false", "nil", "self", "Self", "super"],
                hasSlashSlash: true, hasBlockComment: true, nestedBlockComments: true,
                hasHashComment: false, hasDashDashComment: false,
                hasTripleDoubleQuote: true, hasTripleSingleQuote: false,
                hasSingleQuoteString: false, hasBacktickString: false,
                hasRustFeatures: false, hasAtAnnotation: true, hasHashDirective: true,
                hasDollarVariable: false, caseInsensitiveKeywords: false
            )

        case .java:
            return CodeLanguageSpec(
                keywords: [
                    "abstract", "assert", "break", "case", "catch", "class", "const", "continue",
                    "default", "do", "else", "enum", "extends", "final", "finally", "for", "goto",
                    "if", "implements", "import", "instanceof", "interface", "native", "new",
                    "non-sealed", "package", "permits", "private", "protected", "public", "record",
                    "return", "sealed", "static", "strictfp", "switch", "synchronized", "throw",
                    "throws", "transient", "try", "var", "void", "volatile", "when", "while", "yield",
                ],
                builtinTypes: [
                    "boolean", "byte", "char", "double", "float", "int", "long", "short", "void",
                    "Object", "String", "Integer", "Long", "Boolean", "Double", "Float", "List",
                    "Map", "Set", "Optional", "Stream", "CompletableFuture", "Exception", "Throwable",
                ],
                constants: ["true", "false", "null", "this", "super"],
                hasSlashSlash: true, hasBlockComment: true, nestedBlockComments: false,
                hasHashComment: false, hasDashDashComment: false,
                hasTripleDoubleQuote: true, hasTripleSingleQuote: false,
                hasSingleQuoteString: true, hasBacktickString: false,
                hasRustFeatures: false, hasAtAnnotation: true, hasHashDirective: false,
                hasDollarVariable: false, caseInsensitiveKeywords: false
            )

        case .rust:
            return CodeLanguageSpec(
                keywords: [
                    "as", "async", "await", "break", "const", "continue", "crate", "dyn", "else",
                    "enum", "extern", "fn", "for", "if", "impl", "in", "let", "loop", "macro_rules",
                    "match", "mod", "move", "mut", "pub", "ref", "return", "static", "struct",
                    "trait", "type", "union", "unsafe", "use", "where", "while", "yield",
                ],
                builtinTypes: [
                    "bool", "char", "str", "i8", "i16", "i32", "i64", "i128", "isize",
                    "u8", "u16", "u32", "u64", "u128", "usize", "f32", "f64",
                    "String", "Vec", "Option", "Result", "Box", "Arc", "Rc", "Cell", "RefCell",
                    "Mutex", "RwLock", "HashMap", "HashSet", "BTreeMap", "PathBuf", "Path", "Pin", "Future",
                ],
                constants: ["true", "false", "self", "Self", "super", "Some", "None", "Ok", "Err"],
                hasSlashSlash: true, hasBlockComment: true, nestedBlockComments: true,
                hasHashComment: false, hasDashDashComment: false,
                hasTripleDoubleQuote: false, hasTripleSingleQuote: false,
                hasSingleQuoteString: false, hasBacktickString: false,
                hasRustFeatures: true, hasAtAnnotation: false, hasHashDirective: false,
                hasDollarVariable: false, caseInsensitiveKeywords: false
            )

        case .scala:
            return CodeLanguageSpec(
                keywords: [
                    "abstract", "case", "catch", "class", "def", "derives", "do", "else", "end",
                    "enum", "export", "extends", "extension", "final", "finally", "for", "forSome",
                    "given", "if", "implicit", "import", "infix", "inline", "lazy", "macro", "match",
                    "new", "object", "opaque", "open", "override", "package", "private", "protected",
                    "return", "sealed", "then", "throw", "trait", "transparent", "try", "type",
                    "using", "val", "var", "while", "with", "yield",
                ],
                builtinTypes: [
                    "Any", "AnyVal", "AnyRef", "Unit", "Nothing", "Null", "Boolean", "Byte", "Short",
                    "Int", "Long", "Float", "Double", "Char", "String", "Option", "Either", "Try",
                    "Future", "List", "Seq", "Vector", "Set", "Map", "IndexedSeq", "LazyList",
                ],
                constants: ["true", "false", "null", "this", "super", "Some", "None", "Left", "Right"],
                hasSlashSlash: true, hasBlockComment: true, nestedBlockComments: true,
                hasHashComment: false, hasDashDashComment: false,
                hasTripleDoubleQuote: true, hasTripleSingleQuote: false,
                hasSingleQuoteString: true, hasBacktickString: true,
                hasRustFeatures: false, hasAtAnnotation: true, hasHashDirective: false,
                hasDollarVariable: false, caseInsensitiveKeywords: false
            )

        case .python:
            return CodeLanguageSpec(
                keywords: [
                    "and", "as", "assert", "async", "await", "break", "case", "class", "continue",
                    "def", "del", "elif", "else", "except", "finally", "for", "from", "global",
                    "if", "import", "in", "is", "lambda", "match", "nonlocal", "not", "or", "pass",
                    "raise", "return", "try", "type", "while", "with", "yield",
                ],
                builtinTypes: [
                    "int", "float", "str", "bool", "bytes", "bytearray", "list", "dict", "set",
                    "frozenset", "tuple", "object", "type", "Any", "Optional", "Union", "Callable",
                    "Iterable", "Iterator", "Sequence", "Mapping", "Literal", "Final", "Protocol",
                    "dataclass", "Exception", "ValueError", "TypeError", "KeyError", "RuntimeError",
                ],
                constants: ["True", "False", "None", "self", "cls", "NotImplemented", "Ellipsis"],
                hasSlashSlash: false, hasBlockComment: false, nestedBlockComments: false,
                hasHashComment: true, hasDashDashComment: false,
                hasTripleDoubleQuote: true, hasTripleSingleQuote: true,
                hasSingleQuoteString: true, hasBacktickString: false,
                hasRustFeatures: false, hasAtAnnotation: true, hasHashDirective: false,
                hasDollarVariable: false, caseInsensitiveKeywords: false
            )

        case .javascript, .typescript:
            return CodeLanguageSpec(
                keywords: [
                    "abstract", "as", "asserts", "async", "await", "break", "case", "catch", "class",
                    "const", "constructor", "continue", "debugger", "declare", "default", "delete",
                    "do", "else", "enum", "export", "extends", "finally", "for", "from", "function",
                    "get", "if", "implements", "import", "in", "infer", "instanceof", "interface",
                    "is", "keyof", "let", "module", "namespace", "new", "of", "override", "package",
                    "private", "protected", "public", "readonly", "return", "satisfies", "set",
                    "static", "switch", "throw", "try", "type", "typeof", "using", "var", "void",
                    "while", "with", "yield",
                ],
                builtinTypes: [
                    "any", "bigint", "boolean", "never", "number", "object", "string", "symbol",
                    "unknown", "void", "Array", "Promise", "Record", "Partial", "Required", "Readonly",
                    "Pick", "Omit", "Map", "Set", "WeakMap", "WeakSet", "Date", "RegExp", "Error",
                    "HTMLElement", "Response", "Request", "URL", "Buffer", "Uint8Array",
                ],
                constants: ["true", "false", "null", "undefined", "NaN", "Infinity", "this", "super"],
                hasSlashSlash: true, hasBlockComment: true, nestedBlockComments: false,
                hasHashComment: false, hasDashDashComment: false,
                hasTripleDoubleQuote: false, hasTripleSingleQuote: false,
                hasSingleQuoteString: true, hasBacktickString: true,
                hasRustFeatures: false, hasAtAnnotation: true, hasHashDirective: false,
                hasDollarVariable: false, caseInsensitiveKeywords: false
            )

        case .go:
            return CodeLanguageSpec(
                keywords: [
                    "break", "case", "chan", "const", "continue", "default", "defer", "else",
                    "fallthrough", "for", "func", "go", "goto", "if", "import", "interface", "map",
                    "package", "range", "return", "select", "struct", "switch", "type", "var",
                ],
                builtinTypes: [
                    "any", "bool", "byte", "comparable", "complex64", "complex128", "error",
                    "float32", "float64", "int", "int8", "int16", "int32", "int64", "rune",
                    "string", "uint", "uint8", "uint16", "uint32", "uint64", "uintptr",
                ],
                constants: ["true", "false", "nil", "iota"],
                hasSlashSlash: true, hasBlockComment: true, nestedBlockComments: false,
                hasHashComment: false, hasDashDashComment: false,
                hasTripleDoubleQuote: false, hasTripleSingleQuote: false,
                hasSingleQuoteString: true, hasBacktickString: true,
                hasRustFeatures: false, hasAtAnnotation: false, hasHashDirective: false,
                hasDollarVariable: false, caseInsensitiveKeywords: false
            )

        case .c, .cpp, .objc:
            return CodeLanguageSpec(
                keywords: [
                    "alignas", "alignof", "asm", "auto", "break", "case", "catch", "class",
                    "co_await", "co_return", "co_yield", "concept", "const", "consteval", "constexpr",
                    "constinit", "continue", "decltype", "default", "delete", "do", "else", "enum",
                    "explicit", "export", "extern", "final", "for", "friend", "goto", "if", "inline",
                    "mutable", "namespace", "new", "noexcept", "operator", "override", "private",
                    "protected", "public", "register", "requires", "restrict", "return", "sizeof",
                    "static", "static_assert", "struct", "switch", "template", "throw", "try",
                    "typedef", "typeid", "typename", "union", "using", "virtual", "volatile", "while",
                    "interface", "implementation", "protocol", "property", "synthesize", "autoreleasepool",
                ],
                builtinTypes: [
                    "bool", "char", "char8_t", "char16_t", "char32_t", "double", "float", "int",
                    "long", "short", "signed", "unsigned", "void", "wchar_t", "size_t", "ssize_t",
                    "ptrdiff_t", "int8_t", "int16_t", "int32_t", "int64_t", "uint8_t", "uint16_t",
                    "uint32_t", "uint64_t", "uintptr_t", "string", "vector", "map", "unordered_map",
                    "unique_ptr", "shared_ptr", "optional", "span", "BOOL", "NSInteger", "NSUInteger",
                    "CGFloat", "id", "instancetype",
                ],
                constants: ["true", "false", "nullptr", "NULL", "nil", "Nil", "YES", "NO", "this", "self", "super"],
                hasSlashSlash: true, hasBlockComment: true, nestedBlockComments: false,
                hasHashComment: false, hasDashDashComment: false,
                hasTripleDoubleQuote: false, hasTripleSingleQuote: false,
                hasSingleQuoteString: true, hasBacktickString: false,
                hasRustFeatures: false, hasAtAnnotation: language == .objc, hasHashDirective: true,
                hasDollarVariable: false, caseInsensitiveKeywords: false
            )

        case .csharp:
            return CodeLanguageSpec(
                keywords: [
                    "abstract", "as", "async", "await", "base", "break", "case", "catch", "checked",
                    "class", "const", "continue", "default", "delegate", "do", "else", "enum",
                    "event", "explicit", "extern", "file", "finally", "fixed", "for", "foreach",
                    "get", "goto", "if", "implicit", "in", "init", "interface", "internal", "is",
                    "lock", "namespace", "new", "operator", "out", "override", "params", "partial",
                    "private", "protected", "public", "readonly", "record", "ref", "required",
                    "return", "scoped", "sealed", "set", "sizeof", "stackalloc", "static", "struct",
                    "switch", "throw", "try", "typeof", "unchecked", "unsafe", "using", "var",
                    "virtual", "volatile", "when", "where", "while", "with", "yield",
                ],
                builtinTypes: [
                    "bool", "byte", "char", "decimal", "double", "dynamic", "float", "int", "long",
                    "nint", "nuint", "object", "sbyte", "short", "string", "uint", "ulong", "ushort",
                    "void", "Task", "List", "Dictionary", "IEnumerable", "Span", "Memory",
                ],
                constants: ["true", "false", "null", "this", "base"],
                hasSlashSlash: true, hasBlockComment: true, nestedBlockComments: false,
                hasHashComment: false, hasDashDashComment: false,
                hasTripleDoubleQuote: true, hasTripleSingleQuote: false,
                hasSingleQuoteString: true, hasBacktickString: false,
                hasRustFeatures: false, hasAtAnnotation: false, hasHashDirective: true,
                hasDollarVariable: false, caseInsensitiveKeywords: false
            )

        case .ruby:
            return CodeLanguageSpec(
                keywords: [
                    "alias", "and", "begin", "break", "case", "class", "def", "defined?", "do",
                    "else", "elsif", "end", "ensure", "for", "if", "in", "module", "next", "not",
                    "or", "redo", "rescue", "retry", "return", "super", "then", "undef", "unless",
                    "until", "when", "while", "yield", "require", "require_relative", "include",
                    "extend", "attr_reader", "attr_writer", "attr_accessor", "private", "protected", "public",
                ],
                builtinTypes: ["String", "Integer", "Float", "Array", "Hash", "Symbol", "Object", "Module", "Class", "Proc"],
                constants: ["true", "false", "nil", "self", "__FILE__", "__LINE__"],
                hasSlashSlash: false, hasBlockComment: false, nestedBlockComments: false,
                hasHashComment: true, hasDashDashComment: false,
                hasTripleDoubleQuote: false, hasTripleSingleQuote: false,
                hasSingleQuoteString: true, hasBacktickString: true,
                hasRustFeatures: false, hasAtAnnotation: true, hasHashDirective: false,
                hasDollarVariable: true, caseInsensitiveKeywords: false
            )

        case .php:
            return CodeLanguageSpec(
                keywords: [
                    "abstract", "and", "as", "break", "callable", "case", "catch", "class", "clone",
                    "const", "continue", "declare", "default", "do", "echo", "else", "elseif", "enum",
                    "extends", "final", "finally", "fn", "for", "foreach", "function", "global",
                    "goto", "if", "implements", "include", "include_once", "instanceof", "interface",
                    "match", "namespace", "new", "or", "private", "protected", "public", "readonly",
                    "require", "require_once", "return", "static", "switch", "throw", "trait", "try",
                    "use", "var", "while", "xor", "yield",
                ],
                builtinTypes: ["int", "float", "string", "bool", "array", "object", "mixed", "void", "never", "iterable"],
                constants: ["true", "false", "null", "self", "parent", "static"],
                hasSlashSlash: true, hasBlockComment: true, nestedBlockComments: false,
                hasHashComment: true, hasDashDashComment: false,
                hasTripleDoubleQuote: false, hasTripleSingleQuote: false,
                hasSingleQuoteString: true, hasBacktickString: false,
                hasRustFeatures: false, hasAtAnnotation: false, hasHashDirective: false,
                hasDollarVariable: true, caseInsensitiveKeywords: false
            )

        case .sql:
            return CodeLanguageSpec(
                keywords: [
                    "add", "all", "alter", "and", "as", "asc", "between", "by", "case", "cast",
                    "check", "column", "commit", "conflict", "constraint", "create", "cross",
                    "database", "default", "delete", "desc", "distinct", "do", "drop", "else", "end",
                    "except", "exists", "explain", "foreign", "from", "full", "group", "having",
                    "if", "ilike", "in", "index", "inner", "insert", "intersect", "into", "is",
                    "join", "key", "left", "like", "limit", "not", "nothing", "offset", "on", "or",
                    "order", "outer", "over", "partition", "primary", "recursive", "references",
                    "returning", "right", "rollback", "select", "set", "table", "temp", "temporary",
                    "then", "transaction", "trigger", "truncate", "union", "unique", "update",
                    "using", "values", "view", "when", "where", "window", "with",
                ],
                builtinTypes: [
                    "int", "integer", "bigint", "smallint", "serial", "bigserial", "numeric",
                    "decimal", "real", "float", "double", "boolean", "bool", "char", "varchar",
                    "text", "bytea", "blob", "date", "time", "timestamp", "timestamptz", "interval",
                    "uuid", "json", "jsonb", "array",
                ],
                constants: ["true", "false", "null", "current_timestamp", "current_date"],
                hasSlashSlash: false, hasBlockComment: true, nestedBlockComments: false,
                hasHashComment: false, hasDashDashComment: true,
                hasTripleDoubleQuote: false, hasTripleSingleQuote: false,
                hasSingleQuoteString: true, hasBacktickString: false,
                hasRustFeatures: false, hasAtAnnotation: false, hasHashDirective: false,
                hasDollarVariable: false, caseInsensitiveKeywords: true
            )

        case .groovy:
            return CodeLanguageSpec(
                keywords: [
                    "abstract", "as", "assert", "break", "case", "catch", "class", "const",
                    "continue", "def", "default", "do", "else", "enum", "extends", "final",
                    "finally", "for", "if", "implements", "import", "in", "instanceof", "interface",
                    "new", "package", "private", "protected", "public", "return", "static", "switch",
                    "throw", "throws", "trait", "try", "var", "void", "while",
                ],
                builtinTypes: ["String", "Integer", "Long", "Boolean", "List", "Map", "Set", "File", "Closure", "Object"],
                constants: ["true", "false", "null", "this", "super", "it"],
                hasSlashSlash: true, hasBlockComment: true, nestedBlockComments: false,
                hasHashComment: false, hasDashDashComment: false,
                hasTripleDoubleQuote: true, hasTripleSingleQuote: true,
                hasSingleQuoteString: true, hasBacktickString: false,
                hasRustFeatures: false, hasAtAnnotation: true, hasHashDirective: false,
                hasDollarVariable: true, caseInsensitiveKeywords: false
            )

        case .proto:
            return CodeLanguageSpec(
                keywords: [
                    "syntax", "edition", "package", "import", "public", "weak", "option", "message",
                    "enum", "service", "rpc", "returns", "stream", "oneof", "map", "repeated",
                    "optional", "required", "reserved", "extensions", "extend", "to", "max", "group",
                ],
                builtinTypes: [
                    "double", "float", "int32", "int64", "uint32", "uint64", "sint32", "sint64",
                    "fixed32", "fixed64", "sfixed32", "sfixed64", "bool", "string", "bytes",
                ],
                constants: ["true", "false"],
                hasSlashSlash: true, hasBlockComment: true, nestedBlockComments: false,
                hasHashComment: false, hasDashDashComment: false,
                hasTripleDoubleQuote: false, hasTripleSingleQuote: false,
                hasSingleQuoteString: true, hasBacktickString: false,
                hasRustFeatures: false, hasAtAnnotation: false, hasHashDirective: false,
                hasDollarVariable: false, caseInsensitiveKeywords: false
            )

        case .graphql:
            return CodeLanguageSpec(
                keywords: [
                    "query", "mutation", "subscription", "fragment", "on", "type", "interface",
                    "union", "enum", "input", "scalar", "schema", "extend", "implements", "directive", "repeatable",
                ],
                builtinTypes: ["ID", "String", "Int", "Float", "Boolean"],
                constants: ["true", "false", "null"],
                hasSlashSlash: false, hasBlockComment: false, nestedBlockComments: false,
                hasHashComment: true, hasDashDashComment: false,
                hasTripleDoubleQuote: true, hasTripleSingleQuote: false,
                hasSingleQuoteString: false, hasBacktickString: false,
                hasRustFeatures: false, hasAtAnnotation: true, hasHashDirective: false,
                hasDollarVariable: true, caseInsensitiveKeywords: false
            )

        case .hcl:
            return CodeLanguageSpec(
                keywords: [
                    "resource", "data", "variable", "output", "locals", "module", "provider",
                    "terraform", "required_providers", "backend", "dynamic", "for_each", "count",
                    "for", "in", "if", "else", "endif", "depends_on", "lifecycle", "provisioner", "moved", "import",
                ],
                builtinTypes: ["string", "number", "bool", "list", "set", "map", "object", "tuple", "any"],
                constants: ["true", "false", "null", "var", "local", "each", "self", "path"],
                hasSlashSlash: true, hasBlockComment: true, nestedBlockComments: false,
                hasHashComment: true, hasDashDashComment: false,
                hasTripleDoubleQuote: false, hasTripleSingleQuote: false,
                hasSingleQuoteString: false, hasBacktickString: false,
                hasRustFeatures: false, hasAtAnnotation: false, hasHashDirective: false,
                hasDollarVariable: false, caseInsensitiveKeywords: false
            )

        case .dart:
            return CodeLanguageSpec(
                keywords: [
                    "abstract", "as", "assert", "async", "await", "base", "break", "case", "catch",
                    "class", "const", "continue", "covariant", "default", "deferred", "do", "else",
                    "enum", "export", "extends", "extension", "external", "factory", "final",
                    "finally", "for", "get", "hide", "if", "implements", "import", "in", "interface",
                    "is", "late", "library", "mixin", "new", "on", "operator", "part", "required",
                    "rethrow", "return", "sealed", "set", "show", "static", "switch", "sync", "throw",
                    "try", "typedef", "var", "void", "when", "while", "with", "yield",
                ],
                builtinTypes: ["bool", "int", "double", "num", "String", "List", "Map", "Set", "Future", "Stream", "Object", "dynamic", "Never"],
                constants: ["true", "false", "null", "this", "super"],
                hasSlashSlash: true, hasBlockComment: true, nestedBlockComments: false,
                hasHashComment: false, hasDashDashComment: false,
                hasTripleDoubleQuote: true, hasTripleSingleQuote: true,
                hasSingleQuoteString: true, hasBacktickString: false,
                hasRustFeatures: false, hasAtAnnotation: true, hasHashDirective: false,
                hasDollarVariable: false, caseInsensitiveKeywords: false
            )

        case .zig:
            return CodeLanguageSpec(
                keywords: [
                    "addrspace", "align", "allowzero", "and", "anyframe", "anytype", "asm", "async",
                    "await", "break", "callconv", "catch", "comptime", "const", "continue", "defer",
                    "else", "enum", "errdefer", "error", "export", "extern", "fn", "for", "if",
                    "inline", "linksection", "noalias", "noinline", "nosuspend", "opaque", "or",
                    "orelse", "packed", "pub", "resume", "return", "struct", "suspend", "switch",
                    "test", "threadlocal", "try", "union", "unreachable", "var", "volatile", "while",
                ],
                builtinTypes: [
                    "bool", "void", "noreturn", "type", "anyerror", "comptime_int", "comptime_float",
                    "i8", "i16", "i32", "i64", "i128", "isize", "u8", "u16", "u32", "u64", "u128",
                    "usize", "f16", "f32", "f64", "f128",
                ],
                constants: ["true", "false", "null", "undefined"],
                hasSlashSlash: true, hasBlockComment: false, nestedBlockComments: false,
                hasHashComment: false, hasDashDashComment: false,
                hasTripleDoubleQuote: false, hasTripleSingleQuote: false,
                hasSingleQuoteString: true, hasBacktickString: false,
                hasRustFeatures: false, hasAtAnnotation: true, hasHashDirective: false,
                hasDollarVariable: false, caseInsensitiveKeywords: false
            )

        case .lua:
            return CodeLanguageSpec(
                keywords: [
                    "and", "break", "do", "else", "elseif", "end", "for", "function", "goto", "if",
                    "in", "local", "not", "or", "repeat", "return", "then", "until", "while",
                ],
                builtinTypes: ["string", "table", "math", "io", "os", "coroutine", "debug"],
                constants: ["true", "false", "nil", "self"],
                hasSlashSlash: false, hasBlockComment: false, nestedBlockComments: false,
                hasHashComment: false, hasDashDashComment: true,
                hasTripleDoubleQuote: false, hasTripleSingleQuote: false,
                hasSingleQuoteString: true, hasBacktickString: false,
                hasRustFeatures: false, hasAtAnnotation: false, hasHashDirective: false,
                hasDollarVariable: false, caseInsensitiveKeywords: false
            )

        case .elixir:
            return CodeLanguageSpec(
                keywords: [
                    "after", "and", "case", "catch", "cond", "def", "defdelegate", "defexception",
                    "defguard", "defguardp", "defimpl", "defmacro", "defmacrop", "defmodule", "defp",
                    "defprotocol", "defstruct", "do", "else", "end", "fn", "for", "if", "import",
                    "in", "not", "or", "quote", "raise", "receive", "require", "rescue", "try",
                    "unless", "unquote", "use", "when", "with",
                ],
                builtinTypes: ["Enum", "Map", "List", "String", "Keyword", "Stream", "Task", "GenServer", "Agent", "Supervisor"],
                constants: ["true", "false", "nil"],
                hasSlashSlash: false, hasBlockComment: false, nestedBlockComments: false,
                hasHashComment: true, hasDashDashComment: false,
                hasTripleDoubleQuote: true, hasTripleSingleQuote: false,
                hasSingleQuoteString: true, hasBacktickString: false,
                hasRustFeatures: false, hasAtAnnotation: true, hasHashDirective: false,
                hasDollarVariable: false, caseInsensitiveKeywords: false
            )

        case .nix:
            return CodeLanguageSpec(
                keywords: ["assert", "else", "if", "in", "inherit", "let", "or", "rec", "then", "with"],
                builtinTypes: ["builtins", "pkgs", "lib"],
                constants: ["true", "false", "null"],
                hasSlashSlash: false, hasBlockComment: true, nestedBlockComments: false,
                hasHashComment: true, hasDashDashComment: false,
                hasTripleDoubleQuote: false, hasTripleSingleQuote: false,
                hasSingleQuoteString: false, hasBacktickString: false,
                hasRustFeatures: false, hasAtAnnotation: false, hasHashDirective: false,
                hasDollarVariable: false, caseInsensitiveKeywords: false
            )

        case .json, .html, .xml, .css, .markdown, .bash, .yaml, .toml, .ini, .dockerfile, .makefile:
            return CodeLanguageSpec(
                keywords: [], builtinTypes: [], constants: [],
                hasSlashSlash: false, hasBlockComment: false, nestedBlockComments: false,
                hasHashComment: false, hasDashDashComment: false,
                hasTripleDoubleQuote: false, hasTripleSingleQuote: false,
                hasSingleQuoteString: false, hasBacktickString: false,
                hasRustFeatures: false, hasAtAnnotation: false, hasHashDirective: false,
                hasDollarVariable: false, caseInsensitiveKeywords: false
            )
        }
    }
}
