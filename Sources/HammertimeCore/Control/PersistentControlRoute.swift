import Darwin
import Foundation

public struct PersistentControlRoute: Codable, Equatable, Sendable {
    public enum Phase: String, Codable, Sendable { case active, handoff, closed }
    public var formatVersion = 1
    public var reference: PersistentTerminalReference
    public var owner: PersistentTerminalOwner
    public var socketPath: String
    public var phase: Phase = .active
    public var nextSequence: UInt64 = 1
    public var deliveredThrough: UInt64 = 0
    public var deliveryInProgress = false
    public var incomplete = false
    public var pending: [RoutedControlEvent] = []
    public var recentDeliveredIDs: [UUID] = []

    public var id: UUID { reference.generationID }
    public var activeSocketPath: String? { phase == .active && owner.process.status == .alive ? socketPath : nil }
}

public struct RoutedControlEvent: Codable, Equatable, Sendable {
    public var id: UUID
    public var sequence: UInt64
    public var event: ControlAgentEvent
}

extension PersistentTerminalStore {
    public func hasControlRoute(for reference: PersistentTerminalReference) throws -> Bool {
        try withLock {
            try validate(reference)
            return try privateFileExists(directory.appendingPathComponent("route-\(reference.generationID.uuidString).json"))
        }
    }
    public func writeClaudeHookSettings(for reference: PersistentTerminalReference, helperURL: URL) throws -> URL {
        try withLock {
            try validate(reference)
            let url = directory.appendingPathComponent("hooks-\(reference.generationID.uuidString).json")
            let data = try ClaudeHooksConfig.settingsJSONData(hammerExecutablePath: helperURL.path,
                                                            sessionID: reference.leafID)
            _ = try privateFileExists(url)
            try data.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            guard try Data(contentsOf: url) == data else { throw PersistentTerminalError.io("Не удалось записать настройки хуков.") }
            return url
        }
    }

    public func publishRoute(for reference: PersistentTerminalReference, owner: PersistentTerminalOwner,
                             socketPath: String?) throws {
        if let socketPath {
            guard socketPath.hasPrefix("/"), !socketPath.utf8.contains(0), socketPath.utf8.count < 104 else {
                throw PersistentTerminalError.unsafePath(socketPath)
            }
        }
        try withLock {
            try validate(reference)
            guard try readRecord(reference)?.owner == owner, owner.process.status == .alive else {
                throw PersistentTerminalError.ownershipChanged
            }
            let url = routeURL(reference.generationID)
            var route: PersistentControlRoute
            if try privateFileExists(url) {
                let old: PersistentControlRoute = try readJSON(at: url)
                guard old.formatVersion == 1, old.reference == reference else { throw PersistentTerminalError.invalidReference }
                route = old
                route.owner = owner
                if let socketPath { route.socketPath = socketPath }
                route.phase = socketPath == nil ? .handoff : .active
            } else {
                guard let socketPath else { return }
                route = PersistentControlRoute(reference: reference, owner: owner, socketPath: socketPath)
            }
            try writeJSON(route, to: url)
            // A preallocated byte can record lost events even when the volume is full.
            let marker = routeIncompleteURL(route.id)
            if try !privateFileExists(marker) {
                try Data([0]).write(to: marker, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: marker.path)
            }
        }
    }

    public func controlRoute(id: UUID, namespaceID: UUID, sessionID: UUID? = nil) throws -> PersistentControlRoute {
        try withLock { try readRoute(id, namespaceID: namespaceID, sessionID: sessionID) }
    }

    public func setRoutePhase(_ phase: PersistentControlRoute.Phase, reference: PersistentTerminalReference,
                              owner: PersistentTerminalOwner) throws {
        try withLock {
            var route = try readRoute(reference.generationID, namespaceID: reference.namespaceID)
            guard route.owner == owner, owner.process.status == .alive else { throw PersistentTerminalError.ownershipChanged }
            route.phase = phase
            try writeJSON(route, to: routeURL(route.id))
        }
    }

    /// Persistent events always enter the journal before notifying the GUI. A lost
    /// socket response therefore cannot duplicate the event or reorder concurrent hooks.
    @discardableResult
    public func enqueueControlEvent(_ event: ControlAgentEvent, routeID: UUID, namespaceID: UUID, id: UUID = UUID()) throws -> Bool {
        do {
            return try withLock {
                var route = try readRoute(routeID, namespaceID: namespaceID, sessionID: event.sessionID)
                guard route.phase != .closed else { throw PersistentTerminalError.unavailable("Терминал закрыт.") }
                if route.recentDeliveredIDs.contains(id) || route.pending.contains(where: { $0.id == id }) { return true }
                let data = try JSONEncoder().encode(event)
                guard data.count <= 8_192, route.pending.count < 256, route.nextSequence < UInt64.max else {
                    route.incomplete = true
                    try writeJSON(route, to: routeURL(routeID))
                    return false
                }
                var targeted = event
                targeted.sessionID = route.reference.leafID
                route.pending.append(RoutedControlEvent(id: id, sequence: route.nextSequence, event: targeted))
                route.nextSequence += 1
                if try JSONEncoder().encode(route).count > 524_288 {
                    route.pending.removeLast()
                    route.incomplete = true
                    try writeJSON(route, to: routeURL(routeID))
                    return false
                }
                try writeJSON(route, to: routeURL(routeID))
                return true
            }
        } catch {
            markRouteIncomplete(routeID)
            throw error
        }
    }

