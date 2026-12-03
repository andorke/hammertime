import Darwin
import Foundation

public struct LiveCLIProcessRecord: Sendable, Equatable {
    public let persistentReference: PersistentTerminalReference?
    public let pid: Int32
    public let ppid: Int32
    public let uid: uid_t
    public let tty: String?
    public let executablePath: String
    public let arguments: [String]
    public let workingDirectory: URL
    public let parentAppName: String?
    public let parentAppPID: Int32?
    public let agentKind: RadarAgentKind
    public let extractedSessionID: String?
    public let isRunningActively: Bool
    public let startedAt: Date?

    public init(
        pid: Int32,
        ppid: Int32,
        uid: uid_t,
        tty: String?,
        executablePath: String,
        arguments: [String],
        workingDirectory: URL,
        parentAppName: String?,
        parentAppPID: Int32?,
        agentKind: RadarAgentKind,
        extractedSessionID: String?,
        isRunningActively: Bool,
        startedAt: Date?,
        persistentReference: PersistentTerminalReference? = nil
    ) {
        self.pid = pid
        self.ppid = ppid
        self.uid = uid
        self.tty = tty
        self.executablePath = executablePath
        self.arguments = arguments
        self.workingDirectory = workingDirectory.standardizedFileURL
        self.parentAppName = parentAppName
        self.parentAppPID = parentAppPID
        self.agentKind = agentKind
        self.extractedSessionID = extractedSessionID
        self.isRunningActively = isRunningActively
        self.startedAt = startedAt
        self.persistentReference = persistentReference
    }

    public var commandLineSummary: String {
        if arguments.isEmpty {
            return URL(fileURLWithPath: executablePath).lastPathComponent
        }
        let first = URL(fileURLWithPath: arguments[0]).lastPathComponent
        if arguments.count == 1 { return first }
        let rest = arguments.dropFirst().prefix(4).joined(separator: " ")
        return "\(first) \(rest)"
    }
}

public enum MacOSProcessScanner {
    /// Scans all current-UID processes using native Darwin `libproc` + `sysctl` (`KERN_PROCARGS2`),
    /// excludes descendants of `excludedAncestorPID` (normally Hammertime's own PID), and returns
    /// live CLI agents and interesting foreground dev commands with valid working directories.
    public static func scanLiveCLIProcesses(
        excludedAncestorPID: Int32 = getpid(),
        currentUID: uid_t = geteuid(),
        persistentRecords: [PersistentTerminalRecord] = []
    ) -> [LiveCLIProcessRecord] {
        scanCLIProcesses(
            ancestorPID: excludedAncestorPID,
            includeDescendantsOnly: false,
            currentUID: currentUID,
            persistentRecords: persistentRecords
        )
    }

    /// Scans CLI agent processes running INSIDE Hammertime's own PTYs (descendants of `ancestorPID`)
    /// so open terminal tabs can capture live `agentKind` and `extractedSessionID` for session restore.
    public static func scanOwnDescendantCLIProcesses(
        ancestorPID: Int32 = getpid(),
        currentUID: uid_t = geteuid()
    ) -> [LiveCLIProcessRecord] {
        scanCLIProcesses(
            ancestorPID: ancestorPID,
            includeDescendantsOnly: true,
            currentUID: currentUID
        )
    }

