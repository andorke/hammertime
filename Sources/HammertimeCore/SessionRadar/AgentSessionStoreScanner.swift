import Foundation
import SQLite3

public struct StoredAgentSessionRecord: Sendable, Equatable {
    public let agentKind: RadarAgentKind
    public let sessionID: String
    public let workingDirectory: URL
    public let additionalWorkingDirectories: [URL]
    public let title: String
    public let preview: String?
    public let branchName: String?
    public let status: RadarSessionStatus
    public let lastModifiedAt: Date
    public let storeName: String

    public init(
        agentKind: RadarAgentKind,
        sessionID: String,
        workingDirectory: URL,
        additionalWorkingDirectories: [URL] = [],
        title: String,
        preview: String? = nil,
        branchName: String? = nil,
        status: RadarSessionStatus,
        lastModifiedAt: Date,
        storeName: String
    ) {
        self.agentKind = agentKind
        self.sessionID = sessionID
        self.workingDirectory = workingDirectory.standardizedFileURL
        self.additionalWorkingDirectories = additionalWorkingDirectories.map(\.standardizedFileURL)
        self.title = title
        self.preview = preview
        self.branchName = branchName
        self.status = status
        self.lastModifiedAt = lastModifiedAt
        self.storeName = storeName
    }
}

public struct AgentSessionStoreLocations: Sendable {
    public let agyDatabaseURL: URL
    public let agyBrainDirectory: URL
    public let codexSessionsDirectory: URL
    public let claudeProjectsDirectory: URL

    public init(
        agyDatabaseURL: URL,
        agyBrainDirectory: URL? = nil,
        codexSessionsDirectory: URL,
        claudeProjectsDirectory: URL
    ) {
        self.agyDatabaseURL = agyDatabaseURL
        self.agyBrainDirectory = agyBrainDirectory
            ?? agyDatabaseURL.deletingLastPathComponent().appendingPathComponent("brain", isDirectory: true)
        self.codexSessionsDirectory = codexSessionsDirectory
        self.claudeProjectsDirectory = claudeProjectsDirectory
    }

    public static var `default`: AgentSessionStoreLocations {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return AgentSessionStoreLocations(
            agyDatabaseURL: home.appendingPathComponent(".gemini/antigravity-cli/conversation_summaries.db"),
            agyBrainDirectory: home.appendingPathComponent(".gemini/antigravity-cli/brain", isDirectory: true),
            codexSessionsDirectory: home.appendingPathComponent(".codex/sessions"),
            claudeProjectsDirectory: home.appendingPathComponent(".claude/projects")
        )
    }
}

private struct AgyTranscriptPrompts: Sendable, Equatable {
    let latestMeaningful: String?
    let previousMeaningful: String?
    let firstMeaningful: String?
    let latestAny: String?
}

private final class ScannerFileCache: @unchecked Sendable {
    private struct RecordEntry {
        let mtime: Date
        let fileSize: UInt64
        let record: StoredAgentSessionRecord?
    }

    private struct PromptEntry {
        let mtime: Date
        let fileSize: UInt64
        let prompts: AgyTranscriptPrompts?
    }

    private let lock = NSLock()
    private var recordsByPath: [String: RecordEntry] = [:]
    private var promptsByPath: [String: PromptEntry] = [:]
    private let maxEntries = 600

    func cachedRecord(for path: String, mtime: Date, fileSize: UInt64) -> StoredAgentSessionRecord?? {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = recordsByPath[path],
              entry.mtime == mtime,
              entry.fileSize == fileSize else {
            return nil
        }
        return .some(entry.record)
    }

    func storeRecord(_ record: StoredAgentSessionRecord?, for path: String, mtime: Date, fileSize: UInt64) {
        lock.lock()
        defer { lock.unlock() }
        if recordsByPath.count >= maxEntries {
            recordsByPath.removeAll(keepingCapacity: true)
        }
        recordsByPath[path] = RecordEntry(mtime: mtime, fileSize: fileSize, record: record)
    }

    func cachedPrompts(for path: String, mtime: Date, fileSize: UInt64) -> AgyTranscriptPrompts?? {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = promptsByPath[path],
              entry.mtime == mtime,
              entry.fileSize == fileSize else {
            return nil
        }
        return .some(entry.prompts)
    }