    /// Commit the delivery cursor before applying GUI side effects (at most once).
    /// An interrupted delivery remains explicitly incomplete and requires reconciliation.
    public func beginControlDelivery(routeID: UUID, namespaceID: UUID, owner: PersistentTerminalOwner) throws -> PersistentControlRoute {
        try withLock {
            var route = try readRoute(routeID, namespaceID: namespaceID)
            guard route.owner == owner, owner.process.status == .alive, route.phase == .active else {
                throw PersistentTerminalError.ownershipChanged
            }
            if route.deliveryInProgress { route.incomplete = true }
            let delivery = route
            route.deliveredThrough = route.pending.last?.sequence ?? route.deliveredThrough
            route.recentDeliveredIDs = Array((route.recentDeliveredIDs + route.pending.map(\.id)).suffix(512))
            route.pending.removeAll()
            route.deliveryInProgress = true
            try writeJSON(route, to: routeURL(routeID))
            return delivery
        }
    }

    public func finishControlDelivery(routeID: UUID, namespaceID: UUID, owner: PersistentTerminalOwner, complete: Bool) throws {
        try withLock {
            var route = try readRoute(routeID, namespaceID: namespaceID)
            guard route.owner == owner, owner.process.status == .alive else { throw PersistentTerminalError.ownershipChanged }
            route.deliveryInProgress = false
            route.incomplete = route.incomplete || !complete
            try writeJSON(route, to: routeURL(routeID))
        }
    }

    private func readRoute(_ id: UUID, namespaceID: UUID, sessionID: UUID? = nil) throws -> PersistentControlRoute {
        var route: PersistentControlRoute = try readJSON(at: routeURL(id))
        guard route.formatVersion == 1, route.id == id, route.reference.namespaceID == namespaceID,
              route.owner.process.uid == geteuid(), sessionID == nil || sessionID == route.reference.leafID else {
            throw PersistentTerminalError.invalidReference
        }
        try validate(route.reference)
        guard let record = try readRecord(route.reference), record.owner == route.owner else {
            throw PersistentTerminalError.ownershipChanged
        }
        let marker = routeIncompleteURL(id)
        if try privateFileExists(marker), try Data(contentsOf: marker).first == 1 { route.incomplete = true }
        return route
    }

    private func routeURL(_ id: UUID) -> URL { directory.appendingPathComponent("route-\(id.uuidString).json") }
    private func routeIncompleteURL(_ id: UUID) -> URL { directory.appendingPathComponent("route-\(id.uuidString).incomplete") }

    private func markRouteIncomplete(_ id: UUID) {
        let path = routeIncompleteURL(id)
        guard (try? privateFileExists(path)) == true else { return }
        let fd = Darwin.open(path.path, O_WRONLY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { return }
        defer { Darwin.close(fd) }
        var value: UInt8 = 1
        _ = Darwin.pwrite(fd, &value, 1, 0)
    }
}

public struct PersistentControlContext: Sendable {
    public let store: PersistentTerminalStore
    public let route: PersistentControlRoute

    public static func resolve(environment: [String: String], sessionID: UUID? = nil) throws -> Self? {
        guard let rawID = environment["HAMMERTIME_ROUTE_ID"] else { return nil }
        guard let routeID = UUID(uuidString: rawID),
              let namespaceID = environment["HAMMERTIME_NAMESPACE_ID"].flatMap(UUID.init(uuidString:)),
              let path = environment["HAMMERTIME_STORE_PATH"], path.hasPrefix("/"), !path.utf8.contains(0) else {
            throw PersistentTerminalError.invalidReference
        }
        let store = PersistentTerminalStore(baseDirectory: URL(fileURLWithPath: path, isDirectory: true))
        let route = try store.controlRoute(id: routeID, namespaceID: namespaceID,
                                          sessionID: sessionID ?? environment["HAMMERTIME_SESSION_ID"].flatMap(UUID.init(uuidString:)))
        if let rawSessionID = environment["HAMMERTIME_SESSION_ID"], UUID(uuidString: rawSessionID) != route.reference.leafID {
            throw PersistentTerminalError.invalidReference
        }
        guard route.phase != .closed, route.phase == .handoff || route.owner.process.status == .alive else {
            throw PersistentTerminalError.ownershipChanged
        }
        return Self(store: store, route: route)
    }
}
