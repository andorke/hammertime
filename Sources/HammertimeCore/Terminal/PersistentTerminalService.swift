import Darwin
import Foundation

public struct PersistentTerminalAttachment: Sendable {
    public let executableURL: URL
    public let arguments: [String]
    public let environment: [String: String]
}

public struct PersistentTerminalMetadata: Sendable {
    public let shell: TerminalProcessIdentity
    public let workingDirectoryPath: String
    public let title: String
}

/// A client of stock tmux. The GUI owns neither the backend nor the payload PTY.
public actor PersistentTerminalService {
    public let store: PersistentTerminalStore
    public let runtime: PersistentTerminalRuntime

    public init(store: PersistentTerminalStore, runtime: PersistentTerminalRuntime) {
        self.store = store
        self.runtime = runtime
    }

    public func referenceForNewLeaf(_ leafID: UUID) throws -> PersistentTerminalReference {
        PersistentTerminalReference(namespaceID: try store.namespaceID(), runtimeID: runtime.id, leafID: leafID)
    }

    public func socketURL(for reference: PersistentTerminalReference) throws -> URL {
        guard reference.isValid else { throw PersistentTerminalError.invalidReference }
        guard reference.namespaceID == (try store.namespaceID()) else { throw PersistentTerminalError.wrongNamespace }
        let namespace = reference.namespaceID.uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let directory = URL(fileURLWithPath: "/tmp/ht-\(geteuid())-\(namespace)", isDirectory: true)
        let socket = directory.appendingPathComponent("\(reference.runtimeID).sock")
        guard socket.path.utf8.count < MemoryLayout.size(ofValue: sockaddr_un().sun_path) else {
            throw PersistentTerminalError.unsafePath("Слишком длинный путь сокета runtime.")
        }
        guard mkdir(directory.path, 0o700) == 0 || errno == EEXIST else {
            throw PersistentTerminalError.unsafePath(directory.path)
        }
        var info = stat()
        guard lstat(directory.path, &info) == 0, info.st_uid == geteuid(),
              (info.st_mode & S_IFMT) == S_IFDIR, (info.st_mode & 0o077) == 0 else {
            throw PersistentTerminalError.unsafePath(directory.path)
        }
        return socket
    }

    public func create(_ record: PersistentTerminalRecord, command: [String],
                       environment: [String: String], columns: Int = 80, rows: Int = 24,
                       controlSocketPath: String? = nil) async throws {
        let reference = record.reference
        try validateRuntime(reference)
        try LiveInstanceSessionRegistry(baseDirectory: store.directory.deletingLastPathComponent()).requirePersistentTerminalWriters()
        guard let owner = record.owner, owner.process.uid == geteuid(), owner.process.status == .alive,
              let executable = command.first, executable.hasPrefix("/"), !command.contains(where: { $0.utf8.contains(0) }),
              !record.workingDirectoryPath.utf8.contains(0), command.count <= 256,
              command.reduce(0, { $0 + $1.utf8.count }) <= 131_072 else {
            throw PersistentTerminalError.invalidReference
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: record.workingDirectoryPath, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw PersistentTerminalError.unsafePath(record.workingDirectoryPath)
        }
        let socket = try socketURL(for: reference)
        _ = try socketExists(socket)
        var env = try cleanedEnvironment(environment)
        // tmux supplies the inner terminal identity. Passing the outer Ghostty
        // TERM through new-session -e would override that identity.
        for key in ["TERM", "TERM_PROGRAM", "TERM_PROGRAM_VERSION"] { env.removeValue(forKey: key) }
        // Persist intent first. A timeout can mean the server accepted the command;
        // retrying create on the same identity must never launch its payload again.
        try store.update(reference) { current in
            guard current == nil else { throw PersistentTerminalError.unavailable("Сессия уже создавалась. Проверьте подключение.") }
            current = record
        }
        if let controlSocketPath { try store.publishRoute(for: reference, owner: owner, socketPath: controlSocketPath) }
        var create = ["new-session", "-d", "-s", reference.backendSessionName,
                      "-x", String(max(1, min(columns, 1000))), "-y", String(max(1, min(rows, 1000))),
                      "-c", record.workingDirectoryPath]
        create += ["--"] + command
        let result = try await control(reference, commands: [create, ["set-option", "-t", target(reference) + ":",
                                               "@hammertime_generation", reference.generationID.uuidString]],
                                       mayStart: true, environment: env)
        guard result.exitCode == 0 else { throw PersistentTerminalError.unavailable(result.stderr) }
        _ = try socketExists(socket)
        guard let pane = try await inspect(reference) else { throw PersistentTerminalError.unavailable("Созданная сессия исчезла.") }
        try store.update(reference) { current in
            guard current?.owner == owner else { throw PersistentTerminalError.ownershipChanged }
            current?.shell = pane.shell
            current?.state = pane.dead ? .exited : .running
        }
    }

    public func availability(_ reference: PersistentTerminalReference,
                             owner: PersistentTerminalOwner? = nil) async -> PersistentTerminalAvailability {
        do {
            try validateRuntime(reference)
            guard let record = try store.record(for: reference) else {
                return .unknown("Запись живой сессии недоступна.")
            }
            if record.state == .exited, record.shell == nil || record.shell?.status == .gone { return .missing }
            if let current = record.owner, current != owner {
                switch current.process.status {
                case .alive: return .occupied(instanceID: current.instanceID)
                case .unknown: return .unknown("Не удалось проверить владельца сессии.")
                case .gone: break
                }
            }
            guard let pane = try await inspect(reference) else {
                if record.shell?.status == .alive || record.shell?.status == .unknown || record.state == .starting {
                    return .unknown("Backend недоступен; завершение команды не подтверждено.")
                }
                return .missing
            }
            if pane.dead { return .missing }
            if let shell = record.shell, shell != pane.shell { return .unknown("Процесс сессии изменился.") }
            return .available
        } catch PersistentTerminalError.incompatible(let reason) {
            return .incompatible(reason)
        } catch {
            return .unknown(error.localizedDescription)
        }
    }

    public func reconnect(_ reference: PersistentTerminalReference,
                          owner: PersistentTerminalOwner, handoffToken: UUID? = nil) async throws -> PersistentTerminalAttachment {
        guard owner.process.uid == geteuid(), owner.process.status == .alive else { throw PersistentTerminalError.ownershipChanged }
        try LiveInstanceSessionRegistry(baseDirectory: store.directory.deletingLastPathComponent()).requirePersistentTerminalWriters()
        switch await availability(reference, owner: owner) {
        case .available: break
        case .occupied(let id): throw PersistentTerminalError.occupied(id)
        case .incompatible(let reason): throw PersistentTerminalError.incompatible(reason)
        case .unknown(let reason): throw PersistentTerminalError.unavailable(reason)
        case .missing: throw PersistentTerminalError.unavailable("Терминальная сессия завершена.")
        }
        guard try await clients(reference).isEmpty else {
            throw PersistentTerminalError.occupied(owner.instanceID)
        }
        let revision = try store.claimOwner(reference, owner: owner, handoffToken: handoffToken)
        let request = PersistentTerminalAttachRequest(storePath: store.directory.deletingLastPathComponent().path,
                        runtimeID: reference.runtimeID, leafID: reference.leafID, generationID: reference.generationID,
                        ownerID: owner.instanceID, revision: revision)
        var clientEnvironment = try cleanedEnvironment([:])
        // The embedding Ghostty surface supplies its terminal capabilities.
        // Inheriting TERM=dumb from a build/launcher breaks the tmux client.
        for key in ["TERM", "TERM_PROGRAM", "TERM_PROGRAM_VERSION"] { clientEnvironment.removeValue(forKey: key) }
        return PersistentTerminalAttachment(executableURL: runtime.helperURL, arguments: request.arguments,
                environment: clientEnvironment)
    }

    /// Used only by the stable helper, after reserving its own PID/start-time lease.
    public func clientAttachment(_ reference: PersistentTerminalReference, instanceID: UUID,
                                 revision: UInt64, client: TerminalProcessIdentity) async throws -> PersistentTerminalAttachment {
        try validateRuntime(reference)
        try store.claimClient(reference, instanceID: instanceID, revision: revision, client: client)
        do {
            guard let pane = try await inspect(reference), !pane.dead, try await clients(reference).isEmpty,
                  let record = try store.record(for: reference), record.client == client,
                  record.owner?.instanceID == instanceID, record.owner?.process.status == .alive,
                  record.handoff == nil, record.ownershipRevision == revision,
                  record.shell == nil || record.shell == pane.shell else { throw PersistentTerminalError.ownershipChanged }
            try store.update(reference) { current in
                guard current?.client == client, current?.ownershipRevision == revision, current?.handoff == nil else {
                    throw PersistentTerminalError.ownershipChanged
                }
                current?.state = .running
                current?.shell = pane.shell
            }
            return PersistentTerminalAttachment(executableURL: runtime.executableURL,
                    arguments: try baseArguments(reference, mayStart: false) + ["attach-session", "-E", "-t", target(reference)],
                    environment: try cleanedEnvironment([:]))
        } catch {
            try? store.releaseFailedClient(reference, client: client)
            throw error
        }
    }

    /// Detach the owned view; explicit close is a separate operation. Keep its ownership.
    public func isAttached(_ reference: PersistentTerminalReference, owner: PersistentTerminalOwner) async throws -> Bool {
        try requireOwner(reference, owner)
        guard let record = try store.record(for: reference), let client = record.client, client.status == .alive,
              let pane = try await inspect(reference), !pane.dead, record.shell == pane.shell else { return false }
        return try await clients(reference) == [client.pid]
    }

    public func detach(_ reference: PersistentTerminalReference, owner: PersistentTerminalOwner) async throws {
        try requireOwner(reference, owner)
        guard try await inspect(reference) != nil else { return }
        if try await clients(reference).isEmpty { return }
        try requireOwner(reference, owner)
        let result = try await control(reference, commands: [["detach-client", "-s", target(reference)]])
        if result.exitCode != 0, try await !clients(reference).isEmpty {
            throw PersistentTerminalError.unavailable(result.stderr)
        }
    }

    public func terminate(_ reference: PersistentTerminalReference, owner: PersistentTerminalOwner) async throws {
        try requireOwner(reference, owner)
        let pane = try await inspect(reference)
        if pane == nil, try store.record(for: reference)?.state == .starting {
            throw PersistentTerminalError.unavailable("Завершение запуска ещё не подтверждено. Повторите закрытие.")
        }
        if pane != nil {
            try requireOwner(reference, owner)
            let result = try await control(reference, commands: [["kill-session", "-t", target(reference)]])
            guard result.exitCode == 0 else { throw PersistentTerminalError.unavailable(result.stderr) }
        }
        try store.update(reference) { current in
            guard current?.owner == owner else { throw PersistentTerminalError.ownershipChanged }
            current?.state = .exited
            current?.client = nil
        }
    }

    public func metadata(_ reference: PersistentTerminalReference) async throws -> PersistentTerminalMetadata {
        let result = try await control(reference, commands: [["list-panes", "-s", "-t", target(reference), "-F",
            "#{session_name}\t#{pane_pid}\t#{pane_dead}\t#{@hammertime_generation}\t#{q:pane_title}\t#{q:pane_path}\t#{q:pane_current_path}"]])
        guard result.exitCode == 0 else { throw PersistentTerminalError.unavailable(result.stderr) }
        let rows = try Self.parseQuotedMetadata(result.stdout)
        guard rows.count == 1, let fields = rows.first, fields.count == 7 else { throw PersistentTerminalError.invalidReference }
        let pane = try parsePane(Array(fields.prefix(4)), reference: reference)
        guard !pane.dead, let shell = pane.shell else {
            throw PersistentTerminalError.unavailable("Терминальная сессия завершена.")
        }
        let reportedPath = fields[5]
        let cwd: String
        if let url = URL(string: reportedPath), url.isFileURL, [nil, "", "localhost"].contains(url.host) {
            cwd = url.path
        } else {
            cwd = fields[6]
        }
        return PersistentTerminalMetadata(shell: shell, workingDirectoryPath: cwd, title: fields[4])
    }

    private struct Pane { var shell: TerminalProcessIdentity?; var dead: Bool }

    private func inspect(_ reference: PersistentTerminalReference) async throws -> Pane? {
        try validateRuntime(reference)
        let socket = try socketURL(for: reference)
        guard try socketExists(socket) else { return nil }
        let result = try await control(reference, commands: [["list-panes", "-s", "-t", target(reference), "-F",
            "#{session_name}\t#{pane_pid}\t#{pane_dead}\t#{@hammertime_generation}"]])
        if result.exitCode != 0 {
            let sessions = try await control(reference, commands: [["list-sessions", "-F", "#{session_name}"]])
            guard sessions.exitCode == 0 else {
                if try socketHasNoListener(socket) { return nil }
                throw PersistentTerminalError.unavailable(result.stderr)
            }
            guard !sessions.stdout.split(separator: "\n").contains(Substring(reference.backendSessionName)) else {
                throw PersistentTerminalError.unavailable(result.stderr)
            }
            return nil
        }
        let lines = result.stdout.split(separator: "\n")
        guard lines.count == 1 else { throw PersistentTerminalError.unavailable("Нарушена структура терминальной сессии.") }
        return try parsePane(lines[0].split(separator: "\t", omittingEmptySubsequences: false).map(String.init), reference: reference)
    }

    private func parsePane(_ fields: [String], reference: PersistentTerminalReference) throws -> Pane {
        guard fields.count == 4, fields[0] == reference.backendSessionName,
              fields[3] == reference.generationID.uuidString, let pid = Int32(fields[1]),
              fields[2] == "0" || fields[2] == "1" else { throw PersistentTerminalError.invalidReference }
        let dead = fields[2] == "1"
        let shell = TerminalProcessIdentity.read(pid: pid)
        guard dead || shell?.uid == geteuid() else { throw PersistentTerminalError.unavailable("Не удалось проверить процесс сессии.") }
        return Pane(shell: shell, dead: dead)
    }

    /// tmux's q: modifier prefixes each special byte (including tabs/newlines)
    /// with a backslash. Decode data without evaluating it as a shell command.
    static func parseQuotedMetadata(_ text: String) throws -> [[String]] {
        var rows: [[String]] = [], fields: [String] = [], bytes: [UInt8] = []
        var escaped = false
        for byte in text.utf8 {
            if escaped { bytes.append(byte); escaped = false }
            else if byte == 92 { escaped = true }
            else if byte == 9 || byte == 10 {
                fields.append(String(decoding: bytes, as: UTF8.self))
                bytes.removeAll(keepingCapacity: true)
                if byte == 10 { rows.append(fields); fields.removeAll(keepingCapacity: true) }
            } else { bytes.append(byte) }
        }
        guard !escaped, bytes.isEmpty, fields.isEmpty else { throw PersistentTerminalError.invalidReference }
        return rows
    }

    private func validateRuntime(_ reference: PersistentTerminalReference) throws {
        guard reference.isValid else { throw PersistentTerminalError.invalidReference }
        guard reference.runtimeID == runtime.id else { throw PersistentTerminalError.incompatible("Нужен прежний runtime сессии.") }
        try runtime.validate()
    }

    private func clients(_ reference: PersistentTerminalReference) async throws -> [Int32] {
        let result = try await control(reference, commands: [["list-clients", "-t", target(reference), "-F", "#{client_pid}"]])
        guard result.exitCode == 0 else { throw PersistentTerminalError.unavailable(result.stderr) }
        return try result.stdout.split(separator: "\n").map {
            guard let pid = Int32($0), pid > 0 else { throw PersistentTerminalError.unavailable("Неверный ответ о клиентах сессии.") }
            return pid
        }
    }

    private func requireOwner(_ reference: PersistentTerminalReference, _ owner: PersistentTerminalOwner) throws {
        guard owner.process.status == .alive, try store.record(for: reference)?.owner == owner else {
            throw PersistentTerminalError.ownershipChanged
        }
    }

    private func target(_ reference: PersistentTerminalReference) -> String { "=" + reference.backendSessionName }

    private func baseArguments(_ reference: PersistentTerminalReference, mayStart: Bool) throws -> [String] {
        (mayStart ? [] : ["-N"]) + ["-S", try socketURL(for: reference).path, "-f", runtime.configurationURL.path]
    }

    private func control(_ reference: PersistentTerminalReference, commands: [[String]],
                         mayStart: Bool = false, environment: [String: String]? = nil) async throws -> TerminalControlCommand.Output {
        try validateRuntime(reference)
        // tmux's argv parser treats a trailing semicolon as a command separator,
        // even without a shell. Escape that one character in every literal argv.
        let arguments = commands.enumerated().flatMap { index, command in
            (index == 0 ? [] : [";"]) + command.map {
                $0.hasSuffix(";") ? String($0.dropLast()) + "\\;" : $0
            }
        }
        return try await TerminalControlCommand.run(executable: runtime.executableURL,
                arguments: try baseArguments(reference, mayStart: mayStart) + arguments,
                environment: try environment ?? cleanedEnvironment([:]))
    }

    private func cleanedEnvironment(_ overrides: [String: String]) throws -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        for key in ["HAMMERTIME_ROUTE_ID", "HAMMERTIME_NAMESPACE_ID", "HAMMERTIME_STORE_PATH", "HAMMERTIME_SOCKET", "HAMMERTIME_SESSION_ID", "HAMMERTIME_WORKSPACE_ID"] {
            env.removeValue(forKey: key)
        }
        env.merge(overrides) { _, value in value }
        env.merge(runtime.environment) { _, value in value }
        env["PATH"] = runtime.helperURL.deletingLastPathComponent().path + ":" + (env["PATH"] ?? "/usr/bin:/bin")
        for key in ["TMUX", "TMUX_PANE"] { env.removeValue(forKey: key) }
        env["LC_ALL"] = "en_US.UTF-8"
        guard env.count <= 1024, env.reduce(0, { $0 + $1.key.utf8.count + $1.value.utf8.count }) <= 262_144,
              env.allSatisfy({ !$0.key.isEmpty && !$0.key.contains("=") && !$0.key.utf8.contains(0) && !$0.value.utf8.contains(0) }) else {
            throw PersistentTerminalError.unavailable("Недопустимое окружение терминала.")
        }
        return env
    }

    private func socketExists(_ url: URL) throws -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            if errno == ENOENT { return false }
            throw PersistentTerminalError.unsafePath(url.path)
        }
        guard info.st_uid == geteuid(), (info.st_mode & S_IFMT) == S_IFSOCK, (info.st_mode & 0o077) == 0 else {
            throw PersistentTerminalError.unsafePath(url.path)
        }
        return true
    }

    /// A stale socket file is not a live server. Confirm only ENOENT/refused;
    /// a full backlog or any other uncertain failure remains unknown.
    private func socketHasNoListener(_ url: URL) throws -> Bool {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw PersistentTerminalError.unavailable("Не удалось проверить сокет runtime.") }
        defer { Darwin.close(fd) }
        guard fcntl(fd, F_SETFL, O_NONBLOCK) != -1 else { return false }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(url.path.utf8) + [0]) }
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        if result == -1 { return errno == ENOENT || errno == ECONNREFUSED }
        var uid: uid_t = 0, gid: gid_t = 0
        guard getpeereid(fd, &uid, &gid) == 0, uid == geteuid() else { throw PersistentTerminalError.unsafePath(url.path) }
        return false
    }
}
