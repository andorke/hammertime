import Foundation
import Testing
@testable import HammertimeCore

@Suite("StageTargetValidator")
struct StageTargetValidatorTests {
    @Test("Validates http/https URLs and local file paths while rejecting unsafe schemes and control bytes")
    func validateTargets() throws {
        let cwd = "/tmp/workspace"

        let web = try StageTargetValidator.validate("http://localhost:3000/dashboard", currentDirectory: cwd)
        #expect(web == .webURL(URL(string: "http://localhost:3000/dashboard")!))
        #expect(StageTargetValidator.resolveTab(for: web, requested: .auto) == .preview)

        let https = try StageTargetValidator.validate("https://example.com/docs", currentDirectory: cwd)
        #expect(https == .webURL(URL(string: "https://example.com/docs")!))

        let localRel = try StageTargetValidator.validate("research/index.html", currentDirectory: cwd)
        #expect(localRel == .localFile(URL(fileURLWithPath: "/tmp/workspace/research/index.html").standardizedFileURL))
        #expect(StageTargetValidator.resolveTab(for: localRel, requested: .auto) == .preview)

        let localMD = try StageTargetValidator.validate("/tmp/README.md", currentDirectory: cwd)
        #expect(StageTargetValidator.resolveTab(for: localMD, requested: .auto) == .preview)

        let localSwift = try StageTargetValidator.validate("Sources/App.swift", currentDirectory: cwd)
        #expect(StageTargetValidator.resolveTab(for: localSwift, requested: .auto) == .source)
        #expect(StageTargetValidator.resolveTab(for: localSwift, requested: .diff) == .diff)
        #expect(StageTargetValidator.resolveTab(for: localSwift, requested: .web) == .preview)

        // Disallowed schemes & unsafe inputs
        for bad in ["", "   ", "javascript:alert(1)", "data:text/html,<h1>x</h1>", "vbscript:msgbox(1)", "file\0.html", "http://"] {
            #expect(throws: StageTargetValidationError.self) {
                _ = try StageTargetValidator.validate(bad, currentDirectory: cwd)
            }
        }
    }

    @Test("Sanitizes bridge payload: strips ESC/control sequences and enforces 8 KB cap")
    func bridgeSanitization() {
        let evil = "Error:\u{1b}[31mboom\u{07}\nline2\tindented"
        let cleaned = StageTargetValidator.sanitizeBridgeText(evil)
        #expect(!cleaned.contains("\u{1b}"))
        #expect(!cleaned.contains("\u{07}"))
        #expect(cleaned.contains("\nline2\tindented"))

        let huge = String(repeating: "A", count: 20_000)
        let capped = StageTargetValidator.sanitizeBridgeText(huge, maxBytes: 8_192)
        #expect(capped.utf8.count <= 8_192)
    }

    @Test("ControlRequest.openStage round-trips JSON encoding/decoding")
    func controlRequestOpenStageRoundTrip() throws {
        let sid = UUID()
        let req = ControlRequest.openStage(target: "http://localhost:5173", tab: .preview, sessionID: sid)
        let data = try JSONEncoder().encode(req)
        let decoded = try JSONDecoder().decode(ControlRequest.self, from: data)
        #expect(decoded == req)
    }
}
