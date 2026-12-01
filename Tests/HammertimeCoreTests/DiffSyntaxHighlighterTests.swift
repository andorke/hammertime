import Foundation
import Testing
@testable import HammertimeCore

@Suite("DiffSyntaxHighlighter")
struct DiffSyntaxHighlighterTests {
    private func slice(_ line: String, _ range: NSRange) -> String {
        (line as NSString).substring(with: range)
    }

    @Test("Detects all requested and popular languages by filename and extension")
    func detectsLanguages() {
        #expect(SyntaxLanguage.detect(fileName: "MainActivity.kt") == .kotlin)
        #expect(SyntaxLanguage.detect(fileName: "build.gradle.kts") == .kotlin)
        #expect(SyntaxLanguage.detect(fileName: "AppMain.swift") == .swift)
        #expect(SyntaxLanguage.detect(fileName: "package.json") == .json)
        #expect(SyntaxLanguage.detect(fileName: "Package.resolved") == .json)
        #expect(SyntaxLanguage.detect(fileName: "Service.java") == .java)
        #expect(SyntaxLanguage.detect(fileName: "lib.rs") == .rust)
        #expect(SyntaxLanguage.detect(fileName: "Router.scala") == .scala)
        #expect(SyntaxLanguage.detect(fileName: "build.sbt") == .scala)
        #expect(SyntaxLanguage.detect(fileName: "train.py") == .python)
        #expect(SyntaxLanguage.detect(fileName: "deploy.sh") == .bash)
        #expect(SyntaxLanguage.detect(fileName: ".zshrc") == .bash)
        #expect(SyntaxLanguage.detect(fileName: "README.md") == .markdown)
        #expect(SyntaxLanguage.detect(fileName: "index.jsx") == .javascript)
        #expect(SyntaxLanguage.detect(fileName: "Component.tsx") == .typescript)
        #expect(SyntaxLanguage.detect(fileName: "styles.scss") == .css)
        #expect(SyntaxLanguage.detect(fileName: "index.html") == .html)
        #expect(SyntaxLanguage.detect(fileName: "AndroidManifest.xml") == .xml)
        #expect(SyntaxLanguage.detect(fileName: "main.go") == .go)
        #expect(SyntaxLanguage.detect(fileName: "engine.cpp") == .cpp)
        #expect(SyntaxLanguage.detect(fileName: "query.sql") == .sql)
        #expect(SyntaxLanguage.detect(fileName: "ci.yml") == .yaml)
        #expect(SyntaxLanguage.detect(fileName: "config.toml") == .toml)
        #expect(SyntaxLanguage.detect(fileName: "Dockerfile.prod") == .dockerfile)
        #expect(SyntaxLanguage.detect(fileName: "Makefile") == .makefile)
        #expect(SyntaxLanguage.detect(fileName: "schema.proto") == .proto)
        #expect(SyntaxLanguage.detect(fileName: "api.graphql") == .graphql)
        #expect(SyntaxLanguage.detect(fileName: "main.tf") == .hcl)
        #expect(SyntaxLanguage.detect(fileName: "app.dart") == .dart)
        #expect(SyntaxLanguage.detect(fileName: "build.zig") == .zig)
        #expect(SyntaxLanguage.detect(fileName: "init.lua") == .lua)
        #expect(SyntaxLanguage.detect(fileName: "server.ex") == .elixir)
        #expect(SyntaxLanguage.detect(fileName: "flake.nix") == .nix)
        #expect(SyntaxLanguage.detect(fileName: ".env.local") == .ini)
    }

