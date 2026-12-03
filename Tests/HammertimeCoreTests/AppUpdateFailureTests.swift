import Darwin
import Foundation
import Testing
@testable import HammertimeCore

@Suite("AppUpdateFailures", .serialized)
struct AppUpdateFailureTests {
    private func command(_ executable: String, _ arguments: [String]) async throws {
        let value = try await TerminalControlCommand.run(executable: URL(fileURLWithPath: executable), arguments: arguments, timeout: 30)
        guard value.exitCode == 0 else { throw PersistentTerminalError.io(value.stderr + value.stdout) }
    }

    private func bundle(_ directory: URL, name: String, build: String, identifier: String = "dev.hammertime.app.dev",
                        minimumOS: String = "15.0", updateProtocol: Int = 1, architecture: String? = nil) async throws -> URL {
        let fm = FileManager.default
        let url = directory.appendingPathComponent(name + ".app")
        let macOS = url.appendingPathComponent("Contents/MacOS")
        try fm.createDirectory(at: macOS, withIntermediateDirectories: true)
        #if arch(arm64)
        let hostArchitecture = "arm64"
        #else
        let hostArchitecture = "x86_64"
        #endif
        let arch = architecture ?? hostArchitecture
        let stub = directory.appendingPathComponent("fixture-\(arch)")
        if !fm.fileExists(atPath: stub.path) {
            let source = directory.appendingPathComponent("fixture.c")
            try "#include <unistd.h>\nint main(int argc, char **argv) { if (argc > 1) sleep(60); return 0; }\n"
                .write(to: source, atomically: true, encoding: .utf8)
            try await command("/usr/bin/clang", ["-arch", arch, "-mmacosx-version-min=15.0", source.path, "-o", stub.path])
        }
        for name in ["HammertimeApp", "hammer"] {
            let executable = macOS.appendingPathComponent(name)
            try fm.copyItem(at: stub, to: executable)
            try await command("/usr/bin/codesign", ["--force", "--sign", "-", executable.path])
        }
        let plist: [String: Any] = ["CFBundleIdentifier": identifier, "CFBundleVersion": build,
            "CFBundleExecutable": "HammertimeApp", "CFBundlePackageType": "APPL", "LSMinimumSystemVersion": minimumOS,
            "HammertimeUpdateProtocol": updateProtocol, "HammertimeCheckpointVersion": 1]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: url.appendingPathComponent("Contents/Info.plist"))
        try await command("/usr/bin/codesign", ["--force", "--sign", "-", url.path])
        return url
    }

    @Test("Cold installation replaces a complete signed bundle without launching it; stale and unsafe candidates fail")
    func coldAndInvalidCandidates() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("ht-update-failures-\(UUID())")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path); try? fm.removeItem(at: root) }
        let target = try await bundle(root, name: "Target", build: "100")
        let candidate = try await bundle(root, name: "Candidate", build: "101")
        let base = root.appendingPathComponent("state")
        let store = UpdateCheckpointStore(baseDirectory: base)
        let registry = LiveInstanceSessionRegistry(baseDirectory: base)
        let value = try await AppBundleUpdateService.prepare(bundle: candidate, target: target, store: store, registry: registry)
        try await AppBundleInstaller.install(transactionID: value.id, store: store)
        #expect(try store.transaction(value.id).stage == .committed)
        #expect(try AppBundleUpdateService.runningProcesses(in: target).isEmpty)
        #expect(try await AppBundleUpdateService.inspect(target).build == "101")
        #expect(try await AppBundleUpdateService.inspect(URL(fileURLWithPath: value.backupPath)).build == "100")
        await #expect(throws: (any Error).self) { try await AppBundleUpdateService.prepare(bundle: candidate, target: target, store: store, registry: registry) }
        let link = root.appendingPathComponent("Link.app")
        try fm.createSymbolicLink(at: link, withDestinationURL: candidate)
        await #expect(throws: (any Error).self) { try await AppBundleUpdateService.inspect(link) }
        for (name, identifier, minimumOS) in [("WrongID", "other.app", "15.0"), ("FutureOS", "dev.hammertime.app.dev", "99.0")] {
            let invalid = try await bundle(root, name: name, build: "102", identifier: identifier, minimumOS: minimumOS)
            await #expect(throws: (any Error).self) { try await AppBundleUpdateService.inspect(invalid) }
        }
        #if arch(arm64)
        let wrongArchitecture = try await bundle(root, name: "Intel", build: "102", architecture: "x86_64")
        await #expect(throws: (any Error).self) { try await AppBundleUpdateService.inspect(wrongArchitecture) }
        #endif
        let next = try await bundle(root, name: "Next", build: "102")
        for afterSwap in [false, true] {
            let staged = root.appendingPathComponent("Interrupted-\(UUID()).app")
            try fm.copyItem(at: next, to: staged)
            var interrupted = AppUpdateTransaction(targetPath: target.path, stagedPath: staged.path,
                backupPath: root.appendingPathComponent("Missing-\(UUID()).app").path,
                sourceBuild: "101", targetBuild: "102")
            try interrupted.advance(to: .verified)
            try interrupted.advance(to: .replacing)
            try store.saveTransaction(interrupted)
            if afterSwap {
                // Crash between atomic exchange and moving the old bundle to backup.
                #expect(renameatx_np(AT_FDCWD, target.path, AT_FDCWD, staged.path, UInt32(RENAME_SWAP)) == 0)
            }
            try await AppBundleInstaller.recover(transactionID: interrupted.id, store: store)
            #expect(try store.transaction(interrupted.id).stage == .recovered)
            #expect(try await AppBundleUpdateService.inspect(target).build == "101")
            #expect(try AppBundleUpdateService.runningProcesses(in: target).isEmpty)
            try await AppBundleInstaller.recover(transactionID: interrupted.id, store: store)
        }
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: root.path)
        await #expect(throws: (any Error).self) { try await AppBundleUpdateService.prepare(bundle: next, target: target, store: store, registry: registry) }
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
        try Data("tampered".utf8).write(to: next.appendingPathComponent("Contents/MacOS/hammer"))
        await #expect(throws: (any Error).self) { try await AppBundleUpdateService.inspect(next) }
        #expect(try await AppBundleUpdateService.inspect(target).build == "101")
    }

    @Test("Legacy and multiple owners stay alive; /var and /private/var identify the same signed processes")
    func legacyAndMultipleOwners() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("ht-update-legacy-\(UUID())")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        var processes: [Process] = []
        var identities: [TerminalProcessIdentity] = []
        defer {
            // Foundation's waitUntilExit can wait on a different run loop after
            // an async suspension. Use the captured identity for bounded cleanup.
            for identity in identities where identity.status == .alive { _ = kill(identity.pid, SIGTERM) }
            for _ in 0..<100 where identities.contains(where: { $0.status == .alive }) { usleep(10_000) }
            try? fm.removeItem(at: root)
        }
        let target = try await bundle(root, name: "Legacy", build: "100", updateProtocol: 0)
        let candidate = try await bundle(root, name: "Next", build: "101")
        let base = root.appendingPathComponent("state")
        for _ in 0..<2 {
            let process = Process()
            process.executableURL = target.appendingPathComponent("Contents/MacOS/HammertimeApp")
            process.arguments = ["60"]
            try process.run()
            processes.append(process)
            identities.append(try #require(TerminalProcessIdentity.read(pid: process.processIdentifier)))
            let expected = Set(identities)
            let direct = Set(try AppBundleUpdateService.runningProcesses(in: target))
            #expect(direct == expected)
            if target.path.hasPrefix("/var/") {
                let alias = URL(fileURLWithPath: "/private" + target.path)
                let canonical = Set(try AppBundleUpdateService.runningProcesses(in: alias))
                #expect(canonical == expected)
            }
            await #expect(throws: (any Error).self) {
                try await AppBundleUpdateService.prepare(bundle: candidate, target: target,
                    store: UpdateCheckpointStore(baseDirectory: base), registry: LiveInstanceSessionRegistry(baseDirectory: base))
            }
            let allRunning = processes.allSatisfy { $0.isRunning }
            #expect(allRunning)
            #expect(try await AppBundleUpdateService.inspect(target, requireUpdateProtocol: false).build == "100")
        }
    }

    @Test("Actual full isolated volume rejects staging and retains the journal incompleteness marker",
          .enabled(if: ProcessInfo.processInfo.environment["HAMMERTIME_TEST_DISK_IMAGE"] == "1"))
    func fullVolume() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("ht-update-disk-\(UUID())")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let mount = root.appendingPathComponent("volume")
        try fm.createDirectory(at: mount, withIntermediateDirectories: true)
        let image = root.appendingPathComponent("fixture.dmg")
        try await command("/usr/bin/hdiutil", ["create", "-size", "64m", "-fs", "HFS+", "-volname", "HT Update Fixture", image.path])
        try await command("/usr/bin/hdiutil", ["attach", "-nobrowse", "-mountpoint", mount.path, image.path])
        do {
            let candidate = try await bundle(root, name: "Candidate", build: "101")
            #expect(try await AppBundleUpdateService.inspect(candidate).build == "101")
            let base = mount.appendingPathComponent("state")
            await #expect(throws: (any Error).self) {
                try await AppBundleUpdateService.prepare(bundle: candidate, target: mount.appendingPathComponent("Target.app"),
                    store: UpdateCheckpointStore(baseDirectory: base), registry: LiveInstanceSessionRegistry(baseDirectory: base))
            }
            let store = PersistentTerminalStore(baseDirectory: base)
            let ref = PersistentTerminalReference(namespaceID: try store.namespaceID(), runtimeID: "test", leafID: UUID())
            let owner = PersistentTerminalOwner(instanceID: UUID(), process: try #require(TerminalProcessIdentity.read(pid: getpid())), bundleID: "test")
            try store.save(PersistentTerminalRecord(reference: ref, sessionID: ref.leafID, tabID: UUID(), workspaceID: UUID(), workingDirectoryPath: root.path, owner: owner))
            try store.publishRoute(for: ref, owner: owner, socketPath: "/tmp/full-volume-fixture.sock")
            let filler = mount.appendingPathComponent("filler")
            #expect(fm.createFile(atPath: filler.path, contents: nil))
            let handle = try FileHandle(forWritingTo: filler)
            let block = Data(repeating: 0x7f, count: 4096)
            var full = false
            for _ in 0..<20_000 {
                do { try handle.write(contentsOf: block) }
                catch { full = true; break }
            }
            try handle.close()
            try #require(full)
            #expect(throws: (any Error).self) {
                try store.enqueueControlEvent(ControlAgentEvent(sessionID: ref.leafID, event: .idle), routeID: ref.generationID, namespaceID: ref.namespaceID)
            }
            let marker = store.directory.appendingPathComponent("route-\(ref.generationID).incomplete")
            #expect(try Data(contentsOf: marker) == Data([1]))
            try fm.removeItem(at: filler)
            try await command("/usr/bin/hdiutil", ["detach", mount.path])
            try fm.removeItem(at: root)
        } catch {
            try? await command("/usr/bin/hdiutil", ["detach", mount.path])
            throw error
        }
    }

    @Test("Installer timeout leaves an unresponsive original owner alive and its bundle unchanged")
    func refusedExit() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("ht-update-timeout-\(UUID())")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let target = try await bundle(root, name: "Target", build: "100")
        let staged = try await bundle(root, name: "Staged", build: "101")
        let process = Process()
        process.executableURL = target.appendingPathComponent("Contents/MacOS/HammertimeApp")
        process.arguments = ["60"]
        try process.run()
        let identity = try #require(TerminalProcessIdentity.read(pid: process.processIdentifier))
        defer {
            if identity.status == .alive { _ = kill(identity.pid, SIGTERM) }
            for _ in 0..<100 where identity.status == .alive { usleep(10_000) }
            try? fm.removeItem(at: root)
        }
        let store = UpdateCheckpointStore(baseDirectory: root.appendingPathComponent("state"))
        var value = AppUpdateTransaction(targetPath: target.path, stagedPath: staged.path,
            backupPath: root.appendingPathComponent("Backup.app").path, sourceBuild: "100", targetBuild: "101", sourceProcess: identity)
        for stage: AppUpdateTransaction.Stage in [.verified, .preparing, .checkpointed, .detached, .waitingForExit] {
            try value.advance(to: stage)
        }
        try store.saveTransaction(value)
        await #expect(throws: (any Error).self) { try await AppBundleInstaller.install(transactionID: value.id, store: store) }
        let failed = try store.transaction(value.id)
        #expect(failed.stage == .recoveryNeeded && failed.lastError?.contains("не завершился") == true)
        #expect(identity.status == .alive)
        #expect(try await AppBundleUpdateService.inspect(target).build == "100")
        #expect(!fm.fileExists(atPath: value.backupPath))
        try store.updateTransaction(value.id) { try $0.advance(to: .cancelled) }
    }
}
