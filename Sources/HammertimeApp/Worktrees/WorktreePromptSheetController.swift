import AppKit
import HammertimeCore

struct WorktreePromptRequest: Sendable {
    let branch: String
    let rawWorktreePath: String
}

@MainActor
final class WorktreePromptSheetController: NSObject, NSWindowDelegate, NSTextFieldDelegate, HTThemeRefreshable {
    enum Mode {
        case promote(terminalDirectory: URL)
        case create(baseRef: String?)
    }

    private let mode: Mode
    private let repositoryRoot: URL
    private var baseDirectory: URL
    private var hasUserEditedPath = false
    private var result: WorktreePromptRequest?

    private let panel: WorktreePromptPanel
    private let rootView = HTIslandView(surfaceStep: .islandSurface, cornerRadius: HTDesignTokens.Radius.l, showsBorder: true)
    private let titleLabel = NSTextField(labelWithString: "")
    private let wtChip = HTIsolationChipView(mode: .worktree)
    private let summaryLabel = NSTextField(wrappingLabelWithString: "")
    private let branchCaption = NSTextField(labelWithString: "Ветка")
    private let branchField = NSTextField()
    private let pathCaption = NSTextField(labelWithString: "Рабочая папка Worktree")
    private let pathField = NSTextField()
    private let browseButton = HTPillButton(
        title: "Обзор…",
        fontSize: 11.5,
        weight: .medium,
        cornerRadius: 6,
        horizontalPadding: 10,
        verticalPadding: 4,
        toolTip: "Выбрать базовую папку для нового Worktree"
    )
    private let hintLabel = NSTextField(wrappingLabelWithString: "")
    private let cancelButton = HTActionButton(title: "Отмена", role: .neutral)
    private let confirmButton: HTActionButton

