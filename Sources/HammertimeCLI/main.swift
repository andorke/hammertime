import Darwin
import Foundation
import HammertimeCore

private func printUsage() {
    let usage = """
    Usage: hammer <command> [options]

    Commands:
      event <type> [--session <uuid>] [--title <text>] [--agent-id <id>] [--parent-agent-id <id>] [--tool <name>] [--reason <text>]
      hook <claude|agy|codex> [--session <uuid>] [--socket <path>]
      install-hooks <claude|agy|codex> [--uninstall]
      open <path[:line[:col]]>
      open-stage <url-or-path> [--tab preview|diff|source|web] [--session <uuid>]
      diff <path>
      notify <title> [body]
      update --bundle <path> --target <path> [--store <path>]
      recover-update --transaction <uuid> [--store <path>]
    """
    print(usage)
}

private func resolvedExecutablePath() -> String {
    let rawArg = CommandLine.arguments.first ?? "hammer"
    if rawArg.contains("/") {
        return URL(fileURLWithPath: rawArg).standardizedFileURL.resolvingSymlinksInPath().path
    }
    if let execURL = Bundle.main.executableURL {
        return execURL.standardizedFileURL.resolvingSymlinksInPath().path
    }
    return rawArg
}

private func run() async -> Int32 {
    let environment = ProcessInfo.processInfo.environment
    let args = Array(CommandLine.arguments.dropFirst())

    let command: HammertimeCLICommand
    do {
        command = try HammertimeCLIParser.parse(arguments: args, environment: environment)
    } catch {
        fputs("hammer: \(error.localizedDescription)\n", stderr)
        return 1
    }

    switch command {
    case .bundleInUse(let path):
        do { return try AppBundleUpdateService.runningProcesses(in: URL(fileURLWithPath: path)).isEmpty ? 0 : 1 }
        catch { fputs("hammer: \(error.localizedDescription)\n", stderr); return 2 }
    case .update(let bundle, let target, let base):
        return await updateApplication(bundlePath: bundle, targetPath: target, storePath: base)
    case .updateHelper(let id, let base):
        do {
            try await AppBundleInstaller.install(transactionID: id, store: updateStore(base))
            return 0
        } catch { fputs("hammer update: \(error.localizedDescription)\n", stderr); return 1 }
    case .recoverUpdate(let id, let base):
        do {
            try await AppBundleInstaller.recover(transactionID: id, store: updateStore(base))
            return 0
        } catch { fputs("hammer recovery: \(error.localizedDescription)\n", stderr); return 1 }
    case .terminalAttach(let request):
        return await attachTerminal(request)
    case .help:
        printUsage()
        return 0

    case .event(let event):
        sendAgentEvent(event, command: command, environment: environment)
        return 0

    case .hookClaude(let sessionID, _):
        let stdinData = FileHandle.standardInput.readDataToEndOfFile()
        if let event = ClaudeHookMapper.mapHookPayload(stdinData, sessionID: sessionID) {
            sendAgentEvent(event, command: command, environment: environment)
        }
        return 0

    case .hookAgy(let sessionID, _):
        let stdinData = FileHandle.standardInput.readDataToEndOfFile()
        let response = AgyHookMapper.stdoutResponse(for: stdinData)
        if let event = AgyHookMapper.mapHookPayload(stdinData, sessionID: sessionID) {
            sendAgentEvent(event, command: command, environment: environment)
        }
        print(response)
        return 0

    case .hookCodex(let sessionID, _):
        let stdinData = FileHandle.standardInput.readDataToEndOfFile()
        if let event = CodexHookMapper.mapHookPayload(stdinData, sessionID: sessionID) {
            sendAgentEvent(event, command: command, environment: environment)
        }
        return 0

    case .installHooksClaude(let uninstall):
        do {
            if uninstall {
                try ClaudeHooksInstaller.uninstall()
                print("Removed Hammertime hooks from \(ClaudeHooksInstaller.defaultSettingsURL.path)")
            } else {
                let exePath = resolvedExecutablePath()
                try ClaudeHooksInstaller.install(hammerExecutablePath: exePath)
                print("Installed Hammertime hooks in \(ClaudeHooksInstaller.defaultSettingsURL.path)")
            }
            return 0
        } catch {
            fputs("hammer: \(error.localizedDescription)\n", stderr)
            return 1
        }

    case .installHooksAgy(let uninstall):
        do {
            if uninstall {
                try AgyHooksInstaller.uninstall()
                print("Removed Hammertime hooks from \(AgyHooksInstaller.defaultHooksURL.path)")
            } else {
                let exePath = resolvedExecutablePath()
                try AgyHooksInstaller.install(hammerExecutablePath: exePath)
                print("Installed Hammertime hooks in \(AgyHooksInstaller.defaultHooksURL.path)")
            }
            return 0
        } catch {
            fputs("hammer: \(error.localizedDescription)\n", stderr)
            return 1
        }

    case .installHooksCodex(let uninstall):
        do {
            let hooksURL = CodexHooksInstaller.hooksURL(environment: environment)
            if uninstall {
                try CodexHooksInstaller.uninstall(hooksURL: hooksURL)
                print("Removed Hammertime hooks from \(hooksURL.path)")
            } else {
                let exePath = resolvedExecutablePath()
                try CodexHooksInstaller.install(hooksURL: hooksURL, hammerExecutablePath: exePath)
                print("Installed Hammertime hooks in \(hooksURL.path)")
            }
            return 0
        } catch {
            fputs("hammer: \(error.localizedDescription)\n", stderr)
            return 1
        }

    case .open(let path, let line, let column, let sessionID):
        guard let socketPath = HammertimeCLIParser.resolveSocketPath(for: command, environment: environment) else {
            fputs("hammer: Hammertime control socket is not available\n", stderr)
            return 1
        }
        do {
            let response = try ControlSocketClient.send(
                .open(path: path, line: line, column: column, sessionID: sessionID),
                socketPath: socketPath,
                timeoutSeconds: 1.0,
                expectedOwner: try PersistentControlContext.resolve(environment: environment, sessionID: command.sessionID)?.route.owner.process
            )
            if !response.ok {
                fputs("hammer: \(response.error ?? "request failed")\n", stderr)
                return 1
            }
            return 0
        } catch {
            fputs("hammer: \(error.localizedDescription)\n", stderr)
            return 1
        }

    case .openStage(let target, let tab, let sessionID):
        guard let socketPath = HammertimeCLIParser.resolveSocketPath(for: command, environment: environment) else {
            fputs("hammer: Hammertime control socket is not available\n", stderr)
            return 1
        }
        do {
            let response = try ControlSocketClient.send(
                .openStage(target: target, tab: tab, sessionID: sessionID),
                socketPath: socketPath,
                timeoutSeconds: 1.0,
                expectedOwner: try PersistentControlContext.resolve(environment: environment, sessionID: command.sessionID)?.route.owner.process
            )
            if !response.ok {
                fputs("hammer: \(response.error ?? "request failed")\n", stderr)
                return 1
            }
            return 0
        } catch {
            fputs("hammer: \(error.localizedDescription)\n", stderr)
            return 1
        }

    case .diff(let path, let sessionID):
        guard let socketPath = HammertimeCLIParser.resolveSocketPath(for: command, environment: environment) else {
            fputs("hammer: Hammertime control socket is not available\n", stderr)
            return 1
        }
        do {
            let response = try ControlSocketClient.send(
                .diff(path: path, sessionID: sessionID),
                socketPath: socketPath,
                timeoutSeconds: 1.0,
                expectedOwner: try PersistentControlContext.resolve(environment: environment, sessionID: command.sessionID)?.route.owner.process
            )
            if !response.ok {
                fputs("hammer: \(response.error ?? "request failed")\n", stderr)
                return 1
            }
            return 0
        } catch {
            fputs("hammer: \(error.localizedDescription)\n", stderr)
            return 1
        }

    case .notify(let sessionID, let title, let body):
        guard let socketPath = HammertimeCLIParser.resolveSocketPath(for: command, environment: environment) else {
            fputs("hammer: Hammertime control socket is not available\n", stderr)
            return 1
        }
        do {
            let response = try ControlSocketClient.send(
                .notify(sessionID: sessionID, title: title, body: body),
                socketPath: socketPath,
                timeoutSeconds: 1.0,
                expectedOwner: try PersistentControlContext.resolve(environment: environment, sessionID: command.sessionID)?.route.owner.process
            )
            if !response.ok {
                fputs("hammer: \(response.error ?? "request failed")\n", stderr)
                return 1
            }
            return 0
        } catch {
            fputs("hammer: \(error.localizedDescription)\n", stderr)
            return 1
        }
    }
}