    private static func scanCLIProcesses(
        ancestorPID: Int32,
        includeDescendantsOnly: Bool,
        currentUID: uid_t,
        persistentRecords: [PersistentTerminalRecord] = []
    ) -> [LiveCLIProcessRecord] {
        let allPIDs = listAllPIDs()
        guard !allPIDs.isEmpty else { return [] }

        var bsdByPID: [Int32: proc_bsdinfo] = [:]
        bsdByPID.reserveCapacity(allPIDs.count)
        for pid in allPIDs where pid > 0 {
            if let info = readBSDInfo(pid: pid) {
                bsdByPID[pid] = info
            }
        }

        // Check the full identity against this process snapshot before following
        // ancestry: a recycled shell PID must never claim an unrelated agent.
        var persistentByPID: [Int32: PersistentTerminalReference] = [:]
        for record in persistentRecords {
            guard let shell = record.shell, let info = bsdByPID[shell.pid],
                  info.pbi_uid == shell.uid, info.pbi_status != SZOMB,
                  info.pbi_start_tvsec == shell.startSeconds,
                  info.pbi_start_tvusec == shell.startMicroseconds else { continue }
            persistentByPID[shell.pid] = record.reference
        }
        func persistentReference(for pid: Int32) -> PersistentTerminalReference? {
            var cursor = pid
            for _ in 0..<64 {
                if let reference = persistentByPID[cursor] { return reference }
                guard let info = bsdByPID[cursor], info.pbi_uid == currentUID else { return nil }
                let parent = Int32(info.pbi_ppid)
                guard parent > 1, parent != cursor else { return nil }
                cursor = parent
            }
            return nil
        }

        // Cache ancestor check to filter Hammertime's own child PTYs.
        var isDescendantOfAncestorCache: [Int32: Bool] = [ancestorPID: true]
        func isDescendantOfAncestor(_ pid: Int32) -> Bool {
            if let cached = isDescendantOfAncestorCache[pid] { return cached }
            var chain: [Int32] = []
            var cursor = pid
            var depth = 0
            var matched = false
            while cursor > 1 && depth < 32 {
                if let cached = isDescendantOfAncestorCache[cursor] {
                    matched = cached
                    break
                }
                chain.append(cursor)
                guard let info = bsdByPID[cursor] else { break }
                let parent = Int32(info.pbi_ppid)
                if parent == cursor { break }
                cursor = parent
                depth += 1
            }
            for item in chain {
                isDescendantOfAncestorCache[item] = matched
            }
            return matched
        }

        var exeCache: [Int32: String] = [:]
        func executablePath(for pid: Int32) -> String {
            if let cached = exeCache[pid] { return cached }
            let path = readExecutablePath(pid: pid) ?? ""
            exeCache[pid] = path
            return path
        }

        var results: [LiveCLIProcessRecord] = []

        for (pid, info) in bsdByPID {
            guard info.pbi_uid == currentUID else { continue }
            guard pid != ancestorPID else { continue }
            let isDescendant = isDescendantOfAncestor(pid)
            if includeDescendantsOnly {
                guard isDescendant else { continue }
            } else {
                guard !isDescendant else { continue }
            }

            let ttyDev = info.e_tdev
            let hasTTY = (ttyDev != 0 && ttyDev != UInt32(bitPattern: -1))
            let exe = executablePath(for: pid)
            guard !exe.isEmpty else { continue }
            let baseName = URL(fileURLWithPath: exe).lastPathComponent.lowercased()

            // Quick reject for clearly unrelated system/GUI/helper processes before reading args/cwd.
            if shouldIgnoreExecutableQuickly(baseName: baseName, executablePath: exe, hasTTY: hasTTY) {
                continue
            }

            let args = readProcessArguments(pid: pid) ?? [exe]
            guard let classification = classifyProcess(
                executablePath: exe,
                arguments: args,
                hasTTY: hasTTY
            ) else {
                continue
            }

            guard let cwd = readWorkingDirectory(pid: pid) else { continue }
            let ttyName = hasTTY ? formatTTYName(dev: ttyDev) : nil
            let parentApp = resolveParentApp(startingAt: Int32(info.pbi_ppid), bsdByPID: bsdByPID, exeLookup: executablePath)
            let startedAt: Date? = info.pbi_start_tvsec > 0
                ? Date(timeIntervalSince1970: TimeInterval(info.pbi_start_tvsec))
                : nil

            // Process is considered actively working if runnable (SRUN = 2) or non-agent dev command.
            let isRunningActively = (info.pbi_status == 2) || (classification.agentKind == .genericCLI)

            results.append(
                LiveCLIProcessRecord(
                    pid: pid,
                    ppid: Int32(info.pbi_ppid),
                    uid: info.pbi_uid,
                    tty: ttyName,
                    executablePath: exe,
                    arguments: args,
                    workingDirectory: cwd,
                    parentAppName: parentApp?.name,
                    parentAppPID: parentApp?.pid,
                    agentKind: classification.agentKind,
                    extractedSessionID: classification.sessionID,
                    isRunningActively: isRunningActively,
                    startedAt: startedAt,
                    persistentReference: persistentReference(for: pid)
                )
            )
        }

        return results
    }

