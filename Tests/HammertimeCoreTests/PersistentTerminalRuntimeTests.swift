import Foundation
import Testing
@testable import HammertimeCore

@Suite("PersistentTerminalRuntime")
struct PersistentTerminalRuntimeTests {
    @Test("Runtime survives removal of its source bundle; installation never replaces an old runtime",
          .enabled(if: ProcessInfo.processInfo.environment["HAMMERTIME_TEST_RUNTIME"] != nil))
    func immutableRuntime() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let candidate = root.appendingPathComponent("Candidate.app")
        let source = try #require(ProcessInfo.processInfo.environment["HAMMERTIME_TEST_RUNTIME"])
        try FileManager.default.copyItem(atPath: source, toPath: candidate.path)
        let dataDirectory = root.appendingPathComponent("data")
        let old = try await installTerminalTestRuntime(at: dataDirectory, backend: candidate)
        let original = try Data(contentsOf: old.executableURL)
        let same = try await installTerminalTestRuntime(at: dataDirectory, backend: candidate)
        #expect(old == same)
        try "next packaging revision".write(to: candidate.appendingPathComponent("release-marker.txt"), atomically: true, encoding: .utf8)
        let new = try await installTerminalTestRuntime(at: dataDirectory, backend: candidate)
        #expect(old.id != new.id)
        try FileManager.default.removeItem(at: candidate)
        let manager = PersistentTerminalRuntimeStore(baseDirectory: dataDirectory)
        #expect(try await manager.runtime(id: old.id) == old)
        #expect(try await manager.runtime(id: new.id) == new)
        #expect(try Data(contentsOf: old.executableURL) == original)
        let result = try await TerminalControlCommand.run(executable: old.helperURL, arguments: ["--help"])
        #expect(result.exitCode == 0)
        #expect(result.stdout.contains("Usage: hammer"))
        try Data("damaged".utf8).write(to: new.executableURL)
        await #expect(throws: PersistentTerminalError.self) { try await manager.runtime(id: new.id) }
        #expect(try await manager.runtime(id: old.id) == old)
    }

    @Test("Attachment CLI preserves identifiers and never resolves a default GUI socket")
    func attachmentArguments() throws {
        let request = PersistentTerminalAttachRequest(storePath: "/tmp/a ' b", runtimeID: "tmux-test", leafID: UUID(),
                                                      generationID: UUID(), ownerID: UUID(), revision: 42)
        let command = try HammertimeCLIParser.parse(arguments: request.arguments, environment: [:])
        #expect(command == .terminalAttach(request))
        #expect(HammertimeCLIParser.resolveSocketPath(for: command, environment: ["HAMMERTIME_SOCKET": "/tmp/old"]) == nil)
        #expect(throws: HammertimeCLIParseError.self) {
            try HammertimeCLIParser.parse(arguments: request.arguments + ["--owner", UUID().uuidString])
        }
        var damaged = request.arguments
        damaged[4] = "../escape"
        #expect(throws: HammertimeCLIParseError.self) { try HammertimeCLIParser.parse(arguments: damaged) }
    }
}
