import Foundation

public struct PersistentTerminalAttachRequest: Equatable, Sendable {
    public let storePath: String
    public let runtimeID: String
    public let leafID: UUID
    public let generationID: UUID
    public let ownerID: UUID
    public let revision: UInt64

    public var arguments: [String] {
        ["terminal-attach", "--store", storePath, "--runtime", runtimeID,
         "--leaf", leafID.uuidString, "--generation", generationID.uuidString,
         "--owner", ownerID.uuidString, "--revision", String(revision)]
    }

    public init(storePath: String, runtimeID: String, leafID: UUID, generationID: UUID, ownerID: UUID, revision: UInt64) {
        self.storePath = storePath
        self.runtimeID = runtimeID
        self.leafID = leafID
        self.generationID = generationID
        self.ownerID = ownerID
        self.revision = revision
    }

    static func parse(_ arguments: [String]) throws -> Self {
        let invalid = HammertimeCLIParseError.invalidArguments("Invalid terminal attachment. Open it from Hammertime.")
        guard arguments.count == 12 else { throw invalid }
        var values: [String: String] = [:]
        for index in stride(from: 0, to: arguments.count, by: 2) {
            guard values.updateValue(arguments[index + 1], forKey: arguments[index]) == nil else { throw invalid }
        }
        guard let path = values["--store"], path.hasPrefix("/"), !path.utf8.contains(0),
              let runtime = values["--runtime"], PersistentTerminalReference.isValidRuntimeID(runtime),
              let leaf = values["--leaf"].flatMap(UUID.init(uuidString:)),
              let generation = values["--generation"].flatMap(UUID.init(uuidString:)),
              let owner = values["--owner"].flatMap(UUID.init(uuidString:)),
              let revision = values["--revision"].flatMap(UInt64.init) else { throw invalid }
        return Self(storePath: path, runtimeID: runtime, leafID: leaf, generationID: generation, ownerID: owner, revision: revision)
    }
}