    /// Safely terminates an external CLI agent process after verifying UID and executable match.
    /// Never signals non-agent or parent GUI processes.
    @discardableResult
    public static func terminateExternalAgentProcess(
        pid: Int32,
        expectedKind: RadarAgentKind,
        currentUID: uid_t = geteuid()
    ) -> Bool {
        guard expectedKind.supportsResume, pid > 1, pid != getpid() else { return false }
        guard let info = readBSDInfo(pid: pid), info.pbi_uid == currentUID else { return false }
        // A missing/corrupt registry must not turn a retained Hammertime shell
        // into an external takeover target. Never signal its descendants.
        var ancestor = Int32(info.pbi_ppid)
        for _ in 0..<64 {
            guard ancestor > 1, let parent = readBSDInfo(pid: ancestor) else { break }
            if let path = readExecutablePath(pid: ancestor), path.contains("/runtime/tmux-"), path.hasSuffix("/bin/tmux") {
                return false
            }
            let next = Int32(parent.pbi_ppid)
            guard next != ancestor else { return false }
            ancestor = next
        }
        guard let exe = readExecutablePath(pid: pid) else { return false }
        let args = readProcessArguments(pid: pid) ?? [exe]
        let hasTTY = (info.e_tdev != 0 && info.e_tdev != UInt32(bitPattern: -1))
        guard let classified = classifyProcess(executablePath: exe, arguments: args, hasTTY: hasTTY),
              classified.agentKind == expectedKind else {
            return false
        }
        return Darwin.kill(pid, SIGTERM) == 0
    }

    public static func isProcessAlive(pid: Int32) -> Bool {
        guard pid > 1 else { return false }
        return readBSDInfo(pid: pid) != nil
    }

    // MARK: - Classification & Argument Parsing (Testable Pure Logic)

    public struct ProcessClassification: Sendable, Equatable {
        public let agentKind: RadarAgentKind
        public let sessionID: String?

        public init(agentKind: RadarAgentKind, sessionID: String?) {
            self.agentKind = agentKind
            self.sessionID = sessionID
        }
    }

    public static func classifyProcess(
        executablePath: String,
        arguments: [String],
        hasTTY: Bool
    ) -> ProcessClassification? {
        let exeBase = URL(fileURLWithPath: executablePath).lastPathComponent.lowercased()
        let joinedLower = arguments.joined(separator: " ").lowercased()

        // Skip MCP servers, background daemons, native hosts, and helper scripts.
        if joinedLower.contains("app-server")
            || joinedLower.contains("remote-control")
            || joinedLower.contains("--chrome-native-host")
            || joinedLower.contains("codex-code-mode-host")
            || joinedLower.contains("mcp-proxy")
            || joinedLower.contains(" mcp")
            || joinedLower.contains("mcp-server")
            || joinedLower.contains("_codex_statusline")
            || joinedLower.contains("proxy-failover")
        {
            return nil
        }

        // 1. Codex CLI
        if exeBase == "codex" || arguments.first?.lowercased().hasSuffix("/codex") == true {
            guard hasTTY else { return nil }
            return ProcessClassification(
                agentKind: .codex,
                sessionID: extractCodexSessionID(from: arguments)
            )
        }

        // 2. Antigravity CLI (agy)
        if exeBase == "agy" || arguments.first?.lowercased().hasSuffix("/agy") == true {
            guard hasTTY else { return nil }
            return ProcessClassification(
                agentKind: .agy,
                sessionID: extractFlagValue(from: arguments, flags: ["--conversation", "-r"])
            )
        }

        // 3. Claude Code
        if exeBase == "claude" || arguments.first?.lowercased().hasSuffix("/claude") == true {
            guard hasTTY else { return nil }
            return ProcessClassification(
                agentKind: .claude,
                sessionID: extractFlagValue(from: arguments, flags: ["--resume", "-r", "--session-id"])
            )
        }

        // 4. OpenCode
        if exeBase == "opencode" || arguments.first?.lowercased().hasSuffix("/opencode") == true {
            guard hasTTY else { return nil }
            return ProcessClassification(
                agentKind: .opencode,
                sessionID: extractFlagValue(from: arguments, flags: ["-s", "--session"])
            )
        }

        // 5. Notable interactive dev processes (dev servers, builds, tests)
        if isNotableDevCommand(executableBase: exeBase, arguments: arguments, hasTTY: hasTTY) {
            return ProcessClassification(agentKind: .genericCLI, sessionID: nil)
        }

        return nil
    }

