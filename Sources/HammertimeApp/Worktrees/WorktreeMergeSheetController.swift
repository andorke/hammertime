import AppKit
import HammertimeCore

struct WorktreeMergeRequest {
    let commitMessage: String
    let commitDirtyWorktreeFirst: Bool
    let deleteBranchAfterMerge: Bool
}

@MainActor
final class WorktreeMergeSheetController: NSObject, HTThemeRefreshable {
    private let metadata: WorktreeSessionMetadata
    private let dirtyFileCount: Int

    private var result: WorktreeMergeRequest?

    private let panel: NSPanel
    private let rootView = HTIslandView(surfaceStep: .islandSurface, cornerRadius: HTDesignTokens.Radius.l, showsBorder: true)
    private let titleLabel = NSTextField(labelWithString: "Squash & Merge Worktree")
    private let summaryLabel = NSTextField(wrappingLabelWithString: "")
    private let wtChip = HTIsolationChipView(mode: .worktree)
    private let dirtyWarningLabel = NSTextField(wrappingLabelWithString: "")
    private let autoCommitCheckbox = NSButton(checkboxWithTitle: "Auto-commit uncommitted worktree edits before squashing", target: nil, action: nil)
    private let deleteBranchCheckbox = NSButton(checkboxWithTitle: "Delete worktree branch after successful commit", target: nil, action: nil)
    private let messageField = NSTextField()
    private let cancelButton = HTActionButton(title: "Cancel", role: .neutral)
    private let mergeButton = HTActionButton(title: "Squash & Merge", role: .primary, symbolName: "arrow.triangle.merge")

    init(metadata: WorktreeSessionMetadata, defaultCommitMessage: String, dirtyFileCount: Int) {
        self.metadata = metadata
        self.dirtyFileCount = dirtyFileCount
        self.panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: dirtyFileCount > 0 ? 310 : 255),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        super.init()

        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = true

        messageField.stringValue = defaultCommitMessage
        deleteBranchCheckbox.state = .on
        autoCommitCheckbox.state = dirtyFileCount > 0 ? .on : .off
        setupUI()
        refreshTheme()
    }

    func runModal(relativeTo parentWindow: NSWindow?) -> WorktreeMergeRequest? {
        if let parentWindow {
            let pf = parentWindow.frame
            panel.setFrameOrigin(NSPoint(x: pf.midX - panel.frame.width / 2, y: pf.midY - panel.frame.height / 2))
        } else {
            panel.center()
        }
        panel.makeKeyAndOrderFront(nil)
        NSApp.runModal(for: panel)
        panel.orderOut(nil)
        return result
    }

    private func setupUI() {
        let content = NSView(frame: panel.contentRect(forFrameRect: panel.frame))
        panel.contentView = content
        content.addSubview(rootView)

        titleLabel.font = HTTypography.title
        wtChip.customText = "WT · \(metadata.branch)"

        summaryLabel.font = HTTypography.caption
        summaryLabel.stringValue = "Squash commits from '\(metadata.branch)' into '\(metadata.baseBranch)' in \(metadata.mainRepositoryURL.lastPathComponent). Worktree is deleted only after a clean commit."

        dirtyWarningLabel.font = HTTypography.caption
        dirtyWarningLabel.stringValue = "Worktree has \(dirtyFileCount) uncommitted change(s)."
        dirtyWarningLabel.isHidden = dirtyFileCount == 0
        autoCommitCheckbox.isHidden = dirtyFileCount == 0

        let msgCaption = NSTextField(labelWithString: "Squash commit message")
        msgCaption.font = HTTypography.caption
        msgCaption.textColor = HTColors.textSecondary

        messageField.font = HTTypography.body
        messageField.placeholderString = "feat: describe squashed change"

        cancelButton.target = self
        cancelButton.action = #selector(cancelTapped)
        cancelButton.keyEquivalent = "\u{1b}"

        mergeButton.target = self
        mergeButton.action = #selector(mergeTapped)
        mergeButton.keyEquivalent = "\r"

        let headerRow = NSStackView(views: [titleLabel, wtChip])
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 8

        let buttonsRow = NSStackView(views: [cancelButton, mergeButton])
        buttonsRow.orientation = .horizontal
        buttonsRow.spacing = 8

        let stack = NSStackView(views: [
            headerRow,
            summaryLabel,
            dirtyWarningLabel,
            autoCommitCheckbox,
            msgCaption,
            messageField,
            deleteBranchCheckbox,
            buttonsRow,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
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
            messageField.widthAnchor.constraint(equalTo: stack.widthAnchor),
            buttonsRow.trailingAnchor.constraint(equalTo: stack.trailingAnchor),
        ])
    }

    @objc private func cancelTapped() {
        result = nil
        NSApp.stopModal()
    }

    @objc private func mergeTapped() {
        let msg = messageField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !msg.isEmpty else {
            NSSound.beep()
            return
        }
        result = WorktreeMergeRequest(
            commitMessage: msg,
            commitDirtyWorktreeFirst: autoCommitCheckbox.state == .on,
            deleteBranchAfterMerge: deleteBranchCheckbox.state == .on
        )
        NSApp.stopModal()
    }

    func refreshTheme() {
        rootView.refreshTheme()
        titleLabel.textColor = HTColors.textPrimary
        summaryLabel.textColor = HTColors.textSecondary
        dirtyWarningLabel.textColor = HTColors.signalAttention
        wtChip.refreshTheme()
        cancelButton.refreshTheme()
        mergeButton.refreshTheme()
    }
}