    func storePrompts(_ prompts: AgyTranscriptPrompts?, for path: String, mtime: Date, fileSize: UInt64) {
        lock.lock()
        defer { lock.unlock() }
        if promptsByPath.count >= maxEntries {
            promptsByPath.removeAll(keepingCapacity: true)
        }
        promptsByPath[path] = PromptEntry(mtime: mtime, fileSize: fileSize, prompts: prompts)
    }
}

public enum AgentSessionStoreScanner {
    /// Default lookback window for recent local agent sessions (7 days).
    public static let defaultMaxAge: TimeInterval = 7 * 24 * 60 * 60
    /// Default per-store scan budget (prevents starvation across active multi-repo setups).
    public static let defaultPerStoreLimit: Int = 200
    /// Maximum combined `.db + -wal` size eligible for isolated temporary WAL snapshot replay.
    static let maxWALSnapshotBytes: UInt64 = 16 * 1024 * 1024

    private static let fileCache = ScannerFileCache()

    /// Scans read-only local stores for `agy`, `codex`, and `claude` within `maxAge` (default 7 days).
    public static func scanRecentSessions(
        locations: AgentSessionStoreLocations = .default,
        workspaceRoots: [URL] = [],
        now: Date = Date(),
        maxAge: TimeInterval = AgentSessionStoreScanner.defaultMaxAge,
        perStoreLimit: Int = AgentSessionStoreScanner.defaultPerStoreLimit
    ) -> [StoredAgentSessionRecord] {
        var records: [StoredAgentSessionRecord] = []
        records.append(contentsOf: scanAgyDatabase(
            at: locations.agyDatabaseURL,
            brainDirectory: locations.agyBrainDirectory,
            now: now,
            maxAge: maxAge,
            limit: perStoreLimit
        ))
        records.append(contentsOf: scanCodexSessions(
            in: locations.codexSessionsDirectory,
            now: now,
            maxAge: maxAge,
            limit: perStoreLimit
        ))
        records.append(contentsOf: scanClaudeProjects(
            in: locations.claudeProjectsDirectory,
            workspaceRoots: workspaceRoots,
            now: now,
            maxAge: maxAge,
            limit: perStoreLimit
        ))
        return records
    }

    // MARK: - Antigravity (SQLite Read-Only -> WAL Temp Snapshot -> Immutable Fallback)

    public static func scanAgyDatabase(
        at dbURL: URL,
        brainDirectory: URL? = nil,
        now: Date = Date(),
        maxAge: TimeInterval = AgentSessionStoreScanner.defaultMaxAge,
        limit: Int = AgentSessionStoreScanner.defaultPerStoreLimit
    ) -> [StoredAgentSessionRecord] {
        guard FileManager.default.fileExists(atPath: dbURL.path) else { return [] }
        let resolvedBrainDir = brainDirectory
            ?? dbURL.deletingLastPathComponent().appendingPathComponent("brain", isDirectory: true)

        // 1. Standard read-only open (reads live WAL frames when -shm is present).
        if let rows = openAndQueryAgyDatabase(
            target: dbURL.path,
            flags: SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX,
            brainDirectory: resolvedBrainDir,
            now: now,
            maxAge: maxAge,
            limit: limit
        ) {
            return rows
        }

        // 2. If standard read-only failed (e.g. SQLITE_CANTOPEN on WAL DB without -shm) AND
        // a non-empty -wal file exists within a safe size cap, replay WAL in an isolated temp snapshot
        // so uncheckpointed recent sessions are never missed without touching ~/.gemini/...
        if let rows = scanAgyDatabaseViaWALSnapshot(
            dbURL: dbURL,
            brainDirectory: resolvedBrainDir,
            now: now,
            maxAge: maxAge,
            limit: limit
        ) {
            return rows
        }

        // 3. Final fallback: URI read-only immutable mode.
        let uri = "file:\(sqlitePercentEncodedFilePath(dbURL.path))?mode=ro&immutable=1"
        return openAndQueryAgyDatabase(
            target: uri,
            flags: SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX,
            brainDirectory: resolvedBrainDir,
            now: now,
            maxAge: maxAge,
            limit: limit
        ) ?? []
    }