    static func extractCodexSessionID(from arguments: [String]) -> String? {
        for (index, arg) in arguments.enumerated() {
            if arg == "resume", index + 1 < arguments.count {
                let candidate = arguments[index + 1]
                if !candidate.hasPrefix("-"), SessionRadarResumeCommandBuilder.isValidSessionID(candidate) {
                    return candidate
                }
            }
        }
        return extractFlagValue(from: arguments, flags: ["--session", "--session-id"])
    }

    static func extractFlagValue(from arguments: [String], flags: [String]) -> String? {
        for (index, arg) in arguments.enumerated() {
            for flag in flags {
                if arg == flag, index + 1 < arguments.count {
                    let candidate = arguments[index + 1]
                    if !candidate.hasPrefix("-"), SessionRadarResumeCommandBuilder.isValidSessionID(candidate) {
                        return candidate
                    }
                } else if arg.hasPrefix("\(flag)=") {
                    let candidate = String(arg.dropFirst(flag.count + 1))
                    if SessionRadarResumeCommandBuilder.isValidSessionID(candidate) {
                        return candidate
                    }
                }
            }
        }
        return nil
    }

    private static func isNotableDevCommand(executableBase: String, arguments: [String], hasTTY: Bool) -> Bool {
        let joined = arguments.joined(separator: " ").lowercased()
        // Dev servers can run with or without a TTY
        if executableBase == "node" || executableBase == "bun" || executableBase == "deno" {
            if joined.contains("next dev")
                || joined.contains("vite")
                || joined.contains("webpack")
                || joined.contains("nuxt")
                || joined.contains("astro dev")
            {
                // Ignore Next.js internal build worker child scripts
                if joined.contains("/.next/dev/build/") { return false }
                return true
            }
            return false
        }
        guard hasTTY else { return false }
        switch executableBase {
        case "swift", "xcodebuild", "cargo", "go", "gradle", "mvn", "pytest", "uvicorn", "flask", "rails":
            return true
        case "java":
            return joined.contains("gradle") || joined.contains("sbt") || joined.contains("spring")
        default:
            return false
        }
    }

    private static func shouldIgnoreExecutableQuickly(baseName: String, executablePath: String, hasTTY: Bool) -> Bool {
        if executablePath.hasPrefix("/System/") || executablePath.hasPrefix("/usr/libexec/") {
            return true
        }
        if baseName == "zsh" || baseName == "bash" || baseName == "sh" || baseName == "fish" || baseName == "login" {
            return true
        }
        if !hasTTY && baseName != "node" && baseName != "bun" && baseName != "deno" {
            return true
        }
        return false
    }

    // MARK: - Darwin / libproc Low-Level Helpers

