import Darwin
import Foundation
import Testing
@testable import HammertimeCore

@Suite("PersistentTerminalService")
struct PersistentTerminalServiceTests {
    @Test("Control commands stop at their deadline and output limit")
    func boundedCommands() async throws {
        await #expect(throws: PersistentTerminalError.self) {
            try await TerminalControlCommand.run(executable: URL(fileURLWithPath: "/bin/sleep"),
                                                 arguments: ["10"], timeout: 0.1)
        }
        await #expect(throws: PersistentTerminalError.self) {
            try await TerminalControlCommand.run(executable: URL(fileURLWithPath: "/usr/bin/yes"),
                                                 arguments: [], outputLimit: 1024)
        }
        let result = try await TerminalControlCommand.run(executable: URL(fileURLWithPath: "/usr/bin/printf"),
                                                          arguments: ["%s", "spaces ' ; $(false)"])
        #expect(result.stdout == "spaces ' ; $(false)")
        #expect(result.exitCode == 0)
    }

    @Test("Invalid references, foreign namespaces, long sockets, and missing runtimes fail closed")
    func invalidReferences() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = PersistentTerminalStore(baseDirectory: root)
        let reference = PersistentTerminalReference(namespaceID: try store.namespaceID(), runtimeID: "absent", leafID: UUID())
        let runtime = PersistentTerminalRuntime(id: reference.runtimeID, directory: root.appendingPathComponent("runtime"))
        let service = PersistentTerminalService(store: store, runtime: runtime)
        let status = await service.availability(reference)
        guard case .incompatible = status else { Issue.record("Missing runtime must not look like a lost session"); return }
        var damaged = reference
        damaged.runtimeID = "../escape"
        await #expect(throws: PersistentTerminalError.self) { try await service.socketURL(for: damaged) }
        damaged = reference
        damaged.namespaceID = UUID()
        await #expect(throws: PersistentTerminalError.wrongNamespace) { try await service.socketURL(for: damaged) }
        damaged = reference
        damaged.runtimeID = String(repeating: "a", count: 80)
        await #expect(throws: PersistentTerminalError.self) { try await service.socketURL(for: damaged) }
    }

    @Test("Real PTY reconnect preserves shell, child, variables, output, argv, and private sockets",
          .enabled(if: ProcessInfo.processInfo.environment["HAMMERTIME_TEST_RUNTIME"] != nil))
    func realPTY() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ht-service-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try #require(ProcessInfo.processInfo.environment["HAMMERTIME_TEST_RUNTIME"])
        let runtime = try await installTerminalTestRuntime(at: root, backend: URL(fileURLWithPath: source))
        let cwd = root.appendingPathComponent("space ' quote ; $(touch INJECTED);\nslash\\name;")
        try FileManager.default.createDirectory(at: cwd, withIntermediateDirectories: true)
        let store = PersistentTerminalStore(baseDirectory: root)
        let reference = PersistentTerminalReference(namespaceID: try store.namespaceID(), runtimeID: runtime.id, leafID: UUID())
        let owner = PersistentTerminalOwner(instanceID: UUID(), process: try #require(.read(pid: getpid())), bundleID: "test")
        let service = PersistentTerminalService(store: store, runtime: runtime)
        let script = """
        export HT_SAVED='kept value'
        printf '%s' "$HT_TEST_VALUE" > env-value
        printf '%s' "$1" > arg-value
        printf '%s' "$$" > shell-pid
        (while :; do printf 'tick\\n' >> ticks; sleep 0.05; done) &
        printf '%s' "$!" > child-pid
        while IFS= read -r line; do printf '__REPLY_%s__\\n' "$HT_SAVED"; done
        """
        let record = PersistentTerminalRecord(reference: reference, sessionID: UUID(), tabID: UUID(),
                                             workspaceID: UUID(), workingDirectoryPath: cwd.path, owner: owner)
        let socket = try await service.socketURL(for: reference)
        defer {
            // Only this test's server. Never inspect or signal the user's tmux sessions.
            let cleanup = Process()
            cleanup.executableURL = runtime.executableURL
            cleanup.arguments = ["-N", "-S", socket.path, "kill-server"]
            cleanup.standardOutput = FileHandle.nullDevice
            cleanup.standardError = FileHandle.nullDevice
            if (try? cleanup.run()) != nil { cleanup.waitUntilExit() }
            try? FileManager.default.removeItem(at: socket.deletingLastPathComponent())
        }
        try await service.create(record, command: ["/bin/sh", "-c", script, "fixture", "literal ' ; $(false);"],
                                 environment: ["HT_TEST_VALUE": "value ' ; $(false);", "TMUX": "foreign", "TMUX_PANE": "%99"])
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: cwd.appendingPathComponent("child-pid").path) {
            try await Task.sleep(for: .milliseconds(20))
        }
        func read(_ name: String) throws -> String { try String(contentsOf: cwd.appendingPathComponent(name), encoding: .utf8) }
        let shell = try #require(TerminalProcessIdentity.read(pid: Int32(read("shell-pid"))!))
        let child = try #require(TerminalProcessIdentity.read(pid: Int32(read("child-pid"))!))
        #expect(try read("env-value") == "value ' ; $(false);")
        #expect(try read("arg-value") == "literal ' ; $(false);")
        let sibling = PersistentTerminalReference(namespaceID: reference.namespaceID, runtimeID: runtime.id, leafID: UUID())
        try await service.create(PersistentTerminalRecord(reference: sibling, sessionID: UUID(), tabID: UUID(),
                workspaceID: record.workspaceID, workingDirectoryPath: cwd.path, owner: owner),
                command: ["/bin/sh", "-c", "printf '%s' \"$HT_TEST_VALUE\" > sibling-value; exec /bin/sleep 30"],
                environment: ["HT_TEST_VALUE": "different second session"])
        #expect(try read("sibling-value") == "different second session")
        try await service.terminate(sibling, owner: owner)
        #expect(shell.status == .alive)
        #expect(!FileManager.default.fileExists(atPath: cwd.appendingPathComponent("INJECTED").path))
        #expect(try FileManager.default.attributesOfItem(atPath: socket.path)[.posixPermissions] as? Int == 0o600)
        #expect(try FileManager.default.attributesOfItem(atPath: socket.deletingLastPathComponent().path)[.posixPermissions] as? Int == 0o700)
        let python = """
        import os,pty,sys,json,select,time,signal
        args=json.loads(sys.argv[1]); env=dict(os.environ,TERM='xterm-256color');env.pop('TMUX',None)
        pid,fd=pty.fork()
        if pid==0: os.execve(args[0],args,env)
        trace=b''; sent=False; end=time.monotonic()+3
        try:
            while time.monotonic()<end:
                if not sent and time.monotonic()>end-2.7: os.write(fd,b'check\\n');sent=True
                if select.select([fd],[],[],0.05)[0]:
                    try:
                        chunk=os.read(fd,65536)
                        if not chunk: break
                        trace+=chunk
                    except OSError: break
                if b'__REPLY_kept value__' in trace:
                    if sys.argv[2]=='crash': break
                    open(sys.argv[2],'w').write('ready')
            assert b'__REPLY_kept value__' in trace,repr(trace[-1000:])
        finally:
            if os.waitpid(pid,os.WNOHANG)[0]==0: os.kill(pid,signal.SIGKILL);os.waitpid(pid,0)
            os.close(fd)
        print('PTY_OK')
        """
        for iteration in 0..<2 {
            let attachment = try await service.reconnect(reference, owner: owner)
            let argv = try String(decoding: JSONEncoder().encode([attachment.executableURL.path] + attachment.arguments), as: UTF8.self)
            let ready = root.appendingPathComponent("ready")
            let connection = Task {
                try await TerminalControlCommand.run(executable: URL(fileURLWithPath: "/usr/bin/python3"),
                        arguments: ["-c", python, argv, iteration == 0 ? "crash" : ready.path], timeout: 5)
            }
            if iteration == 1 {
                for _ in 0..<100 where !FileManager.default.fileExists(atPath: ready.path) {
                    try await Task.sleep(for: .milliseconds(20))
                }
                #expect(FileManager.default.fileExists(atPath: ready.path))
                await #expect(throws: PersistentTerminalError.self) { try await service.reconnect(reference, owner: owner) }
                try await service.detach(reference, owner: owner)
            }
            let result = try await connection.value
            #expect(result.exitCode == 0, "\(result.stderr)")
            #expect(result.stdout.contains("PTY_OK"))
            try await service.detach(reference, owner: owner)
            let before = try read("ticks").count
            try await Task.sleep(for: .milliseconds(150))
            #expect(try read("ticks").count > before)
            #expect(shell.status == .alive)
            #expect(child.status == .alive)
            #expect(await service.availability(reference, owner: owner) == .available)
        }
        let metadata = try await service.metadata(reference)
        #expect(metadata.shell == shell)
        #expect(URL(fileURLWithPath: metadata.workingDirectoryPath).resolvingSymlinksInPath().path == cwd.resolvingSymlinksInPath().path)
        await #expect(throws: PersistentTerminalError.self) {
            try await service.create(record, command: ["/usr/bin/false"], environment: [:])
        }
        var wrongGeneration = reference
        wrongGeneration.generationID = UUID()
        await #expect(throws: PersistentTerminalError.self) { try await service.reconnect(wrongGeneration, owner: owner) }
        try await service.terminate(reference, owner: owner)
        #expect(await service.availability(reference, owner: owner) == .missing)
        await #expect(throws: PersistentTerminalError.self) { try await service.reconnect(reference, owner: owner) }
        #expect(shell.status == .gone)
        #expect(child.status == .gone)
    }
}

func installTerminalTestRuntime(at directory: URL, backend: URL) async throws -> PersistentTerminalRuntime {
    let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let resources = repo.appendingPathComponent("Vendor/libghostty-spm/Sources/GhosttyTerminal/Resources")
    return try await PersistentTerminalRuntimeStore(baseDirectory: directory).install(
        backendDirectory: backend, helperURL: repo.appendingPathComponent(".build/debug/hammer"),
        ghosttyDirectory: resources.appendingPathComponent("Ghostty"), terminfoDirectory: resources.appendingPathComponent("terminfo"))
}
