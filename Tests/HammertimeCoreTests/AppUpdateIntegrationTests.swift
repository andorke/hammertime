import AppKit
import Darwin
import Foundation
import Testing
@testable import HammertimeCore

@Suite("AppUpdateIntegration", .serialized,
       .enabled(if: ProcessInfo.processInfo.environment["HAMMERTIME_TEST_APP"] != nil))
struct AppUpdateIntegrationTests {
    @Test("Live replacement and rollback preserve windows, dirty buffers and live shells")
    func localUpdate() async throws { try await update(afterQuit: false) }

    @Test("Quit, cold install and normal launch preserve windows, buffers and live shells")
    func closeAndReopen() async throws { try await update(afterQuit: true) }

    private func update(afterQuit: Bool) async throws {
        let fm = FileManager.default
        let input = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["HAMMERTIME_TEST_APP"]))
        let root = fm.temporaryDirectory.appendingPathComponent("ht-update-e2e-\(UUID())")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        print("Update integration evidence: \(root.path)")
        let target = root.appendingPathComponent("Hammertime-Dev.app")
        let candidate = root.appendingPathComponent("Candidate.app")
        for (url, build) in [(target, "100"), (candidate, "101")] {
            try fm.copyItem(at: input, to: url)
            _ = try await command("/usr/libexec/PlistBuddy", ["-c", "Set :CFBundleVersion \(build)", url.appendingPathComponent("Contents/Info.plist").path])
            _ = try await command("/usr/bin/codesign", ["--force", "--sign", "-", url.path])
        }
        let base = root.appendingPathComponent("state")
        let updateStore = UpdateCheckpointStore(baseDirectory: base)
        let terminalStore = PersistentTerminalStore(baseDirectory: base)
        let resources = target.appendingPathComponent("Contents/Resources")
        let ghostty = resources.appendingPathComponent("GhosttyKit_GhosttyTerminal.bundle/Contents/Resources")
        // Delete only this fixture's original helper after caching it. Old shells
        // must continue to resolve their helper without the source bundle.
        let helperSource = root.appendingPathComponent("helper-source")
        try fm.copyItem(at: target.appendingPathComponent("Contents/MacOS/hammer"), to: helperSource)
        let runtime = try await PersistentTerminalRuntimeStore(baseDirectory: base).install(
            backendDirectory: resources.appendingPathComponent("TerminalRuntime"), helperURL: helperSource,
            ghosttyDirectory: ghostty.appendingPathComponent("Ghostty"), terminfoDirectory: ghostty.appendingPathComponent("terminfo"))
        try fm.removeItem(at: helperSource)
        let service = PersistentTerminalService(store: terminalStore, runtime: runtime)
        let source = Process()
        source.executableURL = URL(fileURLWithPath: "/bin/sleep")
        source.arguments = ["180"]
        try source.run()
        let sourceIdentity = try #require(TerminalProcessIdentity.read(pid: source.processIdentifier))
        let owner = PersistentTerminalOwner(instanceID: UUID(), process: sourceIdentity, bundleID: "dev.hammertime.app.dev")
        let namespace = try terminalStore.namespaceID()
        let seedID = UUID()
        var leaves: [UpdateTerminalCheckpoint] = []
        var windows: [UpdateWindowCheckpoint] = []
        var sockets = Set<URL>()
        var children: [UUID: TerminalProcessIdentity] = [:]
        var leafDirectories: [UUID: URL] = [:]
        defer {
            if sourceIdentity.status == .alive { _ = kill(sourceIdentity.pid, SIGTERM) }
            // Only exact, private fixture processes and backend sockets are stopped.
            if let processes = try? AppBundleUpdateService.runningProcesses(in: target) {
                for process in processes where process.status == .alive { _ = kill(process.pid, SIGTERM) }
            }
            for socket in sockets {
                let cleanup = Process()
                cleanup.executableURL = runtime.executableURL
                cleanup.arguments = ["-N", "-S", socket.path, "kill-server"]
                cleanup.standardOutput = FileHandle.nullDevice
                cleanup.standardError = FileHandle.nullDevice
                try? cleanup.run()
            }
        }
        for windowIndex in 0..<2 {
            let directory = root.appendingPathComponent("project-\(windowIndex)")
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            try "enable_agent_control = true\n".write(to: directory.appendingPathComponent(".hammertime.toml"), atomically: true, encoding: .utf8)
            _ = try await command("/usr/bin/git", ["-C", directory.path, "init", "-b", "main"])
            _ = try await command("/usr/bin/git", ["-C", directory.path, "-c", "core.hooksPath=/dev/null", "-c", "user.name=Update fixture", "-c", "user.email=fixture@localhost", "commit", "--allow-empty", "-m", "fixture"])
            let worktree = root.appendingPathComponent("worktree-\(windowIndex)")
            _ = try await command("/usr/bin/git", ["-C", directory.path, "worktree", "add", "-b", "fixture", worktree.path])
            try "enable_agent_control = true\n".write(to: worktree.appendingPathComponent(".hammertime.toml"), atomically: true, encoding: .utf8)
            let title = "Local verification"
            var workspace = WorkspaceContext(rootURL: directory, name: "\(title) \(windowIndex)")
            var other = WorkspaceContext(rootURL: worktree, name: "\(title) worktree \(windowIndex)")
            let first = UUID(), second = UUID(), third = UUID(), fourth = UUID()
            let tree = TerminalSplitNode.split(axis: .vertical, ratio: 0.4, first: .leaf(sessionID: first),
                second: .split(axis: .horizontal, ratio: 0.6, first: .leaf(sessionID: second), second: .leaf(sessionID: third)))
            let tab = workspace.openTerminal(TerminalSession(id: first, workingDirectory: directory, splitRoot: tree))
            let otherTab = other.openTerminal(TerminalSession(id: fourth, workingDirectory: worktree,
                isolationMode: .worktree(WorktreeSessionMetadata(worktreePath: worktree, branch: "fixture", baseBranch: "main", mainRepositoryURL: directory))))
            for leaf in [first, second, third, fourth] {
                let leafDirectory = leaf == fourth ? worktree : directory
                let ref = PersistentTerminalReference(namespaceID: namespace, runtimeID: runtime.id, leafID: leaf)
                let record = PersistentTerminalRecord(reference: ref, sessionID: leaf == fourth ? fourth : first,
                    tabID: leaf == fourth ? otherTab.id : tab.id, workspaceID: leaf == fourth ? other.id : workspace.id,
                    workingDirectoryPath: leafDirectory.path, owner: owner)
                let script = """
                HT_SAVED='kept-\(leaf.uuidString)'
                \(leaf == fourth ? "printf '\\033[?1049h\\033[H'" : ":")
                (while :; do printf 'tick\\n' >> '\(leaf.uuidString).ticks'; sleep 0.05; done) &
                printf '%s' "$!" > '\(leaf.uuidString).child'
                printf 'before-%s\\n' "$HT_SAVED"
                while IFS= read -r line; do printf 'reply-%s-%s\\n' "$HT_SAVED" "$line"; done
                """
                sockets.insert(try await service.socketURL(for: ref))
                try await service.create(record, command: ["/bin/sh", "-c", script], environment: [
                    "HOME": root.path, "HAMMERTIME_SESSION_ID": leaf.uuidString,
                    "HAMMERTIME_ROUTE_ID": ref.generationID.uuidString,
                    "HAMMERTIME_NAMESPACE_ID": namespace.uuidString, "HAMMERTIME_STORE_PATH": base.path
                ], controlSocketPath: "/tmp/ht-fixture-unconnected.sock")
                let shell = try await service.metadata(ref).shell
                leaves.append(UpdateTerminalCheckpoint(reference: ref, shell: shell, wasAttached: true))
                let snapshot = TerminalLeafSnapshot(workingDirectoryPath: leafDirectory.path, persistentReference: ref)
                if leaf == fourth {
                    other.updateTerminalSession(tabID: otherTab.id) { $0.leafSnapshots[leaf] = snapshot }
                } else {
                    workspace.updateTerminalSession(tabID: tab.id) { $0.leafSnapshots[leaf] = snapshot }
                }
                leafDirectories[leaf] = leafDirectory
            }
            let file = directory.appendingPathComponent("dirty.txt")
            try "original".write(to: file, atomically: true, encoding: .utf8)
            let editor = workspace.openFile(file)
            _ = workspace.selectTab(id: tab.id)
            let state = AppWorkspaceState(workspaces: [workspace, other], stageLayoutMode: windowIndex == 0 ? .split : .swarm,
                primarySplitTerminalID: tab.id, secondarySplitTerminalID: otherTab.id)
            let project = HammertimeProject.snapshot(id: UUID(), name: workspace.name, appState: state, sectionHeightRatios: [:])
            try HammertimeProjectStore(baseDirectory: base).saveProject(project)
            windows.append(UpdateWindowCheckpoint(window: WindowSnapshot(projectID: project.id), project: project,
                editors: [EditorBufferCheckpoint(tabID: editor.id, filePath: file.path, dirtyText: "unsaved \(windowIndex) 🦊",
                    baseFingerprint: EditorContentFingerprint(text: "original"), selectionLocation: 2, selectionLength: 3,
                    scrollX: 0, scrollY: 0)], focusedTabID: tab.id, focusedLeafID: second))
            if windowIndex == 1 { try "changed by agent".write(to: file, atomically: true, encoding: .utf8) }
        }
        let checkpoint = UpdateCheckpoint(transactionID: seedID, sourceBuild: "100", targetBuild: "100", sourceOwner: owner,
            windows: windows, activeWindowID: windows.first?.window.id, terminals: leaves)
        try updateStore.save(checkpoint)
        var seed = AppUpdateTransaction(id: seedID, targetPath: target.path, stagedPath: candidate.path,
            backupPath: root.appendingPathComponent("seed-backup.app").path, sourceBuild: "100", targetBuild: "100", sourceProcess: sourceIdentity)
        seed.expectedLeaves = Set(leaves.map(\.reference))
        for stage: AppUpdateTransaction.Stage in [.verified, .preparing, .checkpointed, .detached, .waitingForExit, .replacing, .launching] {
            try seed.advance(to: stage)
        }
        try updateStore.saveTransaction(seed)
        try #require(sourceIdentity.status == .alive && kill(sourceIdentity.pid, SIGTERM) == 0)
        let seedExitDeadline = ContinuousClock.now + .seconds(5)
        while sourceIdentity.status != .gone, ContinuousClock.now < seedExitDeadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        try #require(sourceIdentity.status == .gone)
        let gui = Process()
        // A bundle outside the checkout must also work when build-cache reads
        // are denied; otherwise an absolute SwiftPM resource fallback can hide
        // a packaging defect on the developer's machine.
        let checkout = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let deniedBuildPath = String(reflecting: checkout.appendingPathComponent(".build").path)
        gui.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        // macOS rejects setuid login(1) even under an allow-default sandbox.
        // Ghostty uses login for its child, so exempt that executable only.
        // The GUI still cannot resolve any resource through the build cache.
        let profile = "(version 1) (allow default) (deny file-read* (subpath \(deniedBuildPath))) "
            + "(allow process-exec (literal \"/usr/bin/login\") (with no-sandbox))"
        gui.arguments = ["-p", profile,
            target.appendingPathComponent("Contents/MacOS/HammertimeApp").path,
            "--restore-update", seedID.uuidString, "--update-store", base.path]
        let log = root.appendingPathComponent("source-gui.log")
        #expect(fm.createFile(atPath: log.path, contents: nil))
        let output = try FileHandle(forWritingTo: log)
        gui.standardOutput = output; gui.standardError = output
        try gui.run()
        try output.close()
        try await waitReady(seedID, store: updateStore)
        try updateStore.updateTransaction(seedID) { try $0.advance(to: .committed) }
        let originalGUI = try #require(updateStore.transaction(seedID).newProcess)
        // A forked terminal child briefly reports the GUI executable before
        // exec(login). Wait for that transition, but never accept two GUIs.
        let processDeadline = ContinuousClock.now + .seconds(3)
        var sourceProcesses = try AppBundleUpdateService.runningProcesses(in: target)
        while sourceProcesses.count > 1, sourceProcesses.contains(originalGUI), ContinuousClock.now < processDeadline {
            try await Task.sleep(for: .milliseconds(50))
            sourceProcesses = try AppBundleUpdateService.runningProcesses(in: target)
        }
        try #require(sourceProcesses == [originalGUI])
        let manifest = try #require(LiveInstanceSessionRegistry(baseDirectory: base).readPeerManifests(pruneStale: false).first { $0.processIdentity == originalGUI })
        print("Source capabilities: protocol=\(String(describing: manifest.updateProtocol)) bundle=\(manifest.bundlePath ?? "nil") target=\(target.resolvingSymlinksInPath().path)")
        try #require(manifest.updateProtocol == 1 && manifest.updateSocketPath != nil)
        for leaf in leaves {
            let directory = try #require(leafDirectories[leaf.reference.leafID])
            let pid = try #require(Int32(String(contentsOf: directory.appendingPathComponent("\(leaf.reference.leafID).child"), encoding: .utf8)))
            let identity: TerminalProcessIdentity = try #require(TerminalProcessIdentity.read(pid: pid))
            children[leaf.reference.leafID] = identity
        }

        let hookRef = try #require(leaves.first?.reference)
        if afterQuit {
            // Use the ordinary application termination API for this exact fixture.
            // The installer for a closed app must leave it closed until we reopen it.
            try await quit(originalGUI)
            let bundleID = owner.bundleID
            let quitCheckpoint = try #require(try updateStore.loadForReopen(bundleID: bundleID))
            let dirtyText = Set(checkpoint.windows.flatMap(\.editors).compactMap(\.dirtyText))
            #expect(Set(quitCheckpoint.windows.flatMap(\.editors).compactMap(\.dirtyText)) == dirtyText)
            #expect(quitCheckpoint.sourceOwner.process == originalGUI)
            #expect(quitCheckpoint.windows.map(\.window.id) == checkpoint.windows.map(\.window.id))
            var ticksBeforeInstall: [UUID: Int] = [:]
            for (leaf, directory) in leafDirectories {
                ticksBeforeInstall[leaf] = try Data(contentsOf: directory.appendingPathComponent("\(leaf).ticks")).count
            }
            _ = try await command("/usr/bin/env", ["HAMMERTIME_STORE_PATH=\(base.path)",
                "HAMMERTIME_NAMESPACE_ID=\(namespace)", "HAMMERTIME_ROUTE_ID=\(hookRef.generationID)",
                "HAMMERTIME_SESSION_ID=\(hookRef.leafID)", runtime.helperURL.path, "event", "needs_input"])
            let queued = try terminalStore.controlRoute(id: hookRef.generationID, namespaceID: namespace)
            try #require(queued.phase == .handoff && queued.pending.map(\.sequence) == [1])
            let cli = candidate.appendingPathComponent("Contents/MacOS/hammer").path
            _ = try await command(cli, ["update", "--bundle", candidate.path, "--target", target.path, "--store", base.path], timeout: 60)
            #expect(try AppBundleUpdateService.runningProcesses(in: target).isEmpty)
            #expect(try await AppBundleUpdateService.inspect(target).build == "101")
            for leaf in leaves {
                let id = leaf.reference.leafID
                let ticks = try #require(leafDirectories[id]).appendingPathComponent("\(id).ticks")
                #expect(try Data(contentsOf: ticks).count > ticksBeforeInstall[id, default: 0])
                #expect(try await service.metadata(leaf.reference).shell == leaf.shell)
                #expect(children[id]?.status == .alive)
            }
            let reopened = Process()
            reopened.executableURL = gui.executableURL
            reopened.arguments = ["-p", profile, target.appendingPathComponent("Contents/MacOS/HammertimeApp").path,
                                  "--update-store", base.path]
            let reopenLog = root.appendingPathComponent("reopened-gui.log")
            try Data().write(to: reopenLog)
            let reopenOutput = try FileHandle(forWritingTo: reopenLog)
            reopened.standardOutput = reopenOutput; reopened.standardError = reopenOutput
            try reopened.run()
            try reopenOutput.close()
            let reopenIdentity = try #require(TerminalProcessIdentity.read(pid: reopened.processIdentifier))
            let reopenDeadline = ContinuousClock.now + .seconds(45)
            while try updateStore.loadForReopen(bundleID: bundleID) != nil, ContinuousClock.now < reopenDeadline {
                try #require(reopenIdentity.status == .alive)
                try await Task.sleep(for: .milliseconds(200))
            }
            try #require(updateStore.loadForReopen(bundleID: bundleID) == nil)
            let afterReopen = try terminalStore.controlRoute(id: hookRef.generationID, namespaceID: namespace)
            #expect(afterReopen.owner.process == reopenIdentity && afterReopen.deliveredThrough == 1 && afterReopen.pending.isEmpty)
            for leaf in leaves {
                #expect(try await service.metadata(leaf.reference).shell == leaf.shell)
                #expect(try terminalStore.record(for: leaf.reference)?.owner?.process == reopenIdentity)
            }
            try await quit(reopenIdentity)
            let resaved = try #require(try updateStore.loadForReopen(bundleID: bundleID))
            #expect(resaved.sourceBuild == "101" && resaved.sourceOwner.process == reopenIdentity)
            #expect(Set(resaved.windows.flatMap(\.editors).compactMap(\.dirtyText)) == dirtyText)
            #expect(resaved.windows.map(\.window.id) == quitCheckpoint.windows.map(\.window.id))
            try JSONEncoder().encode(resaved).write(to: root.appendingPathComponent("verified-reopen.json"))
            print("Manual Quit → local installation → normal launch restored both windows and all \(leaves.count) shells.")
            return
        }
        let handoffHooks = Task {
            let deadline = ContinuousClock.now + .seconds(110)
            while ContinuousClock.now < deadline {
                let route = try terminalStore.controlRoute(id: hookRef.generationID, namespaceID: namespace)
                if route.phase == .handoff {
                    for event in ["needs_input", "idle"] {
                        _ = try await command("/usr/bin/env", ["HAMMERTIME_STORE_PATH=\(base.path)",
                            "HAMMERTIME_NAMESPACE_ID=\(namespace)", "HAMMERTIME_ROUTE_ID=\(hookRef.generationID)",
                            "HAMMERTIME_SESSION_ID=\(hookRef.leafID)", runtime.helperURL.path, "event", event])
                    }
                    return
                }
                try await Task.sleep(for: .milliseconds(50))
            }
            throw PersistentTerminalError.unavailable("No handoff observed for live hook test")
        }
        defer { handoffHooks.cancel() }
        let measuredDirectories = leafDirectories
        let gapMeasurement = Task {
            let deadline = ContinuousClock.now + .seconds(110)
            while originalGUI.status != .gone, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(50))
            }
            let detachedAt = ContinuousClock.now
            var ticksAtDetach: [UUID: Int] = [:]
            for (leaf, directory) in measuredDirectories {
                ticksAtDetach[leaf] = try Data(contentsOf: directory.appendingPathComponent("\(leaf).ticks")).count
            }
            while ContinuousClock.now < deadline {
                let values = try FileManager.default.contentsOfDirectory(at: updateStore.directory, includingPropertiesForKeys: nil)
                    .compactMap { UUID(uuidString: $0.lastPathComponent) }.filter { $0 != seedID }
                    .compactMap { try? updateStore.transaction($0) }
                if values.contains(where: { [.ready, .committed].contains($0.stage) }) {
                    for (leaf, directory) in measuredDirectories {
                        #expect(try Data(contentsOf: directory.appendingPathComponent("\(leaf).ticks")).count > ticksAtDetach[leaf, default: 0])
                    }
                    return detachedAt.duration(to: .now)
                }
                try await Task.sleep(for: .milliseconds(100))
            }
            throw PersistentTerminalError.unavailable("GUI readiness timeout while measuring interruption")
        }
        defer { gapMeasurement.cancel() }

        let start = ContinuousClock.now
        var result = ""
        for attempt in 0..<3 {
            do {
                result = try await command(candidate.appendingPathComponent("Contents/MacOS/hammer").path,
                    ["update", "--bundle", candidate.path, "--target", target.path, "--store", base.path], timeout: 110)
                break
            } catch {
                let message = error.localizedDescription
                let starting = message.contains("выполняется Git-операция") || message.contains("запущено несколько процессов")
                guard attempt < 2, starting else { throw error }
                #expect(originalGUI.status == .alive)
                for leaf in leaves { #expect(try await service.metadata(leaf.reference).shell == leaf.shell) }
                print("Startup preflight left the GUI and shells alive; retrying after scans and fork/exec")
                try await Task.sleep(for: .seconds(1))
            }
        }
        print("Update CLI: \(result.trimmingCharacters(in: .whitespacesAndNewlines)); elapsed \(start.duration(to: .now))")
        try await handoffHooks.value
        let gap = try await gapMeasurement.value
        print("Measured GUI interruption: \(gap); background output continued throughout the gap")
        #expect(originalGUI.status == .gone)
        let newTransactions = try fm.contentsOfDirectory(at: updateStore.directory, includingPropertiesForKeys: nil)
            .compactMap { UUID(uuidString: $0.lastPathComponent) }.filter { $0 != seedID }
        let completed = try #require(newTransactions.compactMap { try? updateStore.transaction($0) }.first { $0.stage == .committed })
        #expect(completed.stage == .committed)
        #expect(completed.newProcess?.status == .alive)
        let saved = try updateStore.load(completed.id)
        #expect(saved.windows.count == 2)
        #expect(saved.windows.map { $0.project.workspaces.count } == [2, 2])
        #expect(Set(saved.windows.flatMap(\.editors).compactMap(\.dirtyText)) == ["unsaved 0 🦊", "unsaved 1 🦊"])
        #expect(try String(contentsOf: root.appendingPathComponent("project-0/dirty.txt"), encoding: .utf8) == "original")
        #expect(try String(contentsOf: root.appendingPathComponent("project-1/dirty.txt"), encoding: .utf8) == "changed by agent")
        for leaf in leaves {
            #expect(try await service.metadata(leaf.reference).shell == leaf.shell)
            #expect(children[leaf.reference.leafID]?.status == .alive)
            let ticks = try #require(leafDirectories[leaf.reference.leafID]).appendingPathComponent("\(leaf.reference.leafID).ticks")
            let before = try Data(contentsOf: ticks).count
            let tickDeadline = ContinuousClock.now + .seconds(2)
            while try Data(contentsOf: ticks).count == before, ContinuousClock.now < tickDeadline {
                try await Task.sleep(for: .milliseconds(100))
            }
            #expect(try Data(contentsOf: ticks).count > before)
            let socket = try await service.socketURL(for: leaf.reference)
            _ = try await command(runtime.executableURL.path, ["-N", "-S", socket.path, "send-keys", "-t", "=\(leaf.reference.backendSessionName):", "after", "Enter"])
            try await Task.sleep(for: .milliseconds(50))
            let screen = try await command(runtime.executableURL.path, ["-N", "-S", socket.path, "capture-pane", "-p", "-J", "-S", "-", "-t", "=\(leaf.reference.backendSessionName):"])
            #expect(screen.contains("reply-kept-\(leaf.reference.leafID.uuidString)-after"))
        }
        let delivered = try terminalStore.controlRoute(id: hookRef.generationID, namespaceID: namespace)
        #expect(delivered.owner.process == completed.newProcess)
        #expect(delivered.pending.isEmpty && delivered.deliveredThrough == 2 && !delivered.incomplete)
        try JSONEncoder().encode(completed).write(to: root.appendingPathComponent("verified-update.json"))
        // Simulate a helper lost after replacement. A live GUI blocks recovery;
        // an incompatible shared project blocks rollback even after its crash.
        let recoveryID = UUID()
        var recoveryCheckpoint = saved
        recoveryCheckpoint.transactionID = recoveryID
        try updateStore.save(recoveryCheckpoint)
        var interrupted = AppUpdateTransaction(id: recoveryID, targetPath: completed.targetPath,
            stagedPath: completed.stagedPath, backupPath: completed.backupPath,
            sourceBuild: completed.sourceBuild, targetBuild: completed.targetBuild, sourceProcess: completed.sourceProcess)
        interrupted.newProcess = completed.newProcess
        interrupted.expectedLeaves = completed.expectedLeaves
        try interrupted.advance(to: .recoveryNeeded)
        try updateStore.saveTransaction(interrupted)
        let recoverArguments = ["recover-update", "--transaction", recoveryID.uuidString, "--store", base.path]
        let cli = candidate.appendingPathComponent("Contents/MacOS/hammer").path
        let blocked = try await TerminalControlCommand.run(executable: URL(fileURLWithPath: cli), arguments: recoverArguments, timeout: 10)
        #expect(blocked.exitCode == 1 && blocked.stderr.contains("ещё работает"))
        let newGUI = try #require(completed.newProcess)
        #expect(newGUI.status == .alive)
        #expect(try await AppBundleUpdateService.inspect(target).build == "101")
        // Only this fixture's exact PID/start identity is crashed.
        try #require(newGUI.status == .alive)
        #expect(kill(newGUI.pid, SIGKILL) == 0)
        let crashDeadline = ContinuousClock.now + .seconds(5)
        while newGUI.status != .gone, ContinuousClock.now < crashDeadline { try await Task.sleep(for: .milliseconds(50)) }
        try #require(newGUI.status == .gone)
        let projectID = try #require(saved.windows.first?.project.id)
        let projectFile = HammertimeProjectStore(baseDirectory: base).projectsDirectory.appendingPathComponent("\(projectID).json")
        let projectData = try Data(contentsOf: projectFile)
        var future = try #require(JSONSerialization.jsonObject(with: projectData) as? [String: Any])
        future["formatVersion"] = 999
        let futureData = try JSONSerialization.data(withJSONObject: future)
        try futureData.write(to: projectFile, options: .atomic)
        await #expect(throws: (any Error).self) { try await command(cli, recoverArguments, timeout: 110) }
        #expect(try Data(contentsOf: projectFile) == futureData)
        #expect(try await AppBundleUpdateService.inspect(target).build == "101")
        try projectData.write(to: projectFile, options: .atomic)
        _ = try await command(cli, recoverArguments, timeout: 110)
        let recovered = try updateStore.transaction(recoveryID)
        #expect(recovered.stage == .recovered)
        let child = try updateStore.transaction(#require(recovered.recoveryTransactionID))
        #expect(child.stage == .committed && child.newProcess?.status == .alive)
        #expect(try await AppBundleUpdateService.inspect(target).build == "100")
        for leaf in leaves { #expect(try await service.metadata(leaf.reference).shell == leaf.shell) }
        _ = try await command(cli, recoverArguments, timeout: 110)
        #expect(try updateStore.transaction(recoveryID).recoveryTransactionID == child.id)
        try JSONEncoder().encode(recovered).write(to: root.appendingPathComponent("verified-recovery.json"))


    }

    private func quit(_ identity: TerminalProcessIdentity) async throws {
        try await MainActor.run {
            try #require(identity.status == .alive)
            let application = try #require(NSRunningApplication(processIdentifier: identity.pid))
            try #require(application.terminate())
        }
        let deadline = ContinuousClock.now + .seconds(25)
        while identity.status != .gone, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(100)) }
        try #require(identity.status == .gone)
    }

    private func waitReady(_ id: UUID, store: UpdateCheckpointStore) async throws {
        let deadline = ContinuousClock.now + .seconds(45)
        while ContinuousClock.now < deadline {
            let value = try store.transaction(id)
            if value.stage == .ready { return }
            if value.stage == .recoveryNeeded { throw PersistentTerminalError.unavailable(value.lastError ?? "restoration failed") }
            try await Task.sleep(for: .milliseconds(200))
        }
        throw PersistentTerminalError.unavailable("Fixture GUI did not confirm ready; journal: \(store.transactionDirectory(id).path)")
    }

    private func command(_ executable: String, _ arguments: [String], timeout: TimeInterval = 30) async throws -> String {
        let result = try await TerminalControlCommand.run(executable: URL(fileURLWithPath: executable), arguments: arguments, timeout: timeout, outputLimit: 262_144)
        guard result.exitCode == 0 else { throw PersistentTerminalError.unavailable(result.stderr + result.stdout) }
        return result.stdout
    }
}
