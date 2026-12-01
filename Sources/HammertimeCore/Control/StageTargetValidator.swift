import Foundation

public enum StageTabKind: String, Codable, Sendable, Equatable, CaseIterable {
    case auto
    case preview
    case web
    case diff
    case source

    /// Normalized tab group displayed in `RightStagePanelViewController`.
    public var isPreviewTab: Bool {
        self == .preview || self == .web
    }
}

public enum StageTarget: Sendable, Equatable {
    case webURL(URL)
    case localFile(URL)
}

public enum StageTargetValidationError: Error, LocalizedError, Sendable, Equatable {
    case emptyTarget
    case unsafeCharacters
    case disallowedScheme(String)
    case invalidURL(String)

    public var errorDescription: String? {
        switch self {
        case .emptyTarget:
            return "Stage target cannot be empty."
        case .unsafeCharacters:
            return "Stage target contains disallowed control characters."
        case .disallowedScheme(let scheme):
            return "Disallowed URL scheme '\(scheme):' (only http, https, and local file paths are allowed)."
        case .invalidURL(let raw):
            return "Invalid URL: \(raw)"
        }
    }
}

public enum StageTargetValidator {
    private static let previewExtensions: Set<String> = [
        "html", "htm", "svg", "md", "markdown", "pdf",
        "png", "jpg", "jpeg", "gif", "webp", "bmp", "ico",
    ]

    private static let disallowedSchemes: Set<String> = [
        "javascript", "data", "vbscript", "blob", "about", "chrome",
    ]

    /// Validates a user/CLI target (`http://`, `https://`, `file://`, or local filesystem path).
    /// Rejects `javascript:`, `data:`, `vbscript:`, NUL/control characters, and malformed URLs.
    public static func validate(
        _ raw: String,
        currentDirectory: String = FileManager.default.currentDirectoryPath
    ) throws -> StageTarget {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw StageTargetValidationError.emptyTarget
        }
        guard !trimmed.contains("\0"),
              !trimmed.unicodeScalars.contains(where: { $0.value < 0x20 }) else {
            throw StageTargetValidationError.unsafeCharacters
        }

        // Check explicit URL scheme (scheme:...)
        if let colonIndex = trimmed.firstIndex(of: ":") {
            let prefix = String(trimmed[..<colonIndex]).lowercased()
            let looksLikeScheme = !prefix.isEmpty
                && prefix.first?.isLetter == true
                && prefix.allSatisfy { $0.isLetter || $0.isNumber || $0 == "+" || $0 == "-" || $0 == "." }

            if looksLikeScheme {
                if disallowedSchemes.contains(prefix) {
                    throw StageTargetValidationError.disallowedScheme(prefix)
                }
                if prefix == "http" || prefix == "https" {
                    guard let url = URL(string: trimmed),
                          let host = url.host,
                          !host.isEmpty else {
                        throw StageTargetValidationError.invalidURL(trimmed)
                    }
                    return .webURL(url)
                }
                if prefix == "file" {
                    guard let url = URL(string: trimmed), url.isFileURL else {
                        throw StageTargetValidationError.invalidURL(trimmed)
                    }
                    return .localFile(url.standardizedFileURL)
                }
                // Reject unknown non-http/https/file schemes (e.g. ftp:, ssh:, custom:)
                if trimmed.contains("://") {
                    throw StageTargetValidationError.disallowedScheme(prefix)
                }
            }
        }

        // Treat as local filesystem path (resolve relative to currentDirectory)
        let resolvedPath = ControlPathParser.resolvePath(trimmed, currentDirectory: currentDirectory)
        return .localFile(URL(fileURLWithPath: resolvedPath).standardizedFileURL)
    }

    /// Resolves `.auto` tab selection based on validated target type and file extension.
    public static func resolveTab(for target: StageTarget, requested: StageTabKind) -> StageTabKind {
        if requested != .auto {
            return requested == .web ? .preview : requested
        }
        switch target {
        case .webURL:
            return .preview
        case .localFile(let url):
            let ext = url.pathExtension.lowercased()
            return previewExtensions.contains(ext) ? .preview : .source
        }
    }

    /// Validates whether a navigation URL inside `WKWebView` is permitted.
    public static func isAllowedWebNavigationURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        if scheme == "http" || scheme == "https" || scheme == "file" {
            return true
        }
        if scheme == "about" && url.absoluteString.lowercased() == "about:blank" {
            return true
        }
        return false
    }

    /// Sanitizes untrusted bridge payloads (caps size to 8 KB and strips dangerous control/escape sequences).
    public static func sanitizeBridgeText(_ text: String, maxBytes: Int = 8_192) -> String {
        var cleanedScalars: [UnicodeScalar] = []
        cleanedScalars.reserveCapacity(min(text.unicodeScalars.count, maxBytes))
        var byteCount = 0
        for scalar in text.unicodeScalars {
            // Strip ESC (0x1B) and C0 control chars except \n and \t
            if scalar.value == 0x1B || (scalar.value < 0x20 && scalar != "\n" && scalar != "\t") || scalar.value == 0x7F {
                continue
            }
            let scalarBytes = scalar.utf8.count
            if byteCount + scalarBytes > maxBytes {
                break
            }
            cleanedScalars.append(scalar)
            byteCount += scalarBytes
        }
        return String(String.UnicodeScalarView(cleanedScalars))
    }
}
