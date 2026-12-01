import Foundation
import Testing
@testable import HammertimeCore

@Suite("HammertimeCLIParserTests")
struct HammertimeCLIParserTests {
    @Test("Parses hammer open-stage with URL, relative path, --tab, and --session, rejecting unsafe schemes")
    func openStageParsingAndSocketResolution() throws {
        let sid = UUID()
        let cmd1 = try HammertimeCLIParser.parse(
            arguments: ["open-stage", "http://localhost:5173", "--tab", "preview", "--session", sid.uuidString],
            environment: [:],
            currentDirectory: "/tmp/proj"
        )
        #expect(cmd1 == .openStage(target: "http://localhost:5173", tab: .preview, sessionID: sid))

        let cmd2 = try HammertimeCLIParser.parse(
            arguments: ["open-stage", "docs/preview.html"],
            environment: ["HAMMERTIME_SESSION_ID": sid.uuidString],
            currentDirectory: "/tmp/proj"
        )
        #expect(cmd2 == .openStage(target: "/tmp/proj/docs/preview.html", tab: .auto, sessionID: sid))

        // Rejects unsafe schemes and unknown --tab values
        #expect(throws: HammertimeCLIParseError.self) {
            _ = try HammertimeCLIParser.parse(arguments: ["open-stage", "javascript:alert(1)"], environment: [:])
        }
        #expect(throws: HammertimeCLIParseError.self) {
            _ = try HammertimeCLIParser.parse(arguments: ["open-stage", "data:text/html,hi"], environment: [:])
        }
        #expect(throws: HammertimeCLIParseError.self) {
            _ = try HammertimeCLIParser.parse(arguments: ["open-stage", "http://localhost:3000", "--tab", "bogus"], environment: [:])
        }

        // Socket resolution uses HAMMERTIME_SOCKET first, then default symlink fallback
        let envSock = HammertimeCLIParser.resolveSocketPath(
            for: cmd1,
            environment: ["HAMMERTIME_SOCKET": "/tmp/custom.sock"]
        )
        #expect(envSock == "/tmp/custom.sock")

        let tempSock = FileManager.default.temporaryDirectory.appendingPathComponent("test-hammertime-\(UUID().uuidString).sock")
        FileManager.default.createFile(atPath: tempSock.path, contents: Data())
        defer { try? FileManager.default.removeItem(at: tempSock) }

        let fallbackSock = HammertimeCLIParser.resolveSocketPath(
            for: cmd1,
            environment: [:],
            defaultSymlinkURL: tempSock
        )
        #expect(fallbackSock == tempSock.path)
    }
}