    private static func listAllPIDs() -> [Int32] {
        let byteCount = proc_listallpids(nil, 0)
        guard byteCount > 0 else { return [] }
        let capacity = Int(byteCount) / MemoryLayout<pid_t>.stride + 64
        var pids = Array<pid_t>(repeating: 0, count: capacity)
        let actualBytes = pids.withUnsafeMutableBufferPointer { buf -> Int32 in
            proc_listallpids(buf.baseAddress, Int32(buf.count * MemoryLayout<pid_t>.stride))
        }
        guard actualBytes > 0 else { return [] }
        let count = min(pids.count, Int(actualBytes) / MemoryLayout<pid_t>.stride)
        return Array(pids.prefix(count))
    }

    private static func readBSDInfo(pid: Int32) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        let returned = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size)
        guard returned == size else { return nil }
        return info
    }

    private static func readExecutablePath(pid: Int32) -> String? {
        var buffer = Array<CChar>(repeating: 0, count: Int(MAXPATHLEN) * 4)
        let len = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard len > 0 else { return nil }
        let bytes = buffer.prefix(Int(len)).map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func readWorkingDirectory(pid: Int32) -> URL? {
        var vnodeInfo = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.stride)
        let returned = proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &vnodeInfo, size)
        guard returned == size else { return nil }
        let path: String = withUnsafePointer(to: &vnodeInfo.pvi_cdir.vip_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { cStr in
                String(cString: cStr)
            }
        }
        guard !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path).standardizedFileURL
    }

    private static func readProcessArguments(pid: Int32) -> [String]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size: Int = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else {
            return nil
        }
        let cappedSize = min(size, 64 * 1024)
        var buffer = Array<UInt8>(repeating: 0, count: cappedSize)
        var actualSize = cappedSize
        guard sysctl(&mib, 3, &buffer, &actualSize, nil, 0) == 0,
              actualSize >= MemoryLayout<Int32>.size else {
            return nil
        }

        let argc: Int32 = buffer.withUnsafeBytes { raw in
            raw.load(as: Int32.self)
        }
        guard argc > 0, argc < 512 else { return nil }

        var idx = MemoryLayout<Int32>.size
        // Skip exec_path C string
        while idx < actualSize && buffer[idx] != 0 { idx += 1 }
        // Skip trailing NUL padding after exec_path
        while idx < actualSize && buffer[idx] == 0 { idx += 1 }

        var args: [String] = []
        args.reserveCapacity(Int(argc))
        while idx < actualSize && args.count < Int(argc) {
            let start = idx
            while idx < actualSize && buffer[idx] != 0 { idx += 1 }
            let slice = buffer[start..<idx]
            args.append(String(decoding: slice, as: UTF8.self))
            idx += 1
        }
        return args.isEmpty ? nil : args
    }

    private static func formatTTYName(dev: UInt32) -> String? {
        let minor = dev & 0x00FF_FFFF
        // macOS ptys typically map minor index to ttysNNN
        return String(format: "ttys%03d", Int(minor))
    }

    private static func resolveParentApp(
        startingAt startPID: Int32,
        bsdByPID: [Int32: proc_bsdinfo],
        exeLookup: (Int32) -> String
    ) -> (name: String, pid: Int32)? {
        var cursor = startPID
        var depth = 0
        while cursor > 1 && depth < 16 {
            let exe = exeLookup(cursor)
            if let appName = extractAppBundleName(fromExecutablePath: exe) {
                return (appName, cursor)
            }
            guard let info = bsdByPID[cursor] else { break }
            let next = Int32(info.pbi_ppid)
            if next == cursor { break }
            cursor = next
            depth += 1
        }
        return nil
    }

    public static func extractAppBundleName(fromExecutablePath path: String) -> String? {
        guard let range = path.range(of: ".app/") else { return nil }
        let prefix = String(path[..<range.lowerBound])
        let name = URL(fileURLWithPath: prefix).lastPathComponent
        return name.isEmpty ? nil : name
    }
}
