import AppKit
import HammertimeCore

extension NSPasteboard.PasteboardType {
    static let hammertimeMainTabDrag = NSPasteboard.PasteboardType("com.hammertime.mainTabDrag")
    static let hammertimeGitDiffDrag = NSPasteboard.PasteboardType("com.hammertime.gitDiffDrag")
    static let hammertimeGitCommitFileDrag = NSPasteboard.PasteboardType("com.hammertime.gitCommitFileDrag")
}

struct MainTabDragPayload: Codable, Sendable {
    let tabID: UUID
    let sourceGroupID: UUID
}

struct GitDiffDragPayload: Codable, Sendable {
    let filePath: String
    let staged: Bool
}

struct GitCommitFileDragPayload: Codable, Sendable {
    let commitHash: String
    let path: String
    let parentHash: String?
}

enum StageDropItem: Sendable {
    case mainTab(tabID: UUID, sourceGroupID: UUID)
    case gitDiff(fileURL: URL, staged: Bool)
    case gitCommitFile(commitHash: String, path: String, parentHash: String?)
    case stageTarget(StageTarget)

    var overlayHint: String {
        switch self {
        case .gitDiff, .gitCommitFile:
            return "Отпустите, чтобы открыть diff в Stage"
        case .mainTab:
            return "Отпустите, чтобы открыть вкладку в Stage"
        case .stageTarget(.webURL):
            return "Отпустите, чтобы открыть ссылку в Preview"
        case .stageTarget(.localFile(let url)):
            let tab = StageTargetValidator.resolveTab(for: .localFile(url), requested: .auto)
            return tab == .preview
                ? "Отпустите, чтобы открыть превью в Stage"
                : "Отпустите, чтобы открыть файл в Stage"
        }
    }

    var symbolName: String {
        switch self {
        case .gitDiff, .gitCommitFile:
            return "doc.text.magnifyingglass"
        case .mainTab:
            return "sidebar.right"
        case .stageTarget(.webURL):
            return "globe"
        case .stageTarget(.localFile):
            return "doc.text"
        }
    }
}

@MainActor
enum StageDropExtractor {
    static let draggedTypes: [NSPasteboard.PasteboardType] = [
        .hammertimeGitDiffDrag,
        .hammertimeGitCommitFileDrag,
        .hammertimeMainTabDrag,
        .fileURL,
        .URL,
        .string,
    ]

    static func dragOperation(for info: NSDraggingInfo, currentDirectory: URL?) -> NSDragOperation {
        guard extract(from: info, currentDirectory: currentDirectory) != nil else { return [] }
        let mask = info.draggingSourceOperationMask
        if mask.contains(.copy) { return .copy }
        if mask.contains(.move) { return .move }
        if mask.contains(.generic) { return .generic }
        return .copy
    }

    static func extract(from info: NSDraggingInfo, currentDirectory: URL?) -> StageDropItem? {
        let pb = info.draggingPasteboard

        if let data = pb.data(forType: .hammertimeGitDiffDrag),
           let payload = try? JSONDecoder().decode(GitDiffDragPayload.self, from: data) {
            let url = URL(fileURLWithPath: payload.filePath).standardizedFileURL
            return .gitDiff(fileURL: url, staged: payload.staged)
        }

        if let data = pb.data(forType: .hammertimeGitCommitFileDrag),
           let payload = try? JSONDecoder().decode(GitCommitFileDragPayload.self, from: data) {
            return .gitCommitFile(
                commitHash: payload.commitHash,
                path: payload.path,
                parentHash: payload.parentHash
            )
        }

        if let data = pb.data(forType: .hammertimeMainTabDrag),
           let payload = try? JSONDecoder().decode(MainTabDragPayload.self, from: data) {
            return .mainTab(tabID: payload.tabID, sourceGroupID: payload.sourceGroupID)
        }

        // Finder / Files tree file URLs (skip directories)
        let fileOptions: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: fileOptions) as? [URL] {
            for url in urls {
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue {
                    return .stageTarget(.localFile(url.standardizedFileURL))
                }
            }
        }

        // Web URLs from browsers
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: nil) as? [URL] {
            for url in urls {
                guard let scheme = url.scheme?.lowercased() else { continue }
                if (scheme == "http" || scheme == "https"),
                   StageTargetValidator.isAllowedWebNavigationURL(url) {
                    return .stageTarget(.webURL(url))
                }
                if scheme == "file" {
                    var isDir: ObjCBool = false
                    if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue {
                        return .stageTarget(.localFile(url.standardizedFileURL))
                    }
                }
            }
        }

        // Plain string URL or existing file path
        if let raw = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty,
           !raw.contains("\n") {
            let cwdPath = currentDirectory?.path ?? FileManager.default.currentDirectoryPath
            let lower = raw.lowercased()
            if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
                if let target = try? StageTargetValidator.validate(raw, currentDirectory: cwdPath) {
                    return .stageTarget(target)
                }
            } else if raw.hasPrefix("/") || raw.hasPrefix("~") {
                if let target = try? StageTargetValidator.validate(raw, currentDirectory: cwdPath),
                   case .localFile(let url) = target {
                    var isDir: ObjCBool = false
                    if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue {
                        return .stageTarget(.localFile(url))
                    }
                }
            }
        }

        return nil
    }
}

@MainActor
final class StageDropOverlayView: NSView, HTThemeRefreshable {
    private let borderLayer = CAShapeLayer()
    private let pillView = NSView()
    private let iconView = NSImageView()
    private let label = NSTextField(labelWithString: "Отпустите, чтобы открыть в Stage")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        isHidden = true