    private static func scanAgyDatabaseViaWALSnapshot(
        dbURL: URL,
        brainDirectory: URL,
        now: Date,
        maxAge: TimeInterval,
        limit: Int
    ) -> [StoredAgentSessionRecord]? {
        let fm = FileManager.default
        let walURL = URL(fileURLWithPath: dbURL.path + "-wal")
        guard fm.fileExists(atPath: walURL.path) else { return nil }
        guard let dbAttrs = try? fm.attributesOfItem(atPath: dbURL.path),
              let walAttrs = try? fm.attributesOfItem(atPath: walURL.path),
              let dbSize = dbAttrs[.size] as? UInt64,
              let walSize = walAttrs[.size] as? UInt64,
              walSize > 0,
              dbSize + walSize <= maxWALSnapshotBytes else {
            return nil
        }

        let tempDir = fm.temporaryDirectory.appendingPathComponent("ht-agy-wal-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        } catch {
            return nil
        }
        defer { try? fm.removeItem(at: tempDir) }

        let snapDB = tempDir.appendingPathComponent(dbURL.lastPathComponent)
        let snapWAL = URL(fileURLWithPath: snapDB.path + "-wal")
        do {
            try fm.copyItem(at: dbURL, to: snapDB)
            try fm.copyItem(at: walURL, to: snapWAL)
        } catch {
            return nil
        }

        return openAndQueryAgyDatabase(
            target: snapDB.path,
            flags: SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOMUTEX,
            brainDirectory: brainDirectory,
            now: now,
            maxAge: maxAge,
            limit: limit
        )
    }

    private static func openAndQueryAgyDatabase(
        target: String,
        flags: Int32,
        brainDirectory: URL,
        now: Date,
        maxAge: TimeInterval,
        limit: Int
    ) -> [StoredAgentSessionRecord]? {
        var db: OpaquePointer?
        let openResult = sqlite3_open_v2(target, &db, flags, nil)
        guard openResult == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            return nil
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 150)

        guard let columns = readTableColumns(db: db, table: "conversation_summaries") else {
            return nil
        }

        let hasNestingDepth = columns.contains("nesting_depth")
        let hasLastUserInputTime = columns.contains("last_user_input_time")
        let userInputExpr = hasLastUserInputTime ? "last_user_input_time" : "''"
        let nestingFilter = hasNestingDepth ? " AND nesting_depth = 0" : ""
        let orderExpr = hasLastUserInputTime
            ? "CASE WHEN last_user_input_time > last_modified_time THEN last_user_input_time ELSE last_modified_time END"
            : "last_modified_time"

