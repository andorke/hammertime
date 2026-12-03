import Darwin
import Foundation
import Testing
@testable import HammertimeCore

@Suite("UpdateCheckpoint")
struct UpdateCheckpointTests {
    private func fixture() throws -> UpdateCheckpoint {
        let process = try #require(TerminalProcessIdentity.read(pid: getpid()))
        let owner = PersistentTerminalOwner(instanceID: UUID(), process: process, bundleID: "test")
        let project = HammertimeProject.snapshot(id: UUID(), name: "update", appState: AppWorkspaceState(), sectionHeightRatios: [:])
        let buffers = (1...2).map { index in
            EditorBufferCheckpoint(tabID: UUID(), filePath: "/tmp/file\(index).swift", dirtyText: "несохранённый \(index) 🦊",
                baseFingerprint: EditorContentFingerprint(text: "original"), selectionLocation: 3,
                selectionLength: 4, scrollX: 0, scrollY: 210)
        }
        return UpdateCheckpoint(transactionID: UUID(), sourceBuild: "1", targetBuild: "2", sourceOwner: owner,
            windows: [UpdateWindowCheckpoint(window: WindowSnapshot(projectID: project.id), project: project, editors: buffers)])
    }

    @Test("Immutable private checkpoint retains two dirty buffers and detects external modification")
    func roundTrip() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("ht-checkpoint-\(UUID())")
        defer { try? FileManager.default.removeItem(at: base) }
        let store = UpdateCheckpointStore(baseDirectory: base)
        let value = try fixture()
        try store.save(value)
        #expect(try store.load(value.transactionID) == value)
        try store.save(value)
        var changed = value
        changed.targetBuild = "3"
        #expect(throws: (any Error).self) { try store.save(changed) }
        let buffer = value.windows[0].editors[0]
        #expect(!buffer.conflicts(with: "original"))
        #expect(buffer.conflicts(with: "changed by agent"))
        #expect(buffer.conflicts(with: nil))
        let attrs = try FileManager.default.attributesOfItem(atPath: store.transactionDirectory(value.transactionID).appendingPathComponent("checkpoint.json").path)
        #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    }

