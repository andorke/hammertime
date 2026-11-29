import Foundation
import Testing
@testable import PhasmCore

@Suite("SearchAndFormatterTests")
struct SearchAndFormatterTests {
    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("phasm-search-fmt-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("CLIFormatterService reliably captures stdout from fast-exiting formatter and caches login shell PATH")
    func formatterCapturesStdoutAndCachesLoginShellPath() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let fileURL = root.appendingPathComponent("sample.txt")
        let formatter = FormatterPreset(
            id: "fast-cat",
            name: "Fast Cat",
            extensions: ["txt"],
            command: "/bin/cat"
        )

        for index in 0..<25 {
            let input = "formatted-line-\(index)\n"
            let output = try await CLIFormatterService.format(
                text: input,
                fileURL: fileURL,
                workspaceRoot: root,
                formatter: formatter
            )
            #expect(output == input)
        }

        // Verify login shell PATH lookup is cached across calls
        let binDir = root.appendingPathComponent("custom-bin", isDirectory: true)
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        let toolURL = binDir.appendingPathComponent("my-cached-tool")
        try "#!/bin/sh\necho ok\n".write(to: toolURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: toolURL.path)

        let counterURL = root.appendingPathComponent("shell-invocations.txt")
        let fakeShellURL = root.appendingPathComponent("fake-shell.sh")
        try """
        #!/bin/sh
        echo hit >> "\(counterURL.path)"
        printf %s "\(binDir.path)"
        """.write(to: fakeShellURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeShellURL.path)

        let env = [
            "SHELL": fakeShellURL.path,
            "PATH": "",
            "HOME": root.path,
        ]

        let first = CLIFormatterService.resolveExecutable(
            command: "my-cached-tool",
            workspaceRoot: root,
            environment: env
        )
        let second = CLIFormatterService.resolveExecutable(
            command: "my-cached-tool",
            workspaceRoot: root,
            environment: env
        )
        #expect(first?.path == toolURL.standardizedFileURL.path)
        #expect(second?.path == toolURL.standardizedFileURL.path)

        let countText = try String(contentsOf: counterURL, encoding: .utf8)
        let invocations = countText.split(whereSeparator: \.isNewline).count
        #expect(invocations == 1)

        // Verify login shell timeout returns nil promptly without hanging
        let slowShellURL = root.appendingPathComponent("slow-shell.sh")
        try "#!/bin/sh\nsleep 5\n".write(to: slowShellURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: slowShellURL.path)

        let start = Date()
        let timedOutPath = CLIFormatterService.defaultLoginShellPath(
            environment: ["SHELL": slowShellURL.path, "HOME": root.path],
            timeout: 0.2
        )
        #expect(timedOutPath == nil)
        #expect(Date().timeIntervalSince(start) < 2.0)
    }

    @Test("RipgrepJSONParser computes UTF-16 column after multi-byte characters and RipgrepSearchService handles launch error without hanging")
    func ripgrepComputesUTF16ColumnAndHandlesLaunchError() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        // "привет " = 13 UTF-8 bytes, 7 UTF-16 code units -> 1-based column 8
        // "🚀 " = 5 UTF-8 bytes, 3 UTF-16 code units -> 1-based column 4
        let jsonOutput = """
        {"type":"match","data":{"path":{"text":"src/cyrillic.txt"},"lines":{"text":"привет world\\n"},"line_number":3,"submatches":[{"start":13}]}}
        {"type":"match","data":{"path":{"text":"src/emoji.txt"},"lines":{"text":"🚀 foo\\n"},"line_number":7,"submatches":[{"start":5}]}}
        """

        let matches = RipgrepJSONParser.parse(output: jsonOutput, rootURL: root)
        #expect(matches.count == 2)
        #expect(matches[0].line == 3)
        #expect(matches[0].column == 8)
        #expect(matches[1].line == 7)
        #expect(matches[1].column == 4)

        let service = RipgrepSearchService(executableURL: root.appendingPathComponent("nonexistent-rg"))
        var threw = false
        do {
            _ = try await service.search(query: "hello", in: root)
        } catch {
            threw = true
        }
        #expect(threw)
    }
}