    init(
        mode: Mode,
        repositoryRoot: URL,
        defaultBranch: String,
        defaultWorktreeDirectory: URL,
        defaultTargetPath: URL
    ) {
        self.mode = mode
        self.repositoryRoot = repositoryRoot.standardizedFileURL
        self.baseDirectory = defaultWorktreeDirectory.standardizedFileURL

        let confirmTitle: String
        switch mode {
        case .promote:
            confirmTitle = "Перенести в Worktree"
        case .create:
            confirmTitle = "Создать Worktree"
        }

        self.confirmButton = HTActionButton(
            title: confirmTitle,
            role: .primary,
            symbolName: "arrow.triangle.branch"
        )
        self.panel = WorktreePromptPanel(
            contentRect: NSRect(x: 0, y: 0, width: 540, height: 292),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        super.init()

        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = true
        panel.delegate = self
        panel.onCancel = { [weak self] in
            self?.cancelTapped()
        }

        branchField.stringValue = defaultBranch
        pathField.stringValue = defaultTargetPath.standardizedFileURL.path

        setupUI()
        updateHintAndButtons()
        refreshTheme()
    }

    func runModal(relativeTo parentWindow: NSWindow?) -> WorktreePromptRequest? {
        if let parentWindow {
            let pf = parentWindow.frame
            let origin = NSPoint(
                x: pf.midX - panel.frame.width / 2,
                y: pf.midY - panel.frame.height / 2
            )
            panel.setFrameOrigin(origin)
        } else {
            panel.center()
        }
        panel.initialFirstResponder = branchField
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(branchField)
        branchField.currentEditor()?.selectAll(nil)

        let response = NSApp.runModal(for: panel)
        panel.delegate = nil
        panel.orderOut(nil)
        return response == .OK ? result : nil
    }

    func windowWillClose(_ notification: Notification) {
        if NSApp.modalWindow === panel {
            NSApp.stopModal(withCode: .cancel)
        }
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSTextField else { return }
        if field === branchField {
            if !hasUserEditedPath {
                let slug = currentBranchSlug()
                pathField.stringValue = baseDirectory.appendingPathComponent(slug, isDirectory: true).standardizedFileURL.path
            }
        } else if field === pathField {
            let trimmed = pathField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            hasUserEditedPath = !trimmed.isEmpty
        }
        updateHintAndButtons()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.insertNewline(_:)):
            confirmTapped()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            cancelTapped()
            return true
        default:
            return false
        }
    }

    private func setupUI() {
        let content = NSView(frame: panel.contentRect(forFrameRect: panel.frame))
        panel.contentView = content
        content.addSubview(rootView)

        titleLabel.font = HTTypography.title
        wtChip.customText = "WT"

        switch mode {
        case .promote(let terminalDirectory):
            titleLabel.stringValue = "Перенести сессию в Git Worktree"
            summaryLabel.stringValue = "Незакоммиченные изменения (включая untracked) переедут из \(terminalDirectory.lastPathComponent) в новый worktree; при сбое всё откатится без потерь."
        case .create(let baseRef):
            titleLabel.stringValue = "Новый Git Worktree"
            if let baseRef, !baseRef.isEmpty {
                summaryLabel.stringValue = "Создаст изолированный Git Worktree от \(String(baseRef.prefix(12))) и откроет в нём терминал."
            } else {
                summaryLabel.stringValue = "Создаст изолированный Git Worktree для репозитория \(repositoryRoot.lastPathComponent) и откроет в нём терминал."
            }
        }
        summaryLabel.font = HTTypography.caption

        branchCaption.font = HTTypography.captionMedium
        branchField.font = HTTypography.monoBody
        branchField.placeholderString = "wt/task"
        branchField.delegate = self

        pathCaption.font = HTTypography.captionMedium
        pathField.font = HTTypography.monoBody
        pathField.placeholderString = baseDirectory.appendingPathComponent("wt-task").path
        pathField.delegate = self

        browseButton.target = self
        browseButton.action = #selector(browseTapped)
        browseButton.setContentHuggingPriority(.required, for: .horizontal)
        browseButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        hintLabel.font = HTTypography.caption
        hintLabel.maximumNumberOfLines = 3

        cancelButton.target = self
        cancelButton.action = #selector(cancelTapped)
        cancelButton.keyEquivalent = "\u{1b}"

        confirmButton.target = self
        confirmButton.action = #selector(confirmTapped)
        confirmButton.keyEquivalent = "\r"

        let headerRow = NSStackView(views: [titleLabel, wtChip])
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 8

        let pathRow = NSStackView(views: [pathField, browseButton])
        pathRow.orientation = .horizontal
        pathRow.alignment = .centerY
        pathRow.spacing = 8

        let buttonsRow = NSStackView(views: [cancelButton, confirmButton])
        buttonsRow.orientation = .horizontal
        buttonsRow.spacing = 8

        let stack = NSStackView(views: [
            headerRow,
            summaryLabel,
            branchCaption,
            branchField,
            pathCaption,
            pathRow,
            hintLabel,
            buttonsRow,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.setCustomSpacing(12, after: summaryLabel)
        stack.setCustomSpacing(4, after: branchCaption)
        stack.setCustomSpacing(10, after: branchField)
        stack.setCustomSpacing(4, after: pathCaption)
        stack.setCustomSpacing(8, after: pathRow)
        stack.setCustomSpacing(14, after: hintLabel)
        stack.translatesAutoresizingMaskIntoConstraints = false
        rootView.addSubview(stack)

        NSLayoutConstraint.activate([
            rootView.topAnchor.constraint(equalTo: content.topAnchor, constant: 6),
            rootView.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 6),
            rootView.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -6),
            rootView.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -6),

            stack.topAnchor.constraint(equalTo: rootView.topAnchor, constant: 18),
            stack.leadingAnchor.constraint(equalTo: rootView.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: rootView.trailingAnchor, constant: -18),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: rootView.bottomAnchor, constant: -16),

            summaryLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            branchField.widthAnchor.constraint(equalTo: stack.widthAnchor),
            pathRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            hintLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            buttonsRow.trailingAnchor.constraint(equalTo: stack.trailingAnchor),
        ])
    }

    private func currentBranchSlug() -> String {
        let rawBranch = branchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return WorktreeSlugGenerator.slug(
            from: rawBranch.replacingOccurrences(of: "/", with: "-"),
            fallback: "branch",
            maxLength: 56
        )
    }

    private func resolvedPreviewPathString() -> String {
        let raw = pathField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return "" }
        let expanded = raw.hasPrefix("~") ? (raw as NSString).expandingTildeInPath : raw
        if expanded.hasPrefix("/") {
            return URL(fileURLWithPath: expanded).standardizedFileURL.path
        }
        return repositoryRoot.appendingPathComponent(expanded).standardizedFileURL.path
    }

    private func updateHintAndButtons() {
        let trimmedBranch = branchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPath = pathField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        confirmButton.isEnabled = !trimmedBranch.isEmpty && !trimmedPath.isEmpty

        let previewPath = resolvedPreviewPathString()
        let repoPrefix = repositoryRoot.path.hasSuffix("/") ? repositoryRoot.path : repositoryRoot.path + "/"
        if !previewPath.isEmpty && previewPath.hasPrefix(repoPrefix) {
            hintLabel.stringValue = "Репозиторий: \(repositoryRoot.path)\nПуть внутри репозитория автоматически добавится в .git/info/exclude (.gitignore не изменится)."
        } else {
            hintLabel.stringValue = "Репозиторий: \(repositoryRoot.path)\nWorktree будет создан по указанному пути вне дерева репозитория."
        }
    }

    @objc private func browseTapped() {
        let openPanel = NSOpenPanel()
        openPanel.canChooseFiles = false
        openPanel.canChooseDirectories = true
        openPanel.canCreateDirectories = true
        openPanel.allowsMultipleSelection = false
        openPanel.prompt = "Выбрать папку"
        openPanel.message = "Выберите каталог, внутри которого будет создана папка нового Worktree"

        let currentPreview = resolvedPreviewPathString()
        if !currentPreview.isEmpty {
            let parent = URL(fileURLWithPath: currentPreview).deletingLastPathComponent()
            if FileManager.default.fileExists(atPath: parent.path) {
                openPanel.directoryURL = parent
            } else {
                openPanel.directoryURL = repositoryRoot
            }
        } else {
            openPanel.directoryURL = repositoryRoot
        }

        if openPanel.runModal() == .OK, let chosenDir = openPanel.url?.standardizedFileURL {
            baseDirectory = chosenDir
            hasUserEditedPath = false
            let slug = currentBranchSlug()
            pathField.stringValue = chosenDir.appendingPathComponent(slug, isDirectory: true).standardizedFileURL.path
            updateHintAndButtons()
        }
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(pathField)
    }

    @objc private func cancelTapped() {
        result = nil
        NSApp.stopModal(withCode: .cancel)
    }

    @objc private func confirmTapped() {
        let trimmedBranch = branchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPath = pathField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBranch.isEmpty, !trimmedPath.isEmpty else {
            NSSound.beep()
            return
        }
        result = WorktreePromptRequest(branch: trimmedBranch, rawWorktreePath: trimmedPath)
        NSApp.stopModal(withCode: .OK)
    }

    func refreshTheme() {
        rootView.refreshTheme()
        titleLabel.textColor = HTColors.textPrimary
        summaryLabel.textColor = HTColors.textSecondary
        branchCaption.textColor = HTColors.textSecondary
        pathCaption.textColor = HTColors.textSecondary
        hintLabel.textColor = HTColors.textTertiary
        wtChip.refreshTheme()
        cancelButton.refreshTheme()
        confirmButton.refreshTheme()
    }
}

@MainActor
private final class WorktreePromptPanel: NSPanel {
    var onCancel: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}
