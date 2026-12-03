import Darwin
import Foundation
import Testing
@testable import HammertimeCore

@Suite("PersistentControlRoute")
struct PersistentControlRouteTests {
    private func fixture() throws -> (URL, PersistentTerminalStore, PersistentControlRoute, [String: String]) {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("ht-route-\(UUID())")
        let store = PersistentTerminalStore(baseDirectory: base)
        let reference = PersistentTerminalReference(namespaceID: try store.namespaceID(), runtimeID: "test", leafID: UUID())
        let process = try #require(TerminalProcessIdentity.read(pid: getpid()))
        let owner = PersistentTerminalOwner(instanceID: UUID(), process: process, bundleID: "test")
        try store.save(PersistentTerminalRecord(reference: reference, sessionID: reference.leafID, tabID: UUID(),
                       workspaceID: UUID(), workingDirectoryPath: "/tmp", owner: owner))
        try store.publishRoute(for: reference, owner: owner, socketPath: "/tmp/route-current.sock")
        let route = try store.controlRoute(id: reference.generationID, namespaceID: reference.namespaceID)
        return (base, store, route, ["HAMMERTIME_STORE_PATH": base.path,
            "HAMMERTIME_NAMESPACE_ID": reference.namespaceID.uuidString, "HAMMERTIME_ROUTE_ID": route.id.uuidString,
            "HAMMERTIME_SESSION_ID": reference.leafID.uuidString, "HAMMERTIME_SOCKET": "/tmp/old.sock"])
    }

    @Test("Explicit socket wins; valid route overrides stale environment; invalid routes never fall back")
    func resolution() throws {
        let (base, _, route, env) = try fixture()
        defer { try? FileManager.default.removeItem(at: base) }
        let command = try HammertimeCLIParser.parse(arguments: ["hook", "claude"], environment: env)
        #expect(command.explicitSocketPath == nil)
        #expect(HammertimeCLIParser.resolveSocketPath(for: command, environment: env) == route.socketPath)
        let explicit = try HammertimeCLIParser.parse(arguments: ["hook", "claude", "--socket", "/tmp/explicit.sock"], environment: env)
        #expect(HammertimeCLIParser.resolveSocketPath(for: explicit, environment: env) == "/tmp/explicit.sock")
        for key in ["HAMMERTIME_ROUTE_ID", "HAMMERTIME_NAMESPACE_ID", "HAMMERTIME_SESSION_ID"] {
            var invalid = env
            invalid[key] = UUID().uuidString
            #expect(HammertimeCLIParser.resolveSocketPath(for: command, environment: invalid) == nil)
            #expect(HammertimeCLIParser.resolveSocketPath(for: explicit, environment: invalid) == "/tmp/explicit.sock")
        }
        #expect(HammertimeCLIParser.resolveSocketPath(for: .hookClaude(sessionID: nil, socketPath: nil), environment: [:]) == nil)
        let request = ControlRequest.routeEvents(routeID: route.id, namespaceID: route.reference.namespaceID)
        #expect(try JSONDecoder().decode(ControlRequest.self, from: JSONEncoder().encode(request)) == request)
    }

    @Test("Concurrent hooks preserve sequence; retry after committed delivery has no second side effect")
    func journalOrderingAndReplay() async throws {
        let (base, store, route, _) = try fixture()
        defer { try? FileManager.default.removeItem(at: base) }
        try store.setRoutePhase(.handoff, reference: route.reference, owner: route.owner)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<20 {
                group.addTask {
                    try store.enqueueControlEvent(ControlAgentEvent(sessionID: route.reference.leafID, event: .taskStart, title: "\(index)"),
                        routeID: route.id, namespaceID: route.reference.namespaceID)
                }
            }
            try await group.waitForAll()
        }
        #expect(try store.controlRoute(id: route.id, namespaceID: route.reference.namespaceID).activeSocketPath == nil)
        try store.setRoutePhase(.active, reference: route.reference, owner: route.owner)
        let delivery = try store.beginControlDelivery(routeID: route.id, namespaceID: route.reference.namespaceID, owner: route.owner)
        #expect(delivery.pending.map(\.sequence) == Array(1...20).map(UInt64.init))
        #expect(Set(delivery.pending.map(\.event.title)).count == 20)
        let first = try #require(delivery.pending.first)
        try store.enqueueControlEvent(first.event, routeID: route.id, namespaceID: route.reference.namespaceID, id: first.id)
        let replay = try store.beginControlDelivery(routeID: route.id, namespaceID: route.reference.namespaceID, owner: route.owner)
        #expect(replay.pending.isEmpty)
        #expect(replay.incomplete) // crash between cursor commit and GUI side effects
    }

    @Test("Owner transfer with agent control disabled pauses the route without retaining the old owner")
    func disabledControlOwnerTransfer() throws {
        let (base, store, route, _) = try fixture()
        defer { try? FileManager.default.removeItem(at: base) }
        var next = route.owner
        next.instanceID = UUID()
        // Ownership authorization is covered separately; this tests the route
        // publication after the new owner has already acquired the record.
        try store.update(route.reference) { $0?.owner = next }
        try store.publishRoute(for: route.reference, owner: next, socketPath: nil)
        let paused = try store.controlRoute(id: route.id, namespaceID: route.reference.namespaceID)
        #expect(paused.owner == next && paused.phase == .handoff && paused.activeSocketPath == nil)
        try store.setRoutePhase(.handoff, reference: route.reference, owner: next)
        try store.publishRoute(for: route.reference, owner: next, socketPath: "/tmp/new.sock")
        #expect(try store.controlRoute(id: route.id, namespaceID: route.reference.namespaceID).activeSocketPath == "/tmp/new.sock")
    }

    @Test("Oversized and unwritable journals record incompleteness without changing hook permission responses")
    func boundedAndFailedWrites() throws {
        let (base, store, route, _) = try fixture()
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: store.directory.path)
                try? FileManager.default.removeItem(at: base) }
        let event = ControlAgentEvent(sessionID: route.reference.leafID, event: .needsInput, title: String(repeating: "x", count: 9_000))
        #expect(try !store.enqueueControlEvent(event, routeID: route.id, namespaceID: route.reference.namespaceID))
        #expect(try store.controlRoute(id: route.id, namespaceID: route.reference.namespaceID).incomplete)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: store.directory.path)
        #expect(throws: (any Error).self) {
            try store.enqueueControlEvent(ControlAgentEvent(sessionID: route.reference.leafID, event: .idle),
                                           routeID: route.id, namespaceID: route.reference.namespaceID)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: store.directory.path)
        let marker = store.directory.appendingPathComponent("route-\(route.id.uuidString).incomplete")
        #expect(try Data(contentsOf: marker) == Data([1]))
    }
}
