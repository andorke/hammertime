import AppKit
import HammertimeCore

/// Right vertical split (`0.7 / 0.3` per Android Studio `MainFrame.java`):
/// Top: Changed files tree/flat list (supports single & multi-commit aggregation).
/// Bottom: Commit Details panel (message with clickable SHA links, author/committer, hash copy, refs, Contained in branches).
@MainActor
final class GitLogInspectorViewController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSTextViewDelegate, HTThemeRefreshable {
    var onSelectFile: ((GitLogChangedFile) -> Void)?
    var onNavigateToHash: ((String) -> Void)?

    private let splitView = HTSplitView()

    // Top pane: changed files
    private let filesPane = NSView()
    private let filesHeader = NSView()
    private let filesTitleLabel = NSTextField(labelWithString: "Changed Files")
    private let groupToggleButton = HTHoverButton(symbolName: "folder", toolTip: "Group changed files by directory")
    private let filesSeparator = HTHairlineView(orientation: .horizontal)
    private let filesScroll = NSScrollView()
    private let filesOutline = NSOutlineView()
    private let filesEmptyLabel = NSTextField(labelWithString: "Select a commit to view changes")

    // Bottom pane: commit details
    private let detailsPane = NSView()
    private let detailsScroll = NSScrollView()
    private let detailsStack = NSStackView()
    private let messageTextView = NSTextView()
    private let metaLabel = NSTextField(wrappingLabelWithString: "")
    private let hashRow = NSStackView()
    private let hashLabel = NSTextField(labelWithString: "")
    private let copyHashButton = HTPillButton(title: "Copy", fontSize: 10.5, cornerRadius: 4, horizontalPadding: 6, verticalPadding: 1)
    private let refsLabel = NSTextField(wrappingLabelWithString: "")
    private let containingBranchesButton = NSButton(title: "", target: nil, action: nil)
    private let containingBranchesText = NSTextField(wrappingLabelWithString: "")

    private var groupFilesByDirectory = true
    private var currentFiles: [GitLogChangedFile] = []
    private var currentDetails: GitLogCommitDetails?
    private var currentSelectedHashes: [String] = []
    private var currentContainingBranches: [String] = []
    private var isContainingExpanded = false
    private var hasAppliedInitialSplit = false

    private final class FileTreeNode: NSObject {
        let id: String
        let title: String
        let file: GitLogChangedFile?
        var children: [FileTreeNode]

        var isFolder: Bool { file == nil }

        init(id: String, title: String, file: GitLogChangedFile? = nil, children: [FileTreeNode] = []) {
            self.id = id
            self.title = title
            self.file = file
            self.children = children
        }
    }