    @Test("Highlights Kotlin, Swift, Scala, Rust, Python, and TypeScript constructs accurately")
    func highlightsCoreLanguages() {
        // Kotlin
        let ktLine = "@Composable suspend fun loadUser(id: Long): UserState = fetch(id) // привет"
        let ktTokens = DiffSyntaxHighlighter.highlightLines([ktLine], language: .kotlin)[0]
        #expect(ktTokens.contains { slice(ktLine, $0.range) == "@Composable" && $0.kind == .constant })
        #expect(ktTokens.contains { slice(ktLine, $0.range) == "suspend" && $0.kind == .keyword })
        #expect(ktTokens.contains { slice(ktLine, $0.range) == "fun" && $0.kind == .keyword })
        #expect(ktTokens.contains { slice(ktLine, $0.range) == "loadUser" && $0.kind == .function })
        #expect(ktTokens.contains { slice(ktLine, $0.range) == "UserState" && $0.kind == .type })
        #expect(ktTokens.contains { slice(ktLine, $0.range) == "// привет" && $0.kind == .comment })

        // Rust lifetimes, attributes, raw strings & macros
        let rsLine = "#[derive(Debug)] fn parse<'a>(input: &'a str) { println!(r#\"ok\"#); }"
        let rsTokens = DiffSyntaxHighlighter.highlightLines([rsLine], language: .rust)[0]
        #expect(rsTokens.contains { slice(rsLine, $0.range) == "#[derive(Debug)]" && $0.kind == .constant })
        #expect(rsTokens.contains { slice(rsLine, $0.range) == "'a" && $0.kind == .type })
        #expect(rsTokens.contains { slice(rsLine, $0.range) == "println!" && $0.kind == .function })
        #expect(rsTokens.contains { slice(rsLine, $0.range) == "r#\"ok\"#" && $0.kind == .string })

        // Scala 3
        let scLine = "sealed trait Result[+A]; given Codec[Int] = defaultCodec"
        let scTokens = DiffSyntaxHighlighter.highlightLines([scLine], language: .scala)[0]
        #expect(scTokens.contains { slice(scLine, $0.range) == "sealed" && $0.kind == .keyword })
        #expect(scTokens.contains { slice(scLine, $0.range) == "trait" && $0.kind == .keyword })
        #expect(scTokens.contains { slice(scLine, $0.range) == "given" && $0.kind == .keyword })
        #expect(scTokens.contains { slice(scLine, $0.range) == "Result" && $0.kind == .type })

        // Python f-strings & decorators
        let pyLine = "return f\"user={name}\" # comment"
        let pyTokens = DiffSyntaxHighlighter.highlightLines([pyLine], language: .python)[0]
        #expect(pyTokens.contains { slice(pyLine, $0.range) == "return" && $0.kind == .keyword })
        #expect(pyTokens.contains { slice(pyLine, $0.range) == "f\"user={name}\"" && $0.kind == .string })
        #expect(pyTokens.contains { slice(pyLine, $0.range) == "# comment" && $0.kind == .comment })
    }

