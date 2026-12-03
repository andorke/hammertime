import Darwin
import Foundation
import Testing
@testable import HammertimeCore

@Suite("PersistentTerminal")
struct PersistentTerminalTests {
    @Test("Project snapshot preserves every live leaf, directory, split, and focus")
    func projectRoundTrip() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = UUID(), second = UUID(), namespace = UUID()
        let reference = PersistentTerminalReference(namespaceID: namespace, runtimeID: "tmux-3.8-test", leafID: second)
        let tree = TerminalSplitNode.split(axis: .horizontal, ratio: 0.4,
                                          first: .leaf(sessionID: first), second: .leaf(sessionID: second))
        let leaves: [UUID: TerminalLeafSnapshot] = [
            first: TerminalLeafSnapshot(workingDirectoryPath: directory.path, title: "shell"),
            second: TerminalLeafSnapshot(workingDirectoryPath: directory.path, title: "agent",
                                         agentKind: .codex, resumeSessionID: "saved-agent", persistentReference: reference),
        ]
        let session = TerminalSession(id: first, workingDirectory: directory, splitRoot: tree,
                                      focusedLeafID: second, leafSnapshots: leaves)
        let tab = MainTabItem(kind: .terminal(session))
        let saved = try #require(SavedTabItem(tab: tab))
        let decoded = try JSONDecoder().decode(SavedTabItem.self, from: JSONEncoder().encode(saved))
        guard case .terminal(let restored) = decoded.toMainTabItem(workspaceRoot: directory).kind else {
            Issue.record("Restored tab must remain a terminal")
            return
        }
        #expect(restored.splitRoot == tree)
        #expect(restored.focusedLeafID == second)
        #expect(restored.leafSnapshots == leaves)
        #expect(restored.persistentReferences == [second: reference])
        #expect(restored.pendingRestore != nil)
        #expect(restored.initialCommand == nil)
    }

    @Test("Legacy terminal JSON remains readable without persistent fields")
    func legacySnapshot() throws {
        let id = UUID()
        let json = """
        {"sessionID":"\(id.uuidString)","title":"legacy","workingDirectoryPath":"/tmp","isolationMode":{"local":{}}}
        """
        let saved = try JSONDecoder().decode(SavedTerminalSession.self, from: Data(json.utf8))
        let item = SavedTabItem(title: "legacy", kind: .terminal(saved))
        guard case .terminal(let restored) = item.toMainTabItem(workspaceRoot: URL(fileURLWithPath: "/tmp")).kind else {
            Issue.record("Missing terminal")
            return
        }
        #expect(restored.splitRoot == .leaf(sessionID: id))
        #expect(restored.persistentReferences.isEmpty)
        #expect(restored.focusedLeafID == id)
        #expect(restored.pendingRestore != nil)
    }

    @Test("Only confirmed absence allows legacy auto restore; live sessions always reconnect")
    func restorationDecisions() {
        for mode in [SessionRestoreMode.prompt, .auto] {
            #expect(PersistentTerminalRestoreDecision.resolve(.available, mode: mode) == .reconnect)
            #expect(PersistentTerminalRestoreDecision.resolve(.unknown("timeout"), mode: mode) == .unavailable)
            #expect(PersistentTerminalRestoreDecision.resolve(.incompatible("runtime"), mode: mode) == .unavailable)
            #expect(PersistentTerminalRestoreDecision.resolve(.occupied(instanceID: UUID()), mode: mode) == .showOwner)
            #expect(PersistentTerminalRestoreDecision.resolve(.missing, mode: mode, preservePlaceholder: true) == .prompt)
        }
        #expect(PersistentTerminalRestoreDecision.resolve(.missing, mode: .prompt) == .prompt)
        #expect(PersistentTerminalRestoreDecision.resolve(.missing, mode: .auto) == .restoreLegacy)
    }

    @Test("Live registry is separate, private, namespace checked, and lossless")
    func registryRoundTrip() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PersistentTerminalStore(baseDirectory: directory)
        let namespace = try store.namespaceID()
        let reference = PersistentTerminalReference(namespaceID: namespace, runtimeID: "tmux-3.8-test", leafID: UUID())
        let record = PersistentTerminalRecord(reference: reference, sessionID: UUID(), tabID: UUID(),
                                             workspaceID: UUID(), workingDirectoryPath: "/tmp")
        try store.save(record)
        #expect(try store.record(for: reference) == record)
        #expect(try store.allRecords() == [record])
        #expect(try PersistentTerminalStore(baseDirectory: directory).namespaceID() == namespace)
        let permissions = try FileManager.default.attributesOfItem(atPath: store.directory.path)[.posixPermissions] as? NSNumber
        #expect(permissions?.intValue == 0o700)
        var foreign = reference
        foreign.namespaceID = UUID()
        #expect(throws: PersistentTerminalError.self) { try store.record(for: foreign) }
    }

    @Test("PID identity includes start time and UID, so PID reuse cannot retain ownership")
    func ownerIdentity() throws {
        let identity = try #require(TerminalProcessIdentity.read(pid: getpid()))
        #expect(identity.status == .alive)
        var stale = identity
        stale.startMicroseconds += 1
        #expect(stale.status == .gone)
    }
}