    @Test("Partial, incompatible, and unwritable checkpoints fail before detach")
    func invalidStorage() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("ht-checkpoint-\(UUID())")
        let store = UpdateCheckpointStore(baseDirectory: base)
        var value = try fixture()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: store.transactionDirectory(value.transactionID).path)
            try? FileManager.default.removeItem(at: base)
        }
        value.formatVersion = 999
        #expect(throws: (any Error).self) { try store.save(value) }
        value.formatVersion = 1
        try store.save(value)
        let file = store.transactionDirectory(value.transactionID).appendingPathComponent("checkpoint.json")
        try Data("{partial".utf8).write(to: file)
        #expect(throws: (any Error).self) { try store.load(value.transactionID) }
        try FileManager.default.removeItem(at: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: file.deletingLastPathComponent().path)
        #expect(throws: (any Error).self) { try store.save(value) }
    }

    @Test("Ready requires exact transaction, build, process and complete leaves; live GUI prevents recovery")
    func transaction() throws {
        let checkpoint = try fixture()
        let process = checkpoint.sourceOwner.process
        var value = AppUpdateTransaction(targetPath: "/tmp/a.app", stagedPath: "/tmp/b.app", backupPath: "/tmp/old.app",
            sourceBuild: "1", targetBuild: "2", sourceProcess: process)
        for stage: AppUpdateTransaction.Stage in [.verified, .preparing, .checkpointed, .detached, .waitingForExit, .replacing, .launching, .restoring] {
            try value.advance(to: stage)
        }
        value.newProcess = process
        let ref = PersistentTerminalReference(namespaceID: UUID(), runtimeID: "test", leafID: UUID())
        value.expectedLeaves = [ref]
        #expect(throws: (any Error).self) { try value.acceptReady(transactionID: UUID(), build: "2", process: process, confirmedLeaves: [ref]) }
        #expect(throws: (any Error).self) { try value.acceptReady(transactionID: value.id, build: "1", process: process, confirmedLeaves: [ref]) }
        #expect(throws: (any Error).self) { try value.acceptReady(transactionID: value.id, build: "2", process: process, confirmedLeaves: []) }
        try value.acceptReady(transactionID: value.id, build: "2", process: process, confirmedLeaves: [ref])
        #expect(throws: (any Error).self) { try value.acceptReady(transactionID: value.id, build: "2", process: process, confirmedLeaves: [ref]) }
        try value.advance(to: .recoveryNeeded)
        #expect(!value.mayRecover)
    }

    @Test("Git cannot start between preflight and detach; cancellation releases the gate")
    func gitPreflight() async throws {
        let service = GitService()
        try await service.prepareForAppUpdate()
        await #expect(throws: (any Error).self) { try await service.runGit(["--version"], in: URL(fileURLWithPath: "/tmp")) }
        await service.cancelAppUpdatePreparation()
        #expect(try await service.runGit(["--version"], in: URL(fileURLWithPath: "/tmp")).exitCode == 0)
    }

    @Test("Restoration keeps newer shared fields and preserves both sets of open work")
    func newerSharedProject() {
        let id = UUID()
        var local = HammertimeProject.snapshot(id: id, name: "old", appState: AppWorkspaceState(
            workspaces: [WorkspaceContext(rootURL: URL(fileURLWithPath: "/tmp/local"), name: "local")], stageLayoutMode: .swarm), sectionHeightRatios: [:])
        local.storeRevision = 1
        var disk = HammertimeProject.snapshot(id: id, name: "renamed by peer", appState: AppWorkspaceState(
            workspaces: [WorkspaceContext(rootURL: URL(fileURLWithPath: "/tmp/peer"), name: "peer")]), sectionHeightRatios: [:])
        disk.storeRevision = 2
        disk.sidebarWidth = 390
        let merged = HammertimeProject.restoringCheckpoint(local, over: disk)
        #expect(merged.storeRevision == 2)
        #expect(merged.name == disk.name && merged.sidebarWidth == 390)
        #expect(merged.activeWorkspaceID == local.activeWorkspaceID && merged.stageLayoutMode == .swarm)
        #expect(Set(merged.workspaces.map(\.rootPath)) == ["/tmp/local", "/tmp/peer"])
    }

    @Test("A destination has one unfinished reservation and completed recovery is repeatable")
    func reservationAndRecovery() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("ht-update-reservation-\(UUID())")
        defer { try? FileManager.default.removeItem(at: base) }
        let store = UpdateCheckpointStore(baseDirectory: base)
        var first = AppUpdateTransaction(targetPath: "/tmp/a.app", stagedPath: "/tmp/b.app", backupPath: "/tmp/c.app", sourceBuild: "1", targetBuild: "2")
        try store.reserve(first)
        let second = AppUpdateTransaction(targetPath: first.targetPath, stagedPath: "/tmp/d.app", backupPath: "/tmp/e.app", sourceBuild: "1", targetBuild: "3")
        #expect(throws: (any Error).self) { try store.reserve(second) }
        try first.advance(to: .recoveryNeeded)
        try first.advance(to: .recovered)
        try store.saveTransaction(first)
        try await AppBundleInstaller.recover(transactionID: first.id, store: store)
        #expect(try store.transaction(first.id).stage == .recovered)
        try store.reserve(second)
    }

    @Test("Recovery rejects unreadable or future shared project formats without rewriting them")
    func incompatibleSharedProject() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("ht-update-format-\(UUID())")
        defer { try? FileManager.default.removeItem(at: base) }
        let store = HammertimeProjectStore(baseDirectory: base)
        let project = try fixture().windows[0].project
        #expect(try store.loadProjectForUpdate(id: project.id) == nil)
        try store.saveProject(project)
        #expect(try store.loadProjectForUpdate(id: project.id)?.id == project.id)
        let file = store.projectsDirectory.appendingPathComponent("\(project.id.uuidString).json")
        let original = try Data(contentsOf: file)
        var object = try #require(JSONSerialization.jsonObject(with: original) as? [String: Any])
        object["formatVersion"] = 999
        let future = try JSONSerialization.data(withJSONObject: object)
        try future.write(to: file)
        #expect(throws: (any Error).self) { try store.loadProjectForUpdate(id: project.id) }
        #expect(try Data(contentsOf: file) == future)
        try Data("{partial".utf8).write(to: file)
        #expect(throws: (any Error).self) { try store.loadProjectForUpdate(id: project.id) }
        object.removeValue(forKey: "formatVersion")
        try JSONSerialization.data(withJSONObject: object).write(to: file)
        #expect(try store.loadProjectForUpdate(id: project.id)?.formatVersion == 1)
    }

    @Test("Refused termination can cancel only while original GUI still owns the handoff")
    func refusedTermination() throws {
        let process = try #require(TerminalProcessIdentity.read(pid: getpid()))
        var value = AppUpdateTransaction(targetPath: "/tmp/a.app", stagedPath: "/tmp/b.app", backupPath: "/tmp/c.app",
            sourceBuild: "1", targetBuild: "2", sourceProcess: process)
        for stage: AppUpdateTransaction.Stage in [.verified, .preparing, .checkpointed, .detached, .waitingForExit] {
            try value.advance(to: stage)
        }
        var resumed = value
        try resumed.advance(to: .cancelled)
        #expect(resumed.stage == .cancelled)
        try value.advance(to: .recoveryNeeded)
        value.newProcess = process
        #expect(throws: (any Error).self) { try value.advance(to: .cancelled) }
    }
}