private func updateStore(_ path: String?) -> UpdateCheckpointStore {
    let base = path.map { URL(fileURLWithPath: $0) } ?? FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Hammertime")
    return UpdateCheckpointStore(baseDirectory: base)
}

private func updateApplication(bundlePath: String, targetPath: String, storePath: String?) async -> Int32 {
    let store = updateStore(storePath)
    let registry = LiveInstanceSessionRegistry(baseDirectory: store.directory.deletingLastPathComponent())
    var preparedID: UUID?
    do {
        let transaction = try await AppBundleUpdateService.prepare(bundle: URL(fileURLWithPath: bundlePath),
            target: URL(fileURLWithPath: targetPath), store: store, registry: registry)
        preparedID = transaction.id
        print("Update transaction: \(transaction.id.uuidString)")
        if let source = transaction.sourceProcess {
            guard let manifest = registry.readPeerManifests(pruneStale: false).first(where: { $0.processIdentity == source }),
                  let socket = manifest.updateSocketPath else { throw PersistentTerminalError.ownershipChanged }
            let response = try ControlSocketClient.send(.prepareUpdate(transactionID: transaction.id), socketPath: socket,
                                                       timeoutSeconds: 30, expectedOwner: source)
            guard response.ok else { throw PersistentTerminalError.unavailable(response.error ?? "Обновление отложено.") }
            let deadline = ContinuousClock.now + .seconds(95)
            while ContinuousClock.now < deadline {
                let current = try store.transaction(transaction.id)
                if current.stage == .committed { print("Installed \(current.targetBuild): \(current.targetPath)"); return 0 }
                if [.cancelled, .recoveryNeeded].contains(current.stage) {
                    throw PersistentTerminalError.unavailable(current.lastError ?? "Обновление не завершено. Снимок и предыдущая сборка сохранены.")
                }
                try await Task.sleep(for: .milliseconds(300))
            }
            throw PersistentTerminalError.unavailable("Нет подтверждения готовности. Проверьте журнал транзакции; процессы не завершались принудительно.")
        }
        try await AppBundleInstaller.install(transactionID: transaction.id, store: store)
        print("Installed \(transaction.targetBuild): \(transaction.targetPath)")
        return 0
    } catch {
        if let preparedID {
            _ = try? store.updateTransaction(preparedID) {
                if $0.stage == .verified { $0.lastError = error.localizedDescription; try $0.advance(to: .cancelled) }
            }
        }
        fputs("hammer update: \(error.localizedDescription)\n", stderr)
        return 1
    }
}

