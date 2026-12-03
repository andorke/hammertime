import Darwin
import Foundation

extension PersistentTerminalStore {
    public func relocateOwned(_ reference: PersistentTerminalReference, owner: PersistentTerminalOwner,
                              sessionID: UUID, tabID: UUID, workspaceID: UUID) throws {
        try update(reference) { current in
            guard current?.owner == owner, owner.process.status == .alive, current?.handoff == nil else {
                throw PersistentTerminalError.ownershipChanged
            }
            current?.sessionID = sessionID
            current?.tabID = tabID
            current?.workspaceID = workspaceID
        }
    }

    /// Reserve input under the registry's interprocess lock before launching a client.
    public func claimOwner(_ reference: PersistentTerminalReference, owner: PersistentTerminalOwner,
                           handoffToken: UUID? = nil) throws -> UInt64 {
        guard owner.process.uid == geteuid(), owner.process.status == .alive else { throw PersistentTerminalError.ownershipChanged }
        return try update(reference) { current in
            guard var record = current else { throw PersistentTerminalError.ownershipChanged }
            if let client = record.client, client.status != .gone {
                throw PersistentTerminalError.occupied(record.owner?.instanceID ?? owner.instanceID)
            }
            if let previous = record.owner, previous != owner, previous.process.status != .gone {
                throw PersistentTerminalError.occupied(previous.instanceID)
            }
            if let handoff = record.handoff {
                guard handoff.token == handoffToken, record.owner?.process.status == .gone else {
                    throw PersistentTerminalError.ownershipChanged
                }
            } else if handoffToken != nil {
                throw PersistentTerminalError.ownershipChanged
            }
            guard record.ownershipRevision < UInt64.max else { throw PersistentTerminalError.invalidReference }
            record.owner = owner
            record.client = nil
            record.handoff = nil
            record.ownershipRevision += 1
            current = record
            return record.ownershipRevision
        }
    }

    /// The stable hammer helper calls this immediately before exec(tmux).
    /// exec keeps PID and start time, so the lease also covers the resulting tmux client.
    public func claimClient(_ reference: PersistentTerminalReference, instanceID: UUID,
                            revision: UInt64, client: TerminalProcessIdentity) throws {
        guard client.uid == geteuid(), client.status == .alive else { throw PersistentTerminalError.ownershipChanged }
        try update(reference) { current in
            guard let record = current, let owner = record.owner, owner.instanceID == instanceID,
                  owner.process.status == .alive, record.ownershipRevision == revision, record.handoff == nil else {
                throw PersistentTerminalError.ownershipChanged
            }
            if let previous = record.client, previous.status != .gone {
                throw PersistentTerminalError.unavailable("К терминалу уже подключён клиент.")
            }
            current?.client = client
        }
    }

    public func releaseFailedClient(_ reference: PersistentTerminalReference, client: TerminalProcessIdentity) throws {
        try update(reference) { current in
            if current?.client == client { current?.client = nil }
        }
    }

    public func prepareHandoff(_ reference: PersistentTerminalReference, owner: PersistentTerminalOwner,
                               handoff: PersistentTerminalHandoff) throws {
        try update(reference) { current in
            guard current?.owner == owner, owner.process.status == .alive,
                  current?.handoff == nil || current?.handoff == handoff else { throw PersistentTerminalError.ownershipChanged }
            current?.handoff = handoff
        }
    }

    public func cancelHandoff(_ reference: PersistentTerminalReference, owner: PersistentTerminalOwner,
                              token: UUID) throws {
        try update(reference) { current in
            guard current?.owner == owner, owner.process.status == .alive,
                  current?.handoff?.token == token else { throw PersistentTerminalError.ownershipChanged }
            current?.handoff = nil
        }
    }
}