        let query = """
            SELECT conversation_id, title, preview, workspace_uris, status, not_fully_idle, last_modified_time, \(userInputExpr)
            FROM conversation_summaries
            WHERE workspace_uris != '' AND killed = 0\(nestingFilter)
            ORDER BY \(orderExpr) DESC
            LIMIT ?;
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return nil
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int(stmt, 1, Int32(max(1, limit)))

        var records: [StoredAgentSessionRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let convID = readSQLiteText(stmt, column: 0)
            guard SessionRadarResumeCommandBuilder.isValidSessionID(convID) else { continue }
            let rawTitle = readSQLiteText(stmt, column: 1).trimmingCharacters(in: .whitespacesAndNewlines)
            let rawPreview = readSQLiteText(stmt, column: 2).trimmingCharacters(in: .whitespacesAndNewlines)
            let urisRaw = readSQLiteText(stmt, column: 3)
            let statusRaw = readSQLiteText(stmt, column: 4)
            let notFullyIdle = sqlite3_column_int(stmt, 5) != 0
            let modifiedRaw = readSQLiteText(stmt, column: 6)
            let userInputRaw = readSQLiteText(stmt, column: 7)

            let parsedURIs = parseWorkspaceURIs(from: urisRaw)
            guard let cwd = parsedURIs.first else { continue }
            let additionalCWDs = Array(parsedURIs.dropFirst())

            let modifiedDate = validActivityDate(from: modifiedRaw)
            let userInputDate = validActivityDate(from: userInputRaw)
            let activityAt: Date
            switch (modifiedDate, userInputDate) {
            case (let m?, let u?):
                activityAt = max(m, u)
            case (let m?, nil):
                activityAt = m
            case (nil, let u?):
                activityAt = u
            case (nil, nil):
                activityAt = now
            }

            if now.timeIntervalSince(activityAt) > maxAge { continue }

            let transcriptPrompts = readAgyTranscriptPrompts(
                conversationID: convID,
                brainDirectory: brainDirectory
            )
            let effectivePreviewCandidate = (rawPreview.isEmpty || rawPreview == rawTitle) ? nil : rawPreview
            let selectedTitle: String
            if let transcriptTitle = SessionTitleFormatter.selectBestTitle(
                candidates: [
                    transcriptPrompts?.latestMeaningful,
                    transcriptPrompts?.previousMeaningful,
                    transcriptPrompts?.firstMeaningful,
                    transcriptPrompts?.latestAny,
                ],
                fallbackTitle: nil,
                maxLength: 48
            ), SessionTitleFormatter.containsCyrillic(transcriptTitle) || rawTitle.isEmpty {
                selectedTitle = transcriptTitle
            } else if !rawTitle.isEmpty && SessionTitleFormatter.containsCyrillic(rawTitle) {
                selectedTitle = rawTitle
            } else if let previewCandidate = effectivePreviewCandidate,
                      SessionTitleFormatter.containsCyrillic(previewCandidate),
                      let formattedPreview = SessionTitleFormatter.format(previewCandidate, maxLength: 48) {
                selectedTitle = formattedPreview
            } else if !rawTitle.isEmpty {
                selectedTitle = rawTitle
            } else {
                selectedTitle = SessionTitleFormatter.selectBestTitle(
                    candidates: [effectivePreviewCandidate, transcriptPrompts?.latestAny],
                    fallbackTitle: "agy · \(cwd.lastPathComponent)",
                    maxLength: 48
                ) ?? "agy · \(cwd.lastPathComponent)"
            }

            let richPreview = SessionTitleFormatter.cleanPromptText(transcriptPrompts?.latestMeaningful)
                ?? SessionTitleFormatter.cleanPromptText(effectivePreviewCandidate)
                ?? SessionTitleFormatter.cleanPromptText(transcriptPrompts?.latestAny)
                ?? (rawPreview.isEmpty ? nil : rawPreview)

            let status = mapAgyStatus(raw: statusRaw, notFullyIdle: notFullyIdle, age: now.timeIntervalSince(activityAt))
            records.append(
                StoredAgentSessionRecord(
                    agentKind: .agy,
                    sessionID: convID,
                    workingDirectory: cwd,
                    additionalWorkingDirectories: additionalCWDs,
                    title: selectedTitle,
                    preview: richPreview.map { truncateSingleLine($0, maxLength: 240) },
                    branchName: nil,
                    status: status,
                    lastModifiedAt: activityAt,
                    storeName: "agy DB"
                )
            )
        }
        return records
    }

    private static func readAgyTranscriptPrompts(
        conversationID: String,
        brainDirectory: URL
    ) -> AgyTranscriptPrompts? {
        let transcriptURL = brainDirectory
            .appendingPathComponent(conversationID, isDirectory: true)
            .appendingPathComponent(".system_generated/logs/transcript.jsonl", isDirectory: false)
        guard let values = try? transcriptURL.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]),
              values.isRegularFile == true,
              let mtime = values.contentModificationDate else {
            return nil
        }
        let fileSize = UInt64(max(0, values.fileSize ?? 0))
        if let cached = fileCache.cachedPrompts(for: transcriptURL.path, mtime: mtime, fileSize: fileSize) {
            return cached
        }

        let head = readHeadText(at: transcriptURL, maxBytes: 16 * 1024) ?? ""
        let tail = fileSize > 16 * 1024
            ? (readTailText(at: transcriptURL, maxBytes: 24 * 1024) ?? "")
            : ""

        let headPrompts = extractAgyUserInputs(from: head)
        let tailPrompts = extractAgyUserInputs(from: tail)

        let firstMeaningful = headPrompts.first(where: { !SessionTitleFormatter.isLowSignalPrompt($0) })
        let tailMeaningful = tailPrompts.filter { !SessionTitleFormatter.isLowSignalPrompt($0) }
        let headMeaningful = headPrompts.filter { !SessionTitleFormatter.isLowSignalPrompt($0) }
        let allMeaningful = headMeaningful + tailMeaningful.filter { candidate in
            headMeaningful.last != candidate
        }

        let latestMeaningful = allMeaningful.last
        let previousMeaningful = allMeaningful.count >= 2 ? allMeaningful[allMeaningful.count - 2] : nil
        let latestAny = tailPrompts.last ?? headPrompts.last

        let parsed: AgyTranscriptPrompts?
        if latestMeaningful == nil && firstMeaningful == nil && latestAny == nil {
            parsed = nil
        } else {
            parsed = AgyTranscriptPrompts(
                latestMeaningful: latestMeaningful,
                previousMeaningful: previousMeaningful,
                firstMeaningful: firstMeaningful,
                latestAny: latestAny
            )
        }
        fileCache.storePrompts(parsed, for: transcriptURL.path, mtime: mtime, fileSize: fileSize)
        return parsed
    }

    private static func extractAgyUserInputs(from text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        var results: [String] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            guard line.contains("USER_INPUT"),
                  let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let type = obj["type"] as? String,
                  type == "USER_INPUT",
                  let content = obj["content"] as? String,
                  let cleaned = SessionTitleFormatter.cleanPromptText(content) else {
                continue
            }
            results.append(cleaned)
        }
        return results
    }

    private static func readTableColumns(db: OpaquePointer, table: String) -> Set<String>? {
        var stmt: OpaquePointer?
        let sql = "PRAGMA table_info(\(table));"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return nil
        }
        defer { sqlite3_finalize(stmt) }
        var cols: Set<String> = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let name = readSQLiteText(stmt, column: 1)
            if !name.isEmpty {
                cols.insert(name)
            }
        }
        return cols
    }

    private static func sqlitePercentEncodedFilePath(_ path: String) -> String {
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "?#"))
        return path.addingPercentEncoding(withAllowedCharacters: allowed) ?? path
    }

    private static func validActivityDate(from raw: String) -> Date? {
        guard let parsed = parseSQLiteTimestamp(raw) else { return nil }
        // Ignore Go zero-time ("0001-01-01 ...") or pre-2000 sentinel timestamps.
        guard parsed.timeIntervalSince1970 >= 946_684_800 else { return nil }
        return parsed
    }

    private static func readSQLiteText(_ stmt: OpaquePointer, column: Int32) -> String {
        guard let cString = sqlite3_column_text(stmt, column) else { return "" }
        return String(cString: cString)
    }

    static func parseFirstWorkspaceURI(from raw: String) -> URL? {
        parseWorkspaceURIs(from: raw).first
    }

    static func parseWorkspaceURIs(from raw: String) -> [URL] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { return [] }
        guard let arr = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        var urls: [URL] = []
        var seen: Set<String> = []
        for item in arr {
            let resolved: URL?
            if let url = URL(string: item), url.isFileURL {
                resolved = url.standardizedFileURL
            } else if item.hasPrefix("/") {
                resolved = URL(fileURLWithPath: item).standardizedFileURL
            } else {
                resolved = nil
            }
            if let resolved, seen.insert(resolved.path).inserted {
                urls.append(resolved)
            }
        }
        return urls
    }

    static func parseSQLiteTimestamp(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let normalized = trimmed.replacingOccurrences(of: " ", with: "T")
        let isoFrac = ISO8601DateFormatter()
        isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = isoFrac.date(from: normalized) { return d }
        let isoPlain = ISO8601DateFormatter()
        isoPlain.formatOptions = [.withInternetDateTime]
        return isoPlain.date(from: normalized)
    }

    private static func mapAgyStatus(raw: String, notFullyIdle: Bool, age: TimeInterval) -> RadarSessionStatus {
        let upper = raw.uppercased()
        if upper.contains("WAITING") || upper.contains("INPUT") {
            return .needsInput
        }
        if upper.contains("ERROR") || upper.contains("FAILED") {
            return .error
        }
        if (upper.contains("RUNNING") || notFullyIdle) && age < 600 {
            return .working
        }
        return .recent
    }

    // MARK: - Codex JSONL

    public static func scanCodexSessions(
        in sessionsDirectory: URL,
        now: Date = Date(),
        maxAge: TimeInterval = AgentSessionStoreScanner.defaultMaxAge,
        limit: Int = AgentSessionStoreScanner.defaultPerStoreLimit
    ) -> [StoredAgentSessionRecord] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: sessionsDirectory.path) else { return [] }

        // Recursively inspect all .jsonl files by mtime so sessions created in earlier
        // YYYY/MM/DD folders and resumed recently are never missed.
        var candidateFiles: [(url: URL, mtime: Date, fileSize: UInt64)] = []
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey, .fileSizeKey]
        if let enumerator = fm.enumerator(
            at: sessionsDirectory,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) {
            for case let url as URL in enumerator {
                guard url.pathExtension.lowercased() == "jsonl" else { continue }
                guard let values = try? url.resourceValues(forKeys: Set(keys)),
                      values.isRegularFile == true,
                      let mtime = values.contentModificationDate else { continue }
                if now.timeIntervalSince(mtime) <= maxAge {
                    let size = UInt64(max(0, values.fileSize ?? 0))
                    candidateFiles.append((url, mtime, size))
                }
            }
        }

        candidateFiles.sort { $0.mtime > $1.mtime }

        var records: [StoredAgentSessionRecord] = []
        let inspectCap = max(limit + 32, 60)
        for entry in candidateFiles.prefix(inspectCap) {
            let parsed: StoredAgentSessionRecord?
            if let cached = fileCache.cachedRecord(for: entry.url.path, mtime: entry.mtime, fileSize: entry.fileSize) {
                parsed = cached.map { rec in
                    let age = now.timeIntervalSince(rec.lastModifiedAt)
                    let updatedStatus: RadarSessionStatus = age < 15 ? .working : .recent
                    if updatedStatus == rec.status { return rec }
                    return StoredAgentSessionRecord(
                        agentKind: rec.agentKind,
                        sessionID: rec.sessionID,
                        workingDirectory: rec.workingDirectory,
                        additionalWorkingDirectories: rec.additionalWorkingDirectories,
                        title: rec.title,
                        preview: rec.preview,
                        branchName: rec.branchName,
                        status: updatedStatus,
                        lastModifiedAt: rec.lastModifiedAt,
                        storeName: rec.storeName
                    )
                }
            } else {
                parsed = parseCodexSessionFile(at: entry.url, mtime: entry.mtime, now: now)
                fileCache.storeRecord(parsed, for: entry.url.path, mtime: entry.mtime, fileSize: entry.fileSize)
            }
            if let record = parsed {
                records.append(record)
                if records.count >= limit { break }
            }
        }
        return records
    }

    static func parseCodexSessionFile(at url: URL, mtime: Date, now: Date) -> StoredAgentSessionRecord? {
        guard let headText = readHeadText(at: url, maxBytes: 12 * 1024) else { return nil }
        var sessionID: String?
        var cwd: URL?
        var branch: String?
        var firstPrompt: String?

        for line in headText.split(separator: "\n", omittingEmptySubsequences: true).prefix(20) {
            guard let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let type = obj["type"] as? String else { continue }
            if type == "session_meta", let payload = obj["payload"] as? [String: Any] {
                if let id = payload["id"] as? String, SessionRadarResumeCommandBuilder.isValidSessionID(id) {
                    sessionID = id
                }
                if let cwdStr = payload["cwd"] as? String, !cwdStr.isEmpty {
                    cwd = URL(fileURLWithPath: cwdStr).standardizedFileURL
                }
                if let git = payload["git"] as? [String: Any], let b = git["branch"] as? String, !b.isEmpty {
                    branch = b
                }
            } else if firstPrompt == nil, type == "event_msg", let payload = obj["payload"] as? [String: Any] {
                if let msgType = payload["type"] as? String, msgType == "user_message",
                   let message = payload["message"] as? String {
                    let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { firstPrompt = trimmed }
                }
            }
            if sessionID != nil && cwd != nil && firstPrompt != nil { break }
        }

        guard let sessionID, let cwd else { return nil }

        let tailInfo = extractCodexTailInfo(at: url)
        let tailPreview = tailInfo.latestPreview ?? firstPrompt
        let age = now.timeIntervalSince(mtime)
        let status: RadarSessionStatus = age < 15 ? .working : .recent
        let titleBase = SessionTitleFormatter.selectBestTitle(
            candidates: [tailInfo.latestUserPrompt, firstPrompt],
            fallbackTitle: "codex · \(cwd.lastPathComponent)",
            maxLength: 48
        ) ?? "codex · \(cwd.lastPathComponent)"

        return StoredAgentSessionRecord(
            agentKind: .codex,
            sessionID: sessionID,
            workingDirectory: cwd,
            title: titleBase,
            preview: tailPreview.map { truncateSingleLine($0, maxLength: 220) },
            branchName: branch,
            status: status,
            lastModifiedAt: mtime,
            storeName: "Codex JSONL"
        )
    }

    private static func extractCodexTailInfo(at url: URL) -> (latestUserPrompt: String?, latestPreview: String?) {
        guard let tail = readTailText(at: url, maxBytes: 16 * 1024) else { return (nil, nil) }
        var latestPreview: String?
        var latestMeaningfulUser: String?
        var latestAnyUser: String?
        for line in tail.split(separator: "\n", omittingEmptySubsequences: true).reversed() {
            guard let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let type = obj["type"] as? String,
                  let payload = obj["payload"] as? [String: Any] else { continue }
            if type == "event_msg",
               let msgType = payload["type"] as? String,
               let text = payload["message"] as? String {
                let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleaned.isEmpty else { continue }
                if latestPreview == nil && (msgType == "agent_message" || msgType == "user_message") {
                    latestPreview = cleaned
                }
                if msgType == "user_message" {
                    if latestAnyUser == nil { latestAnyUser = cleaned }
                    if latestMeaningfulUser == nil && !SessionTitleFormatter.isLowSignalPrompt(cleaned) {
                        latestMeaningfulUser = cleaned
                    }
                }
                if latestPreview != nil && latestMeaningfulUser != nil { break }
            }
        }
        return (latestMeaningfulUser ?? latestAnyUser, latestPreview)
    }

    // MARK: - Claude Code JSONL

    public static func scanClaudeProjects(
        in projectsDirectory: URL,
        workspaceRoots: [URL] = [],
        now: Date = Date(),
        maxAge: TimeInterval = AgentSessionStoreScanner.defaultMaxAge,
        limit: Int = AgentSessionStoreScanner.defaultPerStoreLimit
    ) -> [StoredAgentSessionRecord] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: projectsDirectory.path) else { return [] }
        guard let projectDirs = try? fm.contentsOfDirectory(
            at: projectsDirectory,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var encodedRootMap: [String: URL] = [:]
        for root in workspaceRoots {
            let resolved = root.standardizedFileURL.resolvingSymlinksInPath()
            encodedRootMap[encodeClaudeProjectDirName(for: resolved)] = resolved
            encodedRootMap[encodeClaudeProjectDirName(for: root.standardizedFileURL)] = root.standardizedFileURL
        }

        var candidates: [(url: URL, mtime: Date, fileSize: UInt64, fallbackCwd: URL?)] = []
        for dir in projectDirs {
            guard let vals = try? dir.resourceValues(forKeys: [.isDirectoryKey]),
                  vals.isDirectory == true else { continue }
            let fallbackCwd = encodedRootMap[dir.lastPathComponent]
            guard let files = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey, .fileSizeKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for file in files where file.pathExtension.lowercased() == "jsonl" {
                guard let fVals = try? file.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey, .fileSizeKey]),
                      fVals.isRegularFile == true,
                      let mtime = fVals.contentModificationDate,
                      now.timeIntervalSince(mtime) <= maxAge else { continue }
                let size = UInt64(max(0, fVals.fileSize ?? 0))
                candidates.append((file, mtime, size, fallbackCwd))
            }
        }

        candidates.sort { $0.mtime > $1.mtime }

        var records: [StoredAgentSessionRecord] = []
        let inspectCap = max(limit + 32, 60)
        for entry in candidates.prefix(inspectCap) {
            let cacheKey = "\(entry.url.path)::\(entry.fallbackCwd?.path ?? "")"
            let parsed: StoredAgentSessionRecord?
            if let cached = fileCache.cachedRecord(for: cacheKey, mtime: entry.mtime, fileSize: entry.fileSize) {
                parsed = cached.map { rec in
                    let age = now.timeIntervalSince(rec.lastModifiedAt)
                    let updatedStatus: RadarSessionStatus = age < 15 ? .working : .recent
                    if updatedStatus == rec.status { return rec }
                    return StoredAgentSessionRecord(
                        agentKind: rec.agentKind,
                        sessionID: rec.sessionID,
                        workingDirectory: rec.workingDirectory,
                        additionalWorkingDirectories: rec.additionalWorkingDirectories,
                        title: rec.title,
                        preview: rec.preview,
                        branchName: rec.branchName,
                        status: updatedStatus,
                        lastModifiedAt: rec.lastModifiedAt,
                        storeName: rec.storeName
                    )
                }
            } else {
                parsed = parseClaudeSessionFile(at: entry.url, fallbackCwd: entry.fallbackCwd, mtime: entry.mtime, now: now)
                fileCache.storeRecord(parsed, for: cacheKey, mtime: entry.mtime, fileSize: entry.fileSize)
            }
            if let rec = parsed {
                records.append(rec)
                if records.count >= limit { break }
            }
        }
        return records
    }

    public static func encodeClaudeProjectDirName(for url: URL) -> String {
        let path = url.standardizedFileURL.path
        return path.map { ch in
            (ch == "/" || ch == "_" || ch == ".") ? "-" : String(ch)
        }.joined()
    }

    static func parseClaudeSessionFile(
        at url: URL,
        fallbackCwd: URL?,
        mtime: Date,
        now: Date
    ) -> StoredAgentSessionRecord? {
        let head = readHeadText(at: url, maxBytes: 16 * 1024) ?? ""
        let tail = readTailText(at: url, maxBytes: 16 * 1024) ?? ""

        var sessionID: String?
        var cwd: URL? = fallbackCwd
        var branch: String?
        var customTitle: String?
        var firstPrompt: String?
        var lastPrompt: String?

        for text in [head, tail] {
            for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
                guard let data = line.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                if sessionID == nil, let sid = obj["sessionId"] as? String,
                   SessionRadarResumeCommandBuilder.isValidSessionID(sid) {
                    sessionID = sid
                }
                if let cwdStr = obj["cwd"] as? String, !cwdStr.isEmpty {
                    cwd = URL(fileURLWithPath: cwdStr).standardizedFileURL
                }
                if let b = obj["gitBranch"] as? String, !b.isEmpty {
                    branch = b
                }
                if let type = obj["type"] as? String {
                    if type == "custom-title", let t = obj["customTitle"] as? String, !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        customTitle = t.trimmingCharacters(in: .whitespacesAndNewlines)
                    } else if type == "last-prompt", let p = obj["lastPrompt"] as? String, !p.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        let trimmed = p.trimmingCharacters(in: .whitespacesAndNewlines)
                        lastPrompt = trimmed
                        if firstPrompt == nil { firstPrompt = trimmed }
                    } else if type == "user",
                              let msg = obj["message"] as? [String: Any],
                              let content = msg["content"] as? String,
                              !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
                        if firstPrompt == nil { firstPrompt = trimmed }
                        lastPrompt = trimmed
                    }
                }
            }
        }

        let resolvedID = sessionID ?? url.deletingPathExtension().lastPathComponent
        guard SessionRadarResumeCommandBuilder.isValidSessionID(resolvedID), let cwd else {
            return nil
        }

        let age = now.timeIntervalSince(mtime)
        let status: RadarSessionStatus = age < 15 ? .working : .recent
        let title = customTitle.flatMap { SessionTitleFormatter.format($0, maxLength: 48) }
            ?? SessionTitleFormatter.selectBestTitle(
                candidates: [lastPrompt, firstPrompt],
                fallbackTitle: "claude · \(cwd.lastPathComponent)",
                maxLength: 48
            )
            ?? "claude · \(cwd.lastPathComponent)"

        return StoredAgentSessionRecord(
            agentKind: .claude,
            sessionID: resolvedID,
            workingDirectory: cwd,
            title: title,
            preview: (lastPrompt ?? firstPrompt).map { truncateSingleLine($0, maxLength: 220) },
            branchName: branch,
            status: status,
            lastModifiedAt: mtime,
            storeName: "Claude JSONL"
        )
    }

    // MARK: - Bounded File Readers

    private static func readHeadText(at url: URL, maxBytes: Int) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: maxBytes), !data.isEmpty else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    private static func readTailText(at url: URL, maxBytes: Int) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let endOffset = (try? handle.seekToEnd()) ?? 0
        guard endOffset > 0 else { return nil }
        let startOffset = endOffset > UInt64(maxBytes) ? endOffset - UInt64(maxBytes) : 0
        try? handle.seek(toOffset: startOffset)
        guard let data = try? handle.readToEnd(), !data.isEmpty else { return nil }
        var text = String(decoding: data, as: UTF8.self)
        if startOffset > 0, let nl = text.firstIndex(of: "\n") {
            text = String(text[text.index(after: nl)...])
        }
        return text
    }

    private static func truncateSingleLine(_ raw: String, maxLength: Int) -> String {
        let compact = raw
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        guard compact.count > maxLength else { return compact }
        return String(compact.prefix(max(1, maxLength - 1))) + "…"
    }
}