private func sendAgentEvent(_ event: ControlAgentEvent, command: HammertimeCLICommand, environment: [String: String]) {
    do {
        if command.explicitSocketPath == nil,
           let context = try PersistentControlContext.resolve(environment: environment, sessionID: event.sessionID) {
            let route = context.route
            let saved = try context.store.enqueueControlEvent(event, routeID: route.id, namespaceID: route.reference.namespaceID)
            if !saved { fputs("hammer: event journal is incomplete\n", stderr) }
            if let socketPath = route.activeSocketPath {
                _ = try? ControlSocketClient.send(.routeEvents(routeID: route.id, namespaceID: route.reference.namespaceID),
                    socketPath: socketPath, expectedOwner: route.owner.process)
            }
            return
        }
        guard let socketPath = HammertimeCLIParser.resolveSocketPath(for: command, environment: environment) else { return }
        _ = try ControlSocketClient.send(.event(event), socketPath: socketPath)
    } catch {
        if environment["HAMMERTIME_ROUTE_ID"] != nil || isatty(STDERR_FILENO) != 0 {
            fputs("hammer event: \(error.localizedDescription)\n", stderr)
        }
    }
}

private func attachTerminal(_ request: PersistentTerminalAttachRequest) async -> Int32 {
    let base = URL(fileURLWithPath: request.storePath, isDirectory: true)
    let store = PersistentTerminalStore(baseDirectory: base)
    var claimed: (PersistentTerminalReference, TerminalProcessIdentity)?
    do {
        let runtime = try await PersistentTerminalRuntimeStore(baseDirectory: base).runtime(id: request.runtimeID)
        guard URL(fileURLWithPath: resolvedExecutablePath()).resolvingSymlinksInPath().path
                == runtime.helperURL.resolvingSymlinksInPath().path,
              let client = TerminalProcessIdentity.read(pid: getpid()) else { throw PersistentTerminalError.ownershipChanged }
        let reference = PersistentTerminalReference(namespaceID: try store.namespaceID(), runtimeID: request.runtimeID,
                                                   leafID: request.leafID, generationID: request.generationID)
        let attachment = try await PersistentTerminalService(store: store, runtime: runtime)
            .clientAttachment(reference, instanceID: request.ownerID, revision: request.revision, client: client)
        claimed = (reference, client)
        let argv = ([attachment.executableURL.path] + attachment.arguments).map { strdup($0) } + [nil]
        let envp = attachment.environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { for pointer in argv + envp { free(pointer) } }
        argv.withUnsafeBufferPointer { arguments in
            envp.withUnsafeBufferPointer { environment in
                _ = execve(attachment.executableURL.path, arguments.baseAddress!, environment.baseAddress!)
            }
        }
        throw PersistentTerminalError.io("Не удалось запустить клиент runtime: \(String(cString: strerror(errno))).")
    } catch {
        if let (reference, client) = claimed { try? store.releaseFailedClient(reference, client: client) }
        fputs("hammer terminal-attach: \(error.localizedDescription)\n", stderr)
        return 1
    }
}

exit(await run())
