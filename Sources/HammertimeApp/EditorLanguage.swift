import AppKit
import Foundation
import HammertimeCore
import STPluginNeon

enum EditorSyntaxLanguage: Equatable, CaseIterable {
    case bash
    case c
    case cpp
    case csharp
    case css
    case go
    case html
    case java
    case javascript
    case json
    case markdown
    case php
    case python
    case ruby
    case rust
    case swift
    case sql
    case toml
    case typescript
    case yaml

    var displayName: String {
        switch self {
        case .bash: "Bash"
        case .c: "C"
        case .cpp: "C++"
        case .csharp: "C#"
        case .css: "CSS"
        case .go: "Go"
        case .html: "HTML"
        case .java: "Java"
        case .javascript: "JavaScript"
        case .json: "JSON"
        case .markdown: "Markdown"
        case .php: "PHP"
        case .python: "Python"
        case .ruby: "Ruby"
        case .rust: "Rust"
        case .swift: "Swift"
        case .sql: "SQL"
        case .toml: "TOML"
        case .typescript: "TypeScript"
        case .yaml: "YAML"
        }
    }

    @MainActor
    func makeNeonPlugin(theme: Theme) -> NeonPlugin {
        switch self {
        case .bash: NeonPlugin(theme: theme, language: .bash)
        case .c: NeonPlugin(theme: theme, language: .c)
        case .cpp: NeonPlugin(theme: theme, language: .cpp)
        case .csharp: NeonPlugin(theme: theme, language: .csharp)
        case .css: NeonPlugin(theme: theme, language: .css)
        case .go: NeonPlugin(theme: theme, language: .go)
        case .html: NeonPlugin(theme: theme, language: .html)
        case .java: NeonPlugin(theme: theme, language: .java)
        case .javascript: NeonPlugin(theme: theme, language: .javascript)
        case .json: NeonPlugin(theme: theme, language: .json)
        case .markdown: NeonPlugin(theme: theme, language: .markdown)
        case .php: NeonPlugin(theme: theme, language: .php)
        case .python: NeonPlugin(theme: theme, language: .python)
        case .ruby: NeonPlugin(theme: theme, language: .ruby)
        case .rust: NeonPlugin(theme: theme, language: .rust)
        case .swift: NeonPlugin(theme: theme, language: .swift)
        case .sql: NeonPlugin(theme: theme, language: .sql)
        case .toml: NeonPlugin(theme: theme, language: .toml)
        case .typescript: NeonPlugin(theme: theme, language: .typescript)
        case .yaml: NeonPlugin(theme: theme, language: .yaml)
        }
    }
}

struct EditorLanguageInfo: Equatable {
    let displayName: String
    let syntax: EditorSyntaxLanguage?

    static let plainText = EditorLanguageInfo(displayName: "Plain Text", syntax: nil)

    init(displayName: String, syntax: EditorSyntaxLanguage?) {
        self.displayName = displayName
        self.syntax = syntax
    }

    init(syntax: EditorSyntaxLanguage) {
        self.displayName = syntax.displayName
        self.syntax = syntax
    }

