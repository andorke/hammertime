import Darwin
import Foundation
import Testing
@testable import HammertimeCore

@Suite("PersistentTerminalOwnership")
struct PersistentTerminalOwnershipTests {
    @Test("Dev and Release compete for one lease; a second client cannot steal input")
    func competingOwners() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PersistentTerminalStore(baseDirectory: directory)
        let reference = PersistentTerminalReference(namespaceID: try store.namespaceID(), runtimeID: "test", leafID: UUID())
        let identity = try #require(TerminalProcessIdentity.read(pid: getpid()))
        let dev = PersistentTerminalOwner(instanceID: UUID(), process: identity, bundleID: "dev.hammertime.app.dev")
        let release = PersistentTerminalOwner(instanceID: UUID(), process: identity, bundleID: "dev.hammertime.app")
        try store.save(PersistentTerminalRecord(reference: reference, sessionID: UUID(), tabID: UUID(),
                                               workspaceID: UUID(), workingDirectoryPath: "/tmp", state: .running))
        let results = await withTaskGroup(of: PersistentTerminalOwner?.self) { group in
            for owner in [dev, release] {
                group.addTask {
                    do { _ = try store.claimOwner(reference, owner: owner); return owner }
                    catch { return nil }
                }
            }
            var owners: [PersistentTerminalOwner] = []
            for await result in group { if let result { owners.append(result) } }
            return owners
        }
        #expect(results.count == 1)
        let winner = try #require(results.first)
        let revision = try store.claimOwner(reference, owner: winner)
        try store.claimClient(reference, instanceID: winner.instanceID, revision: revision, client: identity)
        #expect(throws: PersistentTerminalError.self) {
            try store.claimClient(reference, instanceID: winner.instanceID, revision: revision, client: identity)
        }
        #expect(throws: PersistentTerminalError.self) { try store.claimOwner(reference, owner: winner) }
        #expect(try store.record(for: reference)?.client == identity)
    }

    @Test("Crash and PID reuse allow reclaim; update handoff also needs the right token and dead client")
    func handoffAndCrash() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PersistentTerminalStore(baseDirectory: directory)
        let reference = PersistentTerminalReference(namespaceID: try store.namespaceID(), runtimeID: "test", leafID: UUID())
        let identity = try #require(TerminalProcessIdentity.read(pid: getpid()))
        var oldIdentity = identity
        oldIdentity.startMicroseconds += 1
        let old = PersistentTerminalOwner(instanceID: UUID(), process: oldIdentity, bundleID: "old")
        let new = PersistentTerminalOwner(instanceID: UUID(), process: identity, bundleID: "new")
        var record = PersistentTerminalRecord(reference: reference, sessionID: UUID(), tabID: UUID(), workspaceID: UUID(),
                                             workingDirectoryPath: "/tmp", state: .running, owner: old, client: oldIdentity)
        try store.save(record)
        _ = try store.claimOwner(reference, owner: new)
        #expect(try store.record(for: reference)?.owner == new)
        let handoff = PersistentTerminalHandoff(transactionID: UUID(), token: UUID(), targetBuild: "2")
        try store.prepareHandoff(reference, owner: new, handoff: handoff)
        #expect(throws: PersistentTerminalError.self) { try store.claimOwner(reference, owner: old, handoffToken: handoff.token) }
        record.owner = old
        record.client = identity
        record.handoff = handoff
        try store.save(record)
        #expect(throws: PersistentTerminalError.self) { try store.claimOwner(reference, owner: new, handoffToken: handoff.token) }
        record.client = oldIdentity
        try store.save(record)
        #expect(throws: PersistentTerminalError.self) { try store.claimOwner(reference, owner: new) }
        #expect(throws: PersistentTerminalError.self) { try store.claimOwner(reference, owner: new, handoffToken: UUID()) }
        let revision = try store.claimOwner(reference, owner: new, handoffToken: handoff.token)
        #expect(try store.record(for: reference)?.handoff == nil)
        #expect(throws: PersistentTerminalError.self) {
            try store.claimClient(reference, instanceID: new.instanceID, revision: revision - 1, client: identity)
        }
        try store.claimClient(reference, instanceID: new.instanceID, revision: revision, client: identity)
    }

    @Test("Old or unreadable live peer capabilities block persistent mode in a shared store")
    func writerCapabilities() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = LiveInstanceSessionRegistry(baseDirectory: directory)
        let pid = getpid()
        #expect(throws: PersistentTerminalError.self) {
            try registry.requirePersistentTerminalWriters(excludingPID: -1, additionalWriterPIDs: [pid])
        }
        let manifest = LiveInstanceManifest(pid: pid, appDisplayName: "legacy", bundleIdentifier: "dev.hammertime.app",
                                            isDevMode: false, terminals: [])
        try registry.publish(manifest)
        #expect(throws: PersistentTerminalError.self) { try registry.requirePersistentTerminalWriters(excludingPID: -1) }
        let processIdentity = try #require(TerminalProcessIdentity.read(pid: pid))
        let current = LiveInstanceManifest(pid: pid, appDisplayName: "current", bundleIdentifier: "dev.hammertime.app",
                    isDevMode: false, terminals: [], instanceID: UUID(), processIdentity: processIdentity,
                    persistentTerminalProtocol: 1)
        try registry.publish(current)
        try registry.requirePersistentTerminalWriters(excludingPID: -1)
        try Data("broken".utf8).write(to: registry.manifestURL(forPID: pid), options: .atomic)
        _ = registry.readPeerManifests(excludingPID: -1)
        #expect(throws: PersistentTerminalError.self) { try registry.requirePersistentTerminalWriters(excludingPID: -1) }
        #expect(FileManager.default.fileExists(atPath: registry.manifestURL(forPID: pid).path))
    }
}
