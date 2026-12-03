import Foundation

public struct AppUpdateTransaction: Codable, Equatable, Sendable {
    public enum Stage: String, Codable, Sendable {
        case staging, verified, preparing, checkpointed, detached, waitingForExit
        case replacing, launching, restoring, ready, committed, cancelled, recoveryNeeded, recovered
    }
    public var formatVersion = 1
    public var id: UUID
    public private(set) var stage: Stage = .staging
    public var targetPath: String
    public var stagedPath: String
    public var backupPath: String
    public var sourceBuild: String
    public var targetBuild: String
    public var sourceProcess: TerminalProcessIdentity?
    public var newProcess: TerminalProcessIdentity?
    public var helperProcess: TerminalProcessIdentity?
    public var recoveryTransactionID: UUID?
    public var expectedLeaves: Set<PersistentTerminalReference> = []
    public var lastError: String?
    public var createdAt: Date

    public init(id: UUID = UUID(), targetPath: String, stagedPath: String, backupPath: String,
                sourceBuild: String, targetBuild: String, sourceProcess: TerminalProcessIdentity? = nil, createdAt: Date = Date()) {
        self.id = id
        self.targetPath = targetPath
        self.stagedPath = stagedPath
        self.backupPath = backupPath
        self.sourceBuild = sourceBuild
        self.targetBuild = targetBuild
        self.sourceProcess = sourceProcess
        self.createdAt = createdAt
    }

    public mutating func advance(to next: Stage) throws {
        let valid: Bool
        switch (stage, next) {
        case (.staging, .verified), (.verified, .preparing), (.preparing, .checkpointed),
             (.checkpointed, .detached), (.detached, .waitingForExit), (.waitingForExit, .replacing),
             (.replacing, .launching), (.launching, .restoring), (.restoring, .ready), (.ready, .committed): valid = true
        case (.verified, .replacing), (.replacing, .committed): valid = sourceProcess == nil
        case (.waitingForExit, .cancelled), (.recoveryNeeded, .cancelled): valid = sourceProcess?.status == .alive && newProcess == nil
        case (_, .cancelled): valid = [.staging, .verified, .preparing, .checkpointed].contains(stage)
        case (.recoveryNeeded, .recovered): valid = recoveryTransactionID != nil || sourceProcess == nil
        case (_, .recoveryNeeded): valid = ![.committed, .cancelled, .recovered].contains(stage)
        default: valid = false
        }
        guard valid else { throw PersistentTerminalError.unavailable("Недопустимый этап обновления: \(stage.rawValue) → \(next.rawValue).") }
        stage = next
    }

    public mutating func acceptReady(transactionID: UUID, build: String, process: TerminalProcessIdentity,
                                     confirmedLeaves: Set<PersistentTerminalReference>) throws {
        guard stage == .restoring, transactionID == id, build == targetBuild,
              newProcess == process, process.status == .alive, confirmedLeaves == expectedLeaves else {
            throw PersistentTerminalError.unavailable("Новая сборка не подтвердила восстановление работы.")
        }
        try advance(to: .ready)
    }

    public var mayRecover: Bool {
        stage == .recoveryNeeded && sourceProcess?.status != .alive
            && (sourceProcess == nil || sourceProcess?.status == .gone)
            && (newProcess == nil || newProcess?.status == .gone)
    }
}