    private var fileRootNodes: [FileTreeNode] = []

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 320))
        root.wantsLayer = true
        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        setupFilesPane()
        setupDetailsPane()

        splitView.translatesAutoresizingMaskIntoConstraints = false
        splitView.isVertical = false
        splitView.dividerStyle = .thin
        splitView.addArrangedSubview(filesPane)
        splitView.addArrangedSubview(detailsPane)

        view.addSubview(splitView)
        NSLayoutConstraint.activate([
            splitView.topAnchor.constraint(equalTo: view.topAnchor),
            splitView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            splitView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            splitView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        refreshTheme()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        if !hasAppliedInitialSplit && splitView.bounds.height > 80 {
            hasAppliedInitialSplit = true
            splitView.setPosition(splitView.bounds.height * 0.62, ofDividerAt: 0)
        }
    }

    private func setupFilesPane() {
        filesPane.wantsLayer = true
        filesHeader.translatesAutoresizingMaskIntoConstraints = false
        filesTitleLabel.font = HTTypography.sectionHeader
        filesTitleLabel.translatesAutoresizingMaskIntoConstraints = false

        groupToggleButton.translatesAutoresizingMaskIntoConstraints = false
        groupToggleButton.isActiveState = groupFilesByDirectory
        groupToggleButton.target = self
        groupToggleButton.action = #selector(toggleGroupFiles)

        filesHeader.addSubview(filesTitleLabel)
        filesHeader.addSubview(groupToggleButton)

        filesSeparator.translatesAutoresizingMaskIntoConstraints = false

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("ChangedFileCol"))
        col.resizingMask = .autoresizingMask
        filesOutline.addTableColumn(col)
        filesOutline.outlineTableColumn = col
        filesOutline.headerView = nil
        filesOutline.rowHeight = 22
        filesOutline.backgroundColor = .clear
        filesOutline.indentationPerLevel = 12
        filesOutline.dataSource = self
        filesOutline.delegate = self
        filesOutline.target = self
        filesOutline.action = #selector(fileClicked)
        filesOutline.doubleAction = #selector(fileClicked)
        filesOutline.setDraggingSourceOperationMask([.copy], forLocal: true)

        filesScroll.translatesAutoresizingMaskIntoConstraints = false
        filesScroll.drawsBackground = false
        filesScroll.hasVerticalScroller = true
        filesScroll.autohidesScrollers = true
        filesScroll.borderType = .noBorder
        filesScroll.documentView = filesOutline

        filesEmptyLabel.translatesAutoresizingMaskIntoConstraints = false
        filesEmptyLabel.font = HTTypography.caption
        filesEmptyLabel.alignment = .center

        filesPane.addSubview(filesHeader)
        filesPane.addSubview(filesSeparator)
        filesPane.addSubview(filesScroll)
        filesPane.addSubview(filesEmptyLabel)

        NSLayoutConstraint.activate([
            filesHeader.topAnchor.constraint(equalTo: filesPane.topAnchor),
            filesHeader.leadingAnchor.constraint(equalTo: filesPane.leadingAnchor),
            filesHeader.trailingAnchor.constraint(equalTo: filesPane.trailingAnchor),
            filesHeader.heightAnchor.constraint(equalToConstant: 28),

            filesTitleLabel.leadingAnchor.constraint(equalTo: filesHeader.leadingAnchor, constant: 10),
            filesTitleLabel.centerYAnchor.constraint(equalTo: filesHeader.centerYAnchor),

            groupToggleButton.trailingAnchor.constraint(equalTo: filesHeader.trailingAnchor, constant: -6),
            groupToggleButton.centerYAnchor.constraint(equalTo: filesHeader.centerYAnchor),
            groupToggleButton.widthAnchor.constraint(equalToConstant: 22),
            groupToggleButton.heightAnchor.constraint(equalToConstant: 22),

            filesSeparator.topAnchor.constraint(equalTo: filesHeader.bottomAnchor),
            filesSeparator.leadingAnchor.constraint(equalTo: filesPane.leadingAnchor),
            filesSeparator.trailingAnchor.constraint(equalTo: filesPane.trailingAnchor),

            filesScroll.topAnchor.constraint(equalTo: filesSeparator.bottomAnchor),
            filesScroll.leadingAnchor.constraint(equalTo: filesPane.leadingAnchor),
            filesScroll.trailingAnchor.constraint(equalTo: filesPane.trailingAnchor),
            filesScroll.bottomAnchor.constraint(equalTo: filesPane.bottomAnchor),

            filesEmptyLabel.centerXAnchor.constraint(equalTo: filesScroll.centerXAnchor),
            filesEmptyLabel.centerYAnchor.constraint(equalTo: filesScroll.centerYAnchor),
            filesEmptyLabel.leadingAnchor.constraint(greaterThanOrEqualTo: filesPane.leadingAnchor, constant: 12),
            filesEmptyLabel.trailingAnchor.constraint(lessThanOrEqualTo: filesPane.trailingAnchor, constant: -12),
        ])
    }

    private func setupDetailsPane() {
        detailsPane.wantsLayer = true

        detailsStack.orientation = .vertical
        detailsStack.alignment = .leading
        detailsStack.spacing = 6
        detailsStack.edgeInsets = NSEdgeInsets(top: 8, left: 10, bottom: 8, right: 10)
        detailsStack.translatesAutoresizingMaskIntoConstraints = false

        messageTextView.isEditable = false
        messageTextView.isSelectable = true
        messageTextView.drawsBackground = false
        messageTextView.textContainerInset = .zero
        messageTextView.textContainer?.lineFragmentPadding = 0
        messageTextView.isVerticallyResizable = true
        messageTextView.isHorizontallyResizable = false
        messageTextView.autoresizingMask = [.width]
        messageTextView.delegate = self
        messageTextView.translatesAutoresizingMaskIntoConstraints = false

        metaLabel.font = HTTypography.caption
        metaLabel.isSelectable = true
        metaLabel.translatesAutoresizingMaskIntoConstraints = false

        hashLabel.font = HTTypography.monoCaption
        hashLabel.isSelectable = true
        copyHashButton.target = self
        copyHashButton.action = #selector(copyHashTapped)

        hashRow.orientation = .horizontal
        hashRow.alignment = .centerY
        hashRow.spacing = 6
        hashRow.addArrangedSubview(hashLabel)
        hashRow.addArrangedSubview(copyHashButton)
        hashRow.translatesAutoresizingMaskIntoConstraints = false

        refsLabel.font = HTTypography.micro
        refsLabel.isSelectable = true
        refsLabel.translatesAutoresizingMaskIntoConstraints = false

        containingBranchesButton.isBordered = false
        containingBranchesButton.bezelStyle = .inline
        containingBranchesButton.font = HTTypography.micro
        containingBranchesButton.target = self
        containingBranchesButton.action = #selector(toggleContainingBranches)
        containingBranchesButton.translatesAutoresizingMaskIntoConstraints = false

        containingBranchesText.font = HTTypography.monoCaption
        containingBranchesText.isSelectable = true
        containingBranchesText.isHidden = true
        containingBranchesText.translatesAutoresizingMaskIntoConstraints = false

        detailsStack.addArrangedSubview(messageTextView)
        detailsStack.addArrangedSubview(hashRow)
        detailsStack.addArrangedSubview(metaLabel)
        detailsStack.addArrangedSubview(refsLabel)
        detailsStack.addArrangedSubview(containingBranchesButton)
        detailsStack.addArrangedSubview(containingBranchesText)

        let clipDoc = FlippedContainerView()
        clipDoc.translatesAutoresizingMaskIntoConstraints = false
        clipDoc.addSubview(detailsStack)

        detailsScroll.translatesAutoresizingMaskIntoConstraints = false
        detailsScroll.drawsBackground = false
        detailsScroll.hasVerticalScroller = true
        detailsScroll.autohidesScrollers = true
        detailsScroll.borderType = .noBorder
        detailsScroll.documentView = clipDoc

        detailsPane.addSubview(detailsScroll)

        NSLayoutConstraint.activate([
            detailsScroll.topAnchor.constraint(equalTo: detailsPane.topAnchor),
            detailsScroll.leadingAnchor.constraint(equalTo: detailsPane.leadingAnchor),
            detailsScroll.trailingAnchor.constraint(equalTo: detailsPane.trailingAnchor),
            detailsScroll.bottomAnchor.constraint(equalTo: detailsPane.bottomAnchor),

            clipDoc.topAnchor.constraint(equalTo: detailsScroll.contentView.topAnchor),
            clipDoc.leadingAnchor.constraint(equalTo: detailsScroll.contentView.leadingAnchor),
            clipDoc.trailingAnchor.constraint(equalTo: detailsScroll.contentView.trailingAnchor),

            detailsStack.topAnchor.constraint(equalTo: clipDoc.topAnchor),
            detailsStack.leadingAnchor.constraint(equalTo: clipDoc.leadingAnchor),
            detailsStack.trailingAnchor.constraint(equalTo: clipDoc.trailingAnchor),
            detailsStack.bottomAnchor.constraint(equalTo: clipDoc.bottomAnchor),

            messageTextView.widthAnchor.constraint(equalTo: detailsStack.widthAnchor, constant: -20),
            metaLabel.widthAnchor.constraint(equalTo: detailsStack.widthAnchor, constant: -20),
            refsLabel.widthAnchor.constraint(equalTo: detailsStack.widthAnchor, constant: -20),
            containingBranchesText.widthAnchor.constraint(equalTo: detailsStack.widthAnchor, constant: -20),
        ])
    }

    func showEmpty(message: String = "Select a commit to view changes") {
        currentFiles = []
        currentDetails = nil
        currentSelectedHashes = []
        currentContainingBranches = []
        filesTitleLabel.stringValue = "Changed Files"
        filesEmptyLabel.stringValue = message
        filesEmptyLabel.isHidden = false
        fileRootNodes = []
        filesOutline.reloadData()

        messageTextView.textStorage?.setAttributedString(NSAttributedString(string: ""))
        hashLabel.stringValue = ""
        copyHashButton.isHidden = true
        metaLabel.stringValue = ""
        refsLabel.stringValue = ""
        containingBranchesButton.isHidden = true
        containingBranchesText.isHidden = true
    }

    func showLoading(commitCount: Int) {
        filesTitleLabel.stringValue = commitCount > 1 ? "Changes (\(commitCount) commits)…" : "Loading changes…"
        filesEmptyLabel.stringValue = "Loading…"
        filesEmptyLabel.isHidden = false
        fileRootNodes = []
        filesOutline.reloadData()
    }

    func showSingleCommit(
        details: GitLogCommitDetails,
        refs: [GitLogRef],
        containingBranches: [String]
    ) {
        currentDetails = details
        currentSelectedHashes = [details.hash]
        currentFiles = details.files
        currentContainingBranches = containingBranches
        isContainingExpanded = false

        filesTitleLabel.stringValue = "Changed Files (\(details.files.count))"
        filesEmptyLabel.isHidden = !details.files.isEmpty
        if details.files.isEmpty {
            filesEmptyLabel.stringValue = "No file changes in this commit"
        }
        rebuildFileTree()
        renderDetails(details: details, refs: refs, containingBranches: containingBranches)
    }

    func showMultiCommit(hashes: [String], files: [GitLogChangedFile]) {
        currentDetails = nil
        currentSelectedHashes = hashes
        currentFiles = files
        currentContainingBranches = []

        filesTitleLabel.stringValue = "\(hashes.count) commits · \(files.count) files"
        filesEmptyLabel.isHidden = !files.isEmpty
        if files.isEmpty {
            filesEmptyLabel.stringValue = "No file changes across selected commits"
        }
        rebuildFileTree()

        let msg = "\(hashes.count) commits selected\n" + hashes.prefix(8).map { String($0.prefix(7)) }.joined(separator: ", ")
        messageTextView.textStorage?.setAttributedString(
            NSAttributedString(string: msg, attributes: [
                .font: HTTypography.control,
                .foregroundColor: HTColors.textPrimary,
            ])
        )
        hashLabel.stringValue = hashes.count == 2 ? "Compare 2 revisions" : "\(hashes.count) revisions"
        copyHashButton.isHidden = true
        metaLabel.stringValue = "Click any file above to inspect its combined diff."
        refsLabel.stringValue = ""
        containingBranchesButton.isHidden = true
        containingBranchesText.isHidden = true
    }

    func setDetailsVisible(_ visible: Bool) {
        detailsPane.isHidden = !visible
        splitView.adjustSubviews()
    }

    func refreshTheme() {
        view.layer?.backgroundColor = HTColors.islandSurface.resolvedCGColor(in: view)
        filesPane.layer?.backgroundColor = HTColors.islandSurface.resolvedCGColor(in: filesPane)
        detailsPane.layer?.backgroundColor = HTColors.islandSurface.resolvedCGColor(in: detailsPane)
        filesTitleLabel.textColor = HTColors.textSecondary
        filesEmptyLabel.textColor = HTColors.textTertiary
        filesSeparator.refreshTheme()
        metaLabel.textColor = HTColors.textSecondary
        hashLabel.textColor = HTColors.textPrimary
        refsLabel.textColor = HTColors.textSecondary
        containingBranchesText.textColor = HTColors.textSecondary
        copyHashButton.refreshTheme()
        filesOutline.reloadData()
        if let details = currentDetails {
            renderDetails(details: details, refs: [], containingBranches: currentContainingBranches)
        }
    }

    private func renderDetails(
        details: GitLogCommitDetails,
        refs: [GitLogRef],
        containingBranches: [String]
    ) {
        let fullText = details.body.isEmpty ? details.subject : "\(details.subject)\n\n\(details.body)"
        let attributed = NSMutableAttributedString(
            string: fullText,
            attributes: [
                .font: HTTypography.control,
                .foregroundColor: HTColors.textPrimary,
            ]
        )
        let subjectLen = (details.subject as NSString).length
        attributed.addAttribute(.font, value: HTTypography.bodySemibold, range: NSRange(location: 0, length: subjectLen))

        // Linkify 7..40 char hex SHA tokens in body/subject
        if let shaRegex = try? NSRegularExpression(pattern: "\\b[0-9a-f]{7,40}\\b", options: []) {
            let nsFull = fullText as NSString
            let matches = shaRegex.matches(in: fullText, range: NSRange(location: 0, length: nsFull.length))
            for m in matches {
                let token = nsFull.substring(with: m.range)
                if let url = URL(string: "hammertime-commit://\(token)") {
                    attributed.addAttributes([
                        .link: url,
                        .foregroundColor: HTColors.accent,
                        .font: HTTypography.monoCaption,
                    ], range: m.range)
                }
            }
        }
        messageTextView.textStorage?.setAttributedString(attributed)
        messageTextView.linkTextAttributes = [
            .foregroundColor: HTColors.accent,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
            .cursor: NSCursor.pointingHand,
        ]

        hashLabel.stringValue = "Commit \(details.shortHash)"
        hashLabel.toolTip = details.hash
        copyHashButton.isHidden = false

        let df = DateFormatter()
        df.dateStyle = .medium
        df.timeStyle = .short
        let authorDate = df.string(from: Date(timeIntervalSince1970: TimeInterval(details.authorTimestamp)))
        var metaLines = ["Author: \(details.authorName) <\(details.authorEmail)> · \(authorDate)"]
        if details.committerName != details.authorName || details.committerEmail != details.authorEmail {
            let commitDate = df.string(from: Date(timeIntervalSince1970: TimeInterval(details.commitTimestamp)))
            metaLines.append("Committer: \(details.committerName) <\(details.committerEmail)> · \(commitDate)")
        }
        if !details.parentHashes.isEmpty {
            metaLines.append("Parents: \(details.parentHashes.map { String($0.prefix(7)) }.joined(separator: ", "))")
        }
        metaLabel.stringValue = metaLines.joined(separator: "\n")

        if !refs.isEmpty {
            refsLabel.stringValue = "Refs: " + refs.map(\.name).joined(separator: ", ")
            refsLabel.isHidden = false
        } else if refsLabel.stringValue.isEmpty {
            refsLabel.isHidden = true
        }

        if containingBranches.isEmpty {
            containingBranchesButton.isHidden = true
            containingBranchesText.isHidden = true
        } else {
            containingBranchesButton.isHidden = false
            updateContainingBranchesUI()
        }
    }

    private func updateContainingBranchesUI() {
        let chevron = isContainingExpanded ? "▾" : "▸"
        containingBranchesButton.title = "\(chevron) Contained in \(currentContainingBranches.count) branches"
        containingBranchesText.stringValue = currentContainingBranches.joined(separator: ", ")
        containingBranchesText.isHidden = !isContainingExpanded
    }

    @objc private func toggleContainingBranches() {
        isContainingExpanded.toggle()
        updateContainingBranchesUI()
    }

    @objc private func copyHashTapped() {
        guard let hash = currentDetails?.hash else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(hash, forType: .string)
    }

    @objc private func toggleGroupFiles() {
        groupFilesByDirectory.toggle()
        groupToggleButton.isActiveState = groupFilesByDirectory
        rebuildFileTree()
    }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        if let url = link as? URL, url.scheme == "hammertime-commit", let host = url.host {
            onNavigateToHash?(host)
            return true
        }
        return false
    }

    // MARK: - File Tree

    private func rebuildFileTree() {
        if !groupFilesByDirectory {
            fileRootNodes = currentFiles.map { file in
                FileTreeNode(id: file.id, title: file.path, file: file)
            }
            filesOutline.reloadData()
            return
        }

        final class DirBuilder {
            let name: String
            let path: String
            var dirs: [String: DirBuilder] = [:]
            var files: [GitLogChangedFile] = []

            init(name: String, path: String) {
                self.name = name
                self.path = path
            }

            func freeze() -> [FileTreeNode] {
                let dirNodes = dirs.values
                    .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                    .map { dir -> FileTreeNode in
                        FileTreeNode(id: "dir:\(dir.path)", title: dir.name, file: nil, children: dir.freeze())
                    }
                let fileNodes = files
                    .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
                    .map { file -> FileTreeNode in
                        let name = URL(fileURLWithPath: file.path).lastPathComponent
                        return FileTreeNode(id: file.id, title: name, file: file)
                    }
                return dirNodes + fileNodes
            }
        }

        let root = DirBuilder(name: "", path: "")
        for file in currentFiles {
            let comps = file.path.split(separator: "/").map(String.init)
            var cursor = root
            var pathSoFar = ""
            for dirPart in comps.dropLast() {
                pathSoFar = pathSoFar.isEmpty ? dirPart : "\(pathSoFar)/\(dirPart)"
                if let existing = cursor.dirs[dirPart] {
                    cursor = existing
                } else {
                    let next = DirBuilder(name: dirPart, path: pathSoFar)
                    cursor.dirs[dirPart] = next
                    cursor = next
                }
            }
            cursor.files.append(file)
        }

        fileRootNodes = root.freeze()
        filesOutline.reloadData()
        filesOutline.expandItem(nil, expandChildren: true)
    }

    @objc private func fileClicked() {
        let row = filesOutline.clickedRow >= 0 ? filesOutline.clickedRow : filesOutline.selectedRow
        guard row >= 0, let node = filesOutline.item(atRow: row) as? FileTreeNode, let file = node.file else {
            return
        }
        onSelectFile?(file)
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        if let node = item as? FileTreeNode {
            return node.children.count
        }
        return fileRootNodes.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        if let node = item as? FileTreeNode {
            return node.children[index]
        }
        return fileRootNodes[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let node = item as? FileTreeNode else { return false }
        return !node.children.isEmpty
    }

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> (any NSPasteboardWriting)? {
        guard let node = item as? FileTreeNode,
              let file = node.file,
              let commitHash = currentDetails?.hash ?? currentSelectedHashes.first else {
            return nil
        }
        let payload = GitCommitFileDragPayload(
            commitHash: commitHash,
            path: file.path,
            parentHash: currentDetails?.parentHashes.first
        )
        let pbItem = NSPasteboardItem()
        if let data = try? JSONEncoder().encode(payload) {
            pbItem.setData(data, forType: .hammertimeGitCommitFileDrag)
        }
        return pbItem
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        let row = filesOutline.selectedRow
        guard row >= 0, let node = filesOutline.item(atRow: row) as? FileTreeNode, let file = node.file else {
            return
        }
        onSelectFile?(file)
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? FileTreeNode else { return nil }
        let id = NSUserInterfaceItemIdentifier("ChangedFileCell")
        let cell = (outlineView.makeView(withIdentifier: id, owner: self) as? NSTableCellView) ?? {
            let v = NSTableCellView()
            v.identifier = id
            let badge = NSTextField(labelWithString: "")
            badge.translatesAutoresizingMaskIntoConstraints = false
            badge.font = HTTypography.monoBadge
            badge.alignment = .center
            badge.tag = 901
            let tf = NSTextField(labelWithString: "")
            tf.translatesAutoresizingMaskIntoConstraints = false
            tf.lineBreakMode = .byTruncatingMiddle
            v.addSubview(badge)
            v.addSubview(tf)
            v.textField = tf
            NSLayoutConstraint.activate([
                badge.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 4),
                badge.centerYAnchor.constraint(equalTo: v.centerYAnchor),
                badge.widthAnchor.constraint(equalToConstant: 16),
                tf.leadingAnchor.constraint(equalTo: badge.trailingAnchor, constant: 4),
                tf.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -4),
                tf.centerYAnchor.constraint(equalTo: v.centerYAnchor),
            ])
            return v
        }()

        let badge = cell.viewWithTag(901) as? NSTextField
        if let file = node.file {
            badge?.stringValue = file.statusCode
            badge?.textColor = statusColor(for: file.kind)
            if let old = file.originalPath, file.kind == .renamed {
                cell.textField?.stringValue = "\(node.title)  ← \(URL(fileURLWithPath: old).lastPathComponent)"
            } else {
                cell.textField?.stringValue = node.title
            }
            cell.textField?.font = HTTypography.control
            cell.textField?.textColor = HTColors.textPrimary
            cell.toolTip = file.path
        } else {
            badge?.stringValue = "▸"
            badge?.textColor = HTColors.textTertiary
            cell.textField?.stringValue = node.title
            cell.textField?.font = HTTypography.caption
            cell.textField?.textColor = HTColors.textSecondary
            cell.toolTip = nil
        }

        return cell
    }

    private func statusColor(for kind: GitFileChangeKind) -> NSColor {
        switch kind {
        case .added: return HTColors.gitAdded
        case .deleted: return HTColors.gitDeleted
        case .modified, .typeChanged: return HTColors.gitModified
        case .renamed, .copied: return HTColors.signalAttention
        case .unmerged: return HTColors.signalError
        case .untracked: return HTColors.textSecondary
        }
    }
}

private final class FlippedContainerView: NSView {
    override var isFlipped: Bool { true }
}