    static func detect(for url: URL) -> EditorLanguageInfo {
        let filename = url.lastPathComponent.lowercased()
        switch filename {
        case ".bashrc", ".bash_profile", ".zshrc", ".zprofile", ".zshenv":
            return EditorLanguageInfo(displayName: "Bash", syntax: .bash)
        case "gemfile", "rakefile", "podfile", "vagrantfile":
            return EditorLanguageInfo(displayName: "Ruby", syntax: .ruby)
        case "package.resolved":
            return EditorLanguageInfo(displayName: "JSON", syntax: .json)
        default:
            break
        }

        switch url.pathExtension.lowercased() {
        case "swift":
            return EditorLanguageInfo(displayName: "Swift", syntax: .swift)
        case "rs":
            return EditorLanguageInfo(displayName: "Rust", syntax: .rust)
        case "py", "pyw", "pyi":
            return EditorLanguageInfo(displayName: "Python", syntax: .python)
        case "ts", "tsx", "mts", "cts":
            return EditorLanguageInfo(displayName: "TypeScript", syntax: .typescript)
        case "js", "jsx", "mjs", "cjs":
            return EditorLanguageInfo(displayName: "JavaScript", syntax: .javascript)
        case "json", "jsonc", "json5":
            return EditorLanguageInfo(displayName: "JSON", syntax: .json)
        case "toml":
            return EditorLanguageInfo(displayName: "TOML", syntax: .toml)
        case "yaml", "yml":
            return EditorLanguageInfo(displayName: "YAML", syntax: .yaml)
        case "md", "markdown", "mdx":
            return EditorLanguageInfo(displayName: "Markdown", syntax: .markdown)
        case "sh", "bash", "zsh", "ksh":
            return EditorLanguageInfo(displayName: "Bash", syntax: .bash)
        case "c", "h":
            return EditorLanguageInfo(displayName: "C", syntax: .c)
        case "cc", "cpp", "cxx", "hpp", "hh", "hxx", "mm":
            return EditorLanguageInfo(displayName: "C++", syntax: .cpp)
        case "cs":
            return EditorLanguageInfo(displayName: "C#", syntax: .csharp)
        case "css", "scss", "less":
            return EditorLanguageInfo(displayName: "CSS", syntax: .css)
        case "html", "htm":
            return EditorLanguageInfo(displayName: "HTML", syntax: .html)
        case "go":
            return EditorLanguageInfo(displayName: "Go", syntax: .go)
        case "java":
            return EditorLanguageInfo(displayName: "Java", syntax: .java)
        case "kt", "kts":
            return EditorLanguageInfo(displayName: "Kotlin", syntax: nil)
        case "scala", "sc", "sbt":
            return EditorLanguageInfo(displayName: "Scala", syntax: nil)
        case "php":
            return EditorLanguageInfo(displayName: "PHP", syntax: .php)
        case "rb", "rake", "gemspec":
            return EditorLanguageInfo(displayName: "Ruby", syntax: .ruby)
        case "sql":
            return EditorLanguageInfo(displayName: "SQL", syntax: .sql)
        default:
            if let detected = SyntaxLanguage.detect(for: url) {
                return EditorLanguageInfo(displayName: detected.displayName, syntax: nil)
            }
            return EditorLanguageInfo(displayName: "Plain Text", syntax: nil)
        }
    }
}