        borderLayer.fillColor = nil
        borderLayer.lineWidth = 2
        borderLayer.lineDashPattern = [6, 4]
        layer?.addSublayer(borderLayer)

        pillView.wantsLayer = true
        pillView.layer?.cornerRadius = HTDesignTokens.Radius.m
        pillView.layer?.cornerCurve = .continuous
        pillView.layer?.borderWidth = 1
        pillView.translatesAutoresizingMaskIntoConstraints = false

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyDown

        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = HTTypography.bodySemibold
        label.alignment = .center

        pillView.addSubview(iconView)
        pillView.addSubview(label)
        addSubview(pillView)

        NSLayoutConstraint.activate([
            pillView.centerXAnchor.constraint(equalTo: centerXAnchor),
            pillView.centerYAnchor.constraint(equalTo: centerYAnchor),
            pillView.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 20),
            pillView.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -20),

            iconView.leadingAnchor.constraint(equalTo: pillView.leadingAnchor, constant: 14),
            iconView.centerYAnchor.constraint(equalTo: pillView.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 16),
            iconView.heightAnchor.constraint(equalToConstant: 16),

            label.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: pillView.trailingAnchor, constant: -14),
            label.topAnchor.constraint(equalTo: pillView.topAnchor, constant: 10),
            label.bottomAnchor.constraint(equalTo: pillView.bottomAnchor, constant: -10),
        ])

        refreshTheme()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func layout() {
        super.layout()
        let insetRect = bounds.insetBy(dx: 8, dy: 8)
        borderLayer.frame = bounds
        borderLayer.path = CGPath(
            roundedRect: insetRect,
            cornerWidth: HTDesignTokens.Radius.island,
            cornerHeight: HTDesignTokens.Radius.island,
            transform: nil
        )
    }

    func show(for item: StageDropItem) {
        label.stringValue = item.overlayHint
        let cfg = NSImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
        iconView.image = NSImage(systemSymbolName: item.symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(cfg)
        refreshTheme()
        isHidden = false
    }

    func hide() {
        isHidden = true
    }

    func refreshTheme() {
        layer?.backgroundColor = HTColors.accent.withAlphaComponent(0.08).resolvedCGColor(in: self)
        borderLayer.strokeColor = HTColors.accent.withAlphaComponent(0.75).resolvedCGColor(in: self)
        pillView.layer?.backgroundColor = HTColors.islandElevated.withAlphaComponent(0.95).resolvedCGColor(in: pillView)
        pillView.layer?.borderColor = HTColors.accent.withAlphaComponent(0.55).resolvedCGColor(in: pillView)
        iconView.contentTintColor = HTColors.accent
        label.textColor = HTColors.textPrimary
    }
}

@MainActor
final class StageDropReceiverView: NSView {
    var currentDirectoryProvider: (() -> URL?)?
    var onDragHoverChanged: ((StageDropItem?) -> Void)?
    var onDropItem: ((StageDropItem) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        registerForDraggedTypes(StageDropExtractor.draggedTypes)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let cwd = currentDirectoryProvider?()
        guard let item = StageDropExtractor.extract(from: sender, currentDirectory: cwd) else {
            onDragHoverChanged?(nil)
            return []
        }
        onDragHoverChanged?(item)
        return StageDropExtractor.dragOperation(for: sender, currentDirectory: cwd)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let cwd = currentDirectoryProvider?()
        guard let item = StageDropExtractor.extract(from: sender, currentDirectory: cwd) else {
            onDragHoverChanged?(nil)
            return []
        }
        onDragHoverChanged?(item)
        return StageDropExtractor.dragOperation(for: sender, currentDirectory: cwd)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        onDragHoverChanged?(nil)
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        onDragHoverChanged?(nil)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        onDragHoverChanged?(nil)
        let cwd = currentDirectoryProvider?()
        guard let item = StageDropExtractor.extract(from: sender, currentDirectory: cwd) else {
            return false
        }
        onDropItem?(item)
        return true
    }
}

@MainActor
final class StageToolbarDropHostView: NSView {
    var onHighlightChanged: ((Bool) -> Void)?
    var onDropItem: ((StageDropItem) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        layer?.cornerRadius = 7
        layer?.cornerCurve = .continuous
        registerForDraggedTypes(StageDropExtractor.draggedTypes)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let op = StageDropExtractor.dragOperation(for: sender, currentDirectory: nil)
        setDropHighlighted(!op.isEmpty)
        return op
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let op = StageDropExtractor.dragOperation(for: sender, currentDirectory: nil)
        setDropHighlighted(!op.isEmpty)
        return op
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        setDropHighlighted(false)
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        setDropHighlighted(false)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        setDropHighlighted(false)
        guard let item = StageDropExtractor.extract(from: sender, currentDirectory: nil) else {
            return false
        }
        onDropItem?(item)
        return true
    }

    private func setDropHighlighted(_ highlighted: Bool) {
        if highlighted {
            layer?.borderWidth = 1.5
            layer?.borderColor = HTColors.accent.resolvedCGColor(in: self)
            layer?.backgroundColor = HTColors.accent.withAlphaComponent(0.18).resolvedCGColor(in: self)
        } else {
            layer?.borderWidth = 0
            layer?.borderColor = nil
            layer?.backgroundColor = nil
        }
        onHighlightChanged?(highlighted)
    }
}