    @Test("Highlights JSON keys vs values, HTML tags/attrs, CSS mid-rule props, Bash vars, and Markdown fences")
    func highlightsStructuredAndWebLanguages() {
        // JSON
        let jsonLine = "  \"tab_limit\": 0, \"enabled\": true, \"mode\": \"fast\""
        let jsonTokens = DiffSyntaxHighlighter.highlightLines([jsonLine], language: .json)[0]
        #expect(jsonTokens.contains { slice(jsonLine, $0.range) == "\"tab_limit\"" && $0.kind == .property })
        #expect(jsonTokens.contains { slice(jsonLine, $0.range) == "0" && $0.kind == .number })
        #expect(jsonTokens.contains { slice(jsonLine, $0.range) == "true" && $0.kind == .constant })
        #expect(jsonTokens.contains { slice(jsonLine, $0.range) == "\"fast\"" && $0.kind == .string })

        // HTML
        let htmlLine = "<button class=\"primary\" disabled>Click</button>"
        let htmlTokens = DiffSyntaxHighlighter.highlightLines([htmlLine], language: .html)[0]
        #expect(htmlTokens.contains { slice(htmlLine, $0.range) == "button" && $0.kind == .tag })
        #expect(htmlTokens.contains { slice(htmlLine, $0.range) == "class" && $0.kind == .property })
        #expect(htmlTokens.contains { slice(htmlLine, $0.range) == "\"primary\"" && $0.kind == .string })

        // CSS mid-rule hunk (no enclosing `{`)
        let cssLine = "  background-color: #1e1f22; padding: 12px;"
        let cssTokens = DiffSyntaxHighlighter.highlightLines([cssLine], language: .css)[0]
        #expect(cssTokens.contains { slice(cssLine, $0.range) == "background-color" && $0.kind == .property })
        #expect(cssTokens.contains { slice(cssLine, $0.range) == "12px" && $0.kind == .number })

        // Bash double-quoted variable expansion
        let shLine = "export PATH=\"$HOME/.local/bin:$PATH\" # path"
        let shTokens = DiffSyntaxHighlighter.highlightLines([shLine], language: .bash)[0]
        #expect(shTokens.contains { slice(shLine, $0.range) == "export" && $0.kind == .keyword })
        #expect(shTokens.contains { slice(shLine, $0.range) == "$HOME" && $0.kind == .property })
        #expect(shTokens.contains { slice(shLine, $0.range) == "# path" && $0.kind == .comment })

        // Markdown with nested Kotlin fenced block
        let mdLines = [
            "## Пример кода",
            "```kotlin",
            "val answer = 42",
            "```",
        ]
        let mdTokens = DiffSyntaxHighlighter.highlightLines(mdLines, language: .markdown)
        #expect(mdTokens[0].contains { slice(mdLines[0], $0.range) == "## Пример кода" && $0.kind == .tag })
        #expect(mdTokens[1].contains { slice(mdLines[1], $0.range) == "kotlin" && $0.kind == .type })
        #expect(mdTokens[2].contains { slice(mdLines[2], $0.range) == "val" && $0.kind == .keyword })
        #expect(mdTokens[2].contains { slice(mdLines[2], $0.range) == "42" && $0.kind == .number })
    }

    @Test("Keeps deleted and added multi-line states isolated in unified hunks")
    func isolatesDeletedAndAddedLexerStates() {
        let lines = [
            GitDiffLine(kind: .deleted, content: "/* unclosed comment in deleted line", oldLineNumber: 10, newLineNumber: nil),
            GitDiffLine(kind: .added, content: "let value: Int = 42", oldLineNumber: nil, newLineNumber: 10),
        ]
        let tokens = DiffSyntaxHighlighter.highlightHunkLines(lines, language: .swift)
        #expect(tokens[0].contains { $0.kind == .comment })
        #expect(tokens[1].contains { slice(lines[1].content, $0.range) == "let" && $0.kind == .keyword })
        #expect(tokens[1].contains { slice(lines[1].content, $0.range) == "Int" && $0.kind == .type })
        #expect(tokens[1].contains { slice(lines[1].content, $0.range) == "42" && $0.kind == .number })
    }

    @Test("Computes UTF-16 safe ranges with Cyrillic and emoji and matches intraline edits")
    func utf16AndIntralineMatching() {
        let oldLine = "let status = \"🚀 Старый статус\""
        let newLine = "let status = \"🚀 Новый статус\""

        // Ensure syntax ranges match UTF-16 offsets accurately even after surrogate-pair emoji
        let tokens = DiffSyntaxHighlighter.highlightLines([newLine], language: .swift)[0]
        #expect(tokens.contains { slice(newLine, $0.range) == "\"🚀 Новый статус\"" && $0.kind == .string })

        // Intraline diff pinpoints the exact changed word
        let (oldRange, newRange) = DiffIntralineMatcher.changedRanges(old: oldLine, new: newLine)
        #expect(oldRange != nil)
        #expect(newRange != nil)
        if let oldRange, let newRange {
            #expect(slice(oldLine, oldRange) == "Стар")
            #expect(slice(newLine, newRange) == "Нов")
        }

        // Completely unrelated lines do not emit noisy full-line intraline highlight
        let (noOld, noNew) = DiffIntralineMatcher.changedRanges(old: "alpha()", new: "zzzzzzzzzzzz()")
        #expect(noOld == nil)
        #expect(noNew == nil)
    }
}