@MainActor
enum EditorThemeBuilder {
    static func makeTheme(isDark: Bool, palette: HammertimeColorPalette? = nil, baseFont: NSFont) -> Theme {
        let boldFont = NSFontManager.shared.convert(baseFont, toHaveTrait: .boldFontMask)

        let plainColor = palette.flatMap { NSColor.htHex($0.foreground) } ?? NSColor.textColor
        let keywordColor = palette.flatMap { NSColor.htHex($0.keyword) } ?? (isDark
            ? NSColor(srgbRed: 0.99, green: 0.37, blue: 0.64, alpha: 1)
            : NSColor(srgbRed: 0.61, green: 0.14, blue: 0.58, alpha: 1))
        let stringColor = palette.flatMap { NSColor.htHex($0.string) } ?? (isDark
            ? NSColor(srgbRed: 0.99, green: 0.42, blue: 0.36, alpha: 1)
            : NSColor(srgbRed: 0.77, green: 0.10, blue: 0.09, alpha: 1))
        let commentColor = palette.flatMap { NSColor.htHex($0.comment) } ?? (isDark
            ? NSColor(srgbRed: 0.49, green: 0.55, blue: 0.62, alpha: 1)
            : NSColor(srgbRed: 0.42, green: 0.47, blue: 0.53, alpha: 1))
        let numberColor = palette.flatMap { NSColor.htHex($0.number) } ?? (isDark
            ? NSColor(srgbRed: 0.82, green: 0.75, blue: 0.41, alpha: 1)
            : NSColor(srgbRed: 0.11, green: 0.00, blue: 0.81, alpha: 1))
        let typeColor = palette.flatMap { NSColor.htHex($0.type) } ?? (isDark
            ? NSColor(srgbRed: 0.36, green: 0.85, blue: 0.85, alpha: 1)
            : NSColor(srgbRed: 0.11, green: 0.43, blue: 0.49, alpha: 1))
        let functionColor = palette.flatMap { NSColor.htHex($0.function) } ?? (isDark
            ? NSColor(srgbRed: 0.40, green: 0.72, blue: 0.96, alpha: 1)
            : NSColor(srgbRed: 0.20, green: 0.40, blue: 0.64, alpha: 1))
        let propertyColor = palette.flatMap { NSColor.htHex($0.property) } ?? (isDark
            ? NSColor(srgbRed: 0.63, green: 0.78, blue: 0.98, alpha: 1)
            : NSColor(srgbRed: 0.19, green: 0.35, blue: 0.58, alpha: 1))
        let constantColor = palette.flatMap { NSColor.htHex($0.constant) } ?? (isDark
            ? NSColor(srgbRed: 0.68, green: 0.56, blue: 0.96, alpha: 1)
            : NSColor(srgbRed: 0.42, green: 0.22, blue: 0.72, alpha: 1))
        let punctuationColor = palette.flatMap { NSColor.htHex($0.punctuation) } ?? (isDark
            ? NSColor(srgbRed: 0.72, green: 0.75, blue: 0.80, alpha: 1)
            : NSColor(srgbRed: 0.32, green: 0.35, blue: 0.40, alpha: 1))

        let colors = Theme.Colors(colors: [
            "plain": plainColor,
            "boolean": keywordColor,
            "comment": commentColor,
            "conditional": keywordColor,
            "constant": constantColor,
            "constant.builtin": keywordColor,
            "constructor": typeColor,
            "function": functionColor,
            "function.builtin": functionColor,
            "function.call": functionColor,
            "function.macro": keywordColor,
            "include": keywordColor,
            "keyword": keywordColor,
            "keyword.function": keywordColor,
            "keyword.operator": keywordColor,
            "keyword.return": keywordColor,
            "label": constantColor,
            "method": functionColor,
            "namespace": typeColor,
            "number": numberColor,
            "operator": punctuationColor,
            "parameter": propertyColor,
            "property": propertyColor,
            "punctuation": punctuationColor,
            "punctuation.bracket": punctuationColor,
            "punctuation.delimiter": punctuationColor,
            "punctuation.special": keywordColor,
            "repeat": keywordColor,
            "string": stringColor,
            "string.escape": numberColor,
            "tag": keywordColor,
            "attribute": propertyColor,
            "text.literal": stringColor,
            "text.title": keywordColor,
            "text.uri": functionColor,
            "type": typeColor,
            "type.builtin": typeColor,
            "variable": plainColor,
            "variable.builtin": keywordColor,
        ])

        let fonts = Theme.Fonts(fonts: [
            "plain": baseFont,
            "boolean": boldFont,
            "comment": baseFont,
            "conditional": boldFont,
            "constant": baseFont,
            "constant.builtin": boldFont,
            "constructor": boldFont,
            "function": baseFont,
            "function.builtin": baseFont,
            "function.call": baseFont,
            "function.macro": boldFont,
            "include": boldFont,
            "keyword": boldFont,
            "keyword.function": boldFont,
            "keyword.operator": boldFont,
            "keyword.return": boldFont,
            "label": baseFont,
            "method": baseFont,
            "namespace": baseFont,
            "number": baseFont,
            "operator": baseFont,
            "parameter": baseFont,
            "property": baseFont,
            "punctuation": baseFont,
            "punctuation.bracket": baseFont,
            "punctuation.delimiter": baseFont,
            "punctuation.special": baseFont,
            "repeat": boldFont,
            "string": baseFont,
            "string.escape": baseFont,
            "tag": boldFont,
            "attribute": baseFont,
            "text.literal": baseFont,
            "text.title": boldFont,
            "text.uri": baseFont,
            "type": baseFont,
            "type.builtin": baseFont,
            "variable": baseFont,
            "variable.builtin": boldFont,
        ])

        return Theme(colors: colors, fonts: fonts)
    }
}
