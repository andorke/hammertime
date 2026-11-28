import AppKit
import PhasmCore

enum DiffViewMode: Int {
    case unified = 0
    case sideBySide = 1
}

@MainActor
final class DiffContentView: NSView {
    var onStageHunk: ((GitFileDiff, Int) -> Void)?
    var onUnstageHunk: ((GitFileDiff, Int) -> Void)?
    var onRevertHunk: ((GitFileDiff, Int) -> Void)?
    var onOpenFileAtLine: ((URL, Int) -> Void)?

    private let headerBar = NSView()
    private let headerSeparator = PhasmHairlineView(orientation: .horizontal)
    private let headerLabel = NSTextField(labelWithString: "")
    private let hunkIndicatorLabel = NSTextField(labelWithString: "0/0")
    private let prevButton = PhasmHoverButton(
        symbolName: "chevron.left",
        lucideName: "chevron-left",
        iconSize: 13,
        pointSize: 11.5,
        weight: .medium,
        cornerRadius: PhasmRadius.s,
        toolTip: "Previous Change (Shift+F7)"
    )
    private let nextButton = PhasmHoverButton(
        symbolName: "chevron.right",
        lucideName: "chevron-right",
        iconSize: 13,
        pointSize: 11.5,
        weight: .medium,
        cornerRadius: PhasmRadius.s,
        toolTip: "Next Change (F7)"
    )
    private let openFileButton = PhasmPillButton(
        title: "Open",
        symbolName: "arrow.up.right.square",
        lucideName: "external-link",
        iconSize: 12,
        symbolPointSize: 11,
        fontSize: 11.5,
        cornerRadius: PhasmRadius.s,
        horizontalPadding: 8,
        verticalPadding: 3,
        toolTip: "Open File at Selected Hunk"
    )
    private let modeControl = DiffModeSegmentedControl()

    private let scrollView = NSScrollView()
    private let stackView = NSStackView()
    private let emptyLabel = NSTextField(labelWithString: "No diff hunks")

    private var viewMode: DiffViewMode = .unified
    private var selectedHunkIndex: Int = 0
    private var hunkCards: [DiffHunkCardView] = []

    private var currentTabID: UUID?
    private var currentFileURL: URL?
    private var currentFileName: String = ""
    private var currentDiff: GitFileDiff?
    private var currentStaged: Bool = false
    private var currentIsUntracked: Bool = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true

        headerBar.wantsLayer = true
        headerBar.translatesAutoresizingMaskIntoConstraints = false

        headerLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
        headerLabel.textColor = PhasmColors.textPrimary
        headerLabel.lineBreakMode = .byTruncatingMiddle
        headerLabel.translatesAutoresizingMaskIntoConstraints = false
        headerLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        hunkIndicatorLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        hunkIndicatorLabel.textColor = PhasmColors.textSecondary
        hunkIndicatorLabel.translatesAutoresizingMaskIntoConstraints = false
        hunkIndicatorLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        prevButton.target = self
        prevButton.action = #selector(prevTapped)

        nextButton.target = self
        nextButton.action = #selector(nextTapped)

        openFileButton.target = self
        openFileButton.action = #selector(openFileTapped)

        modeControl.selectedMode = viewMode
        modeControl.onModeChanged = { [weak self] mode in
            guard let self, self.viewMode != mode else { return }
            self.viewMode = mode
            self.renderCurrentDiff()
        }

        let controlsStack = NSStackView(views: [
            hunkIndicatorLabel,
            prevButton,
            nextButton,
            openFileButton,
            modeControl,
        ])
        controlsStack.orientation = .horizontal
        controlsStack.alignment = .centerY
        controlsStack.spacing = 6
        controlsStack.translatesAutoresizingMaskIntoConstraints = false
        controlsStack.setContentCompressionResistancePriority(.required, for: .horizontal)
        controlsStack.setContentHuggingPriority(.required, for: .horizontal)

        headerBar.addSubview(headerLabel)
        headerBar.addSubview(controlsStack)

        stackView.orientation = .vertical
        stackView.alignment = .leading
        stackView.spacing = PhasmSpacing.sm
        stackView.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 16, right: 12)
        stackView.translatesAutoresizingMaskIntoConstraints = false

        let documentView = FlippedDocumentView()
        documentView.translatesAutoresizingMaskIntoConstraints = false
        documentView.addSubview(stackView)

        scrollView.documentView = documentView
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = true
        scrollView.backgroundColor = PhasmColors.mainBackground
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        emptyLabel.font = .systemFont(ofSize: 12.5, weight: .regular)
        emptyLabel.textColor = PhasmColors.textSecondary
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        addSubview(headerBar)
        addSubview(headerSeparator)
        addSubview(scrollView)
        addSubview(emptyLabel)

        NSLayoutConstraint.activate([
            headerBar.topAnchor.constraint(equalTo: topAnchor),
            headerBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            headerBar.trailingAnchor.constraint(equalTo: trailingAnchor),
            headerBar.heightAnchor.constraint(equalToConstant: 36),

            headerLabel.leadingAnchor.constraint(equalTo: headerBar.leadingAnchor, constant: PhasmSpacing.sm),
            headerLabel.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),

            controlsStack.leadingAnchor.constraint(greaterThanOrEqualTo: headerLabel.trailingAnchor, constant: PhasmSpacing.s),
            controlsStack.trailingAnchor.constraint(equalTo: headerBar.trailingAnchor, constant: -PhasmSpacing.sm),
            controlsStack.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),

            prevButton.widthAnchor.constraint(equalToConstant: 24),
            prevButton.heightAnchor.constraint(equalToConstant: 24),
            nextButton.widthAnchor.constraint(equalToConstant: 24),
            nextButton.heightAnchor.constraint(equalToConstant: 24),

            headerSeparator.topAnchor.constraint(equalTo: headerBar.bottomAnchor),
            headerSeparator.leadingAnchor.constraint(equalTo: leadingAnchor),
            headerSeparator.trailingAnchor.constraint(equalTo: trailingAnchor),

            scrollView.topAnchor.constraint(equalTo: headerSeparator.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),

            stackView.topAnchor.constraint(equalTo: documentView.topAnchor),
            stackView.leadingAnchor.constraint(equalTo: documentView.leadingAnchor),
            stackView.trailingAnchor.constraint(equalTo: documentView.trailingAnchor),
            stackView.bottomAnchor.constraint(equalTo: documentView.bottomAnchor),
            documentView.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),

            emptyLabel.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
        ])

        applyAppearance()
        updateNavigationControls()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    private func applyAppearance() {
        layer?.backgroundColor = PhasmColors.mainBackground.resolvedCGColor(in: self)
        headerBar.layer?.backgroundColor = PhasmColors.mainBackground.resolvedCGColor(in: headerBar)
        scrollView.backgroundColor = PhasmColors.mainBackground
    }

    func update(
        tabID: UUID,
        fileURL: URL,
        fileName: String,
        diff: GitFileDiff?,
        staged: Bool,
        isUntracked: Bool
    ) {
        let isNewTab = currentTabID != tabID
        currentTabID = tabID
        currentFileURL = fileURL
        currentFileName = fileName
        currentDiff = diff
        currentStaged = staged
        currentIsUntracked = isUntracked

        if isNewTab {
            selectedHunkIndex = 0
        }

        renderCurrentDiff()
    }

    var hunkProgress: (current: Int, total: Int)? {
        guard let count = currentDiff?.hunks.count, count > 0 else { return nil }
        return (selectedHunkIndex + 1, count)
    }

    func selectNextHunk() {
        guard !hunkCards.isEmpty else { return }
        selectedHunkIndex = min(selectedHunkIndex + 1, hunkCards.count - 1)
        updateSelectionState(scrollToActive: true)
    }

    func selectPreviousHunk() {
        guard !hunkCards.isEmpty else { return }
        selectedHunkIndex = max(selectedHunkIndex - 1, 0)
        updateSelectionState(scrollToActive: true)
    }

    private func renderCurrentDiff() {
        let modeTitle = currentStaged ? "Staged" : (currentIsUntracked ? "Untracked" : "Unstaged")
        headerLabel.stringValue = "\(currentFileName) — \(modeTitle)"

        stackView.arrangedSubviews.forEach {
            stackView.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        hunkCards.removeAll()

        guard let diff = currentDiff, !diff.hunks.isEmpty else {
            selectedHunkIndex = 0
            emptyLabel.isHidden = false
            updateNavigationControls()
            return
        }

        emptyLabel.isHidden = true
        selectedHunkIndex = min(max(0, selectedHunkIndex), diff.hunks.count - 1)

        for (index, hunk) in diff.hunks.enumerated() {
            let card = DiffHunkCardView(
                hunk: hunk,
                staged: currentStaged,
                isUntracked: currentIsUntracked,
                viewMode: viewMode,
                isSelected: index == selectedHunkIndex,
                onSelect: { [weak self] in
                    self?.selectHunk(at: index)
                },
                onStage: { [weak self] in self?.onStageHunk?(diff, index) },
                onUnstage: { [weak self] in self?.onUnstageHunk?(diff, index) },
                onRevert: { [weak self] in self?.onRevertHunk?(diff, index) }
            )
            card.translatesAutoresizingMaskIntoConstraints = false
            stackView.addArrangedSubview(card)
            hunkCards.append(card)
            card.widthAnchor.constraint(equalTo: stackView.widthAnchor, constant: -24).isActive = true
        }

        updateNavigationControls()
    }

    private func selectHunk(at index: Int) {
        guard hunkCards.indices.contains(index) else { return }
        selectedHunkIndex = index
        updateSelectionState(scrollToActive: false)
    }

    private func updateSelectionState(scrollToActive: Bool) {
        for (index, card) in hunkCards.enumerated() {
            card.setSelected(index == selectedHunkIndex)
        }
        updateNavigationControls()

        if scrollToActive, hunkCards.indices.contains(selectedHunkIndex) {
            scrollView.layoutSubtreeIfNeeded()
            let card = hunkCards[selectedHunkIndex]
            stackView.scrollToVisible(card.frame.insetBy(dx: 0, dy: -8))
        }
    }

    private func updateNavigationControls() {
        let count = currentDiff?.hunks.count ?? 0
        if count > 0 {
            hunkIndicatorLabel.stringValue = "\(selectedHunkIndex + 1)/\(count)"
            prevButton.isEnabled = selectedHunkIndex > 0
            nextButton.isEnabled = selectedHunkIndex + 1 < count
        } else {
            hunkIndicatorLabel.stringValue = "0/0"
            prevButton.isEnabled = false
            nextButton.isEnabled = false
        }
        openFileButton.isEnabled = currentFileURL != nil
    }

    @objc private func prevTapped() {
        selectPreviousHunk()
    }

    @objc private func nextTapped() {
        selectNextHunk()
    }

    @objc private func openFileTapped() {
        guard let url = currentFileURL else { return }
        let targetLine: Int
        if let hunks = currentDiff?.hunks, hunks.indices.contains(selectedHunkIndex) {
            targetLine = max(1, hunks[selectedHunkIndex].newStart)
        } else {
            targetLine = 1
        }
        onOpenFileAtLine?(url, targetLine)
    }
}

@MainActor
private final class DiffModeSegmentedControl: NSView {
    var onModeChanged: ((DiffViewMode) -> Void)?
    var selectedMode: DiffViewMode = .unified {
        didSet { updateSelection() }
    }

    private let unifiedButton = PhasmHoverButton(
        title: "Unified",
        cornerRadius: PhasmRadius.xs,
        toolTip: "Unified Diff"
    )
    private let sideButton = PhasmHoverButton(
        title: "Side",
        cornerRadius: PhasmRadius.xs,
        toolTip: "Side-by-Side Diff"
    )

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = PhasmRadius.s
        layer?.borderWidth = 1
        translatesAutoresizingMaskIntoConstraints = false

        for button in [unifiedButton, sideButton] {
            button.font = .systemFont(ofSize: 11.5, weight: .medium)
            button.target = self
        }
        unifiedButton.action = #selector(unifiedTapped)
        sideButton.action = #selector(sideTapped)

        addSubview(unifiedButton)
        addSubview(sideButton)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 24),

            unifiedButton.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            unifiedButton.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
            unifiedButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            unifiedButton.widthAnchor.constraint(equalToConstant: 56),

            sideButton.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            sideButton.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
            sideButton.leadingAnchor.constraint(equalTo: unifiedButton.trailingAnchor, constant: 2),
            sideButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            sideButton.widthAnchor.constraint(equalToConstant: 44),
        ])

        applyAppearance()
        updateSelection()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    private func applyAppearance() {
        layer?.backgroundColor = PhasmColors.pillFill.resolvedCGColor(in: self)
        layer?.borderColor = PhasmColors.pillBorder.resolvedCGColor(in: self)
    }

    private func updateSelection() {
        unifiedButton.isActiveState = selectedMode == .unified
        sideButton.isActiveState = selectedMode == .sideBySide
    }

    @objc private func unifiedTapped() {
        selectedMode = .unified
        onModeChanged?(.unified)
    }

    @objc private func sideTapped() {
        selectedMode = .sideBySide
        onModeChanged?(.sideBySide)
    }
}

@MainActor
private final class FlippedDocumentView: NSView {
    override var isFlipped: Bool { true }
}

@MainActor
private final class DiffHunkCardView: NSView {
    private let headerBar = NSView()
    private let headerSeparator = PhasmHairlineView(orientation: .horizontal)
    private let onSelect: () -> Void
    private let onStage: () -> Void
    private let onUnstage: () -> Void
    private let onRevert: () -> Void
    private var isSelected: Bool

    init(
        hunk: GitDiffHunk,
        staged: Bool,
        isUntracked: Bool,
        viewMode: DiffViewMode,
        isSelected: Bool,
        onSelect: @escaping () -> Void,
        onStage: @escaping () -> Void,
        onUnstage: @escaping () -> Void,
        onRevert: @escaping () -> Void
    ) {
        self.isSelected = isSelected
        self.onSelect = onSelect
        self.onStage = onStage
        self.onUnstage = onUnstage
        self.onRevert = onRevert
        super.init(frame: .zero)

        wantsLayer = true
        layer?.cornerRadius = PhasmRadius.m
        layer?.masksToBounds = true

        headerBar.wantsLayer = true
        headerBar.translatesAutoresizingMaskIntoConstraints = false

        let hunkTitle = NSTextField(labelWithString: hunk.header)
        hunkTitle.font = .monospacedSystemFont(ofSize: 11, weight: .medium)
        hunkTitle.textColor = PhasmColors.textSecondary
        hunkTitle.lineBreakMode = .byTruncatingTail
        hunkTitle.translatesAutoresizingMaskIntoConstraints = false
        hunkTitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        headerBar.addSubview(hunkTitle)

        var trailingAnchorTarget = headerBar.trailingAnchor
        var trailingSpacing: CGFloat = -8

        if !isUntracked {
            if staged {
                let unstageButton = PhasmPillButton(
                    title: "Unstage Hunk",
                    fontSize: 11,
                    cornerRadius: PhasmRadius.s,
                    horizontalPadding: 8,
                    verticalPadding: 2
                )
                unstageButton.target = self
                unstageButton.action = #selector(unstageTapped)
                headerBar.addSubview(unstageButton)
                NSLayoutConstraint.activate([
                    unstageButton.trailingAnchor.constraint(equalTo: trailingAnchorTarget, constant: trailingSpacing),
                    unstageButton.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
                ])
                trailingAnchorTarget = unstageButton.leadingAnchor
                trailingSpacing = -6
            } else {
                let revertButton = PhasmPillButton(
                    title: "Revert Hunk",
                    fontSize: 11,
                    cornerRadius: PhasmRadius.s,
                    horizontalPadding: 8,
                    verticalPadding: 2
                )
                revertButton.target = self
                revertButton.action = #selector(revertTapped)

                let stageButton = PhasmPillButton(
                    title: "Stage Hunk",
                    fontSize: 11,
                    cornerRadius: PhasmRadius.s,
                    horizontalPadding: 8,
                    verticalPadding: 2
                )
                stageButton.target = self
                stageButton.action = #selector(stageTapped)

                headerBar.addSubview(revertButton)
                headerBar.addSubview(stageButton)
                NSLayoutConstraint.activate([
                    revertButton.trailingAnchor.constraint(equalTo: trailingAnchorTarget, constant: trailingSpacing),
                    revertButton.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
                    stageButton.trailingAnchor.constraint(equalTo: revertButton.leadingAnchor, constant: -6),
                    stageButton.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
                ])
                trailingAnchorTarget = stageButton.leadingAnchor
                trailingSpacing = -6
            }
        }

        let bodyView = Self.makeBodyView(for: hunk, viewMode: viewMode)

        addSubview(headerBar)
        addSubview(headerSeparator)
        addSubview(bodyView)

        NSLayoutConstraint.activate([
            headerBar.topAnchor.constraint(equalTo: topAnchor),
            headerBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            headerBar.trailingAnchor.constraint(equalTo: trailingAnchor),
            headerBar.heightAnchor.constraint(equalToConstant: 32),

            hunkTitle.leadingAnchor.constraint(equalTo: headerBar.leadingAnchor, constant: 10),
            hunkTitle.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchorTarget, constant: trailingSpacing),
            hunkTitle.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),

            headerSeparator.topAnchor.constraint(equalTo: headerBar.bottomAnchor),
            headerSeparator.leadingAnchor.constraint(equalTo: leadingAnchor),
            headerSeparator.trailingAnchor.constraint(equalTo: trailingAnchor),

            bodyView.topAnchor.constraint(equalTo: headerSeparator.bottomAnchor),
            bodyView.leadingAnchor.constraint(equalTo: leadingAnchor),
            bodyView.trailingAnchor.constraint(equalTo: trailingAnchor),
            bodyView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        applyCardAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func mouseDown(with event: NSEvent) {
        onSelect()
        super.mouseDown(with: event)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyCardAppearance()
    }

    func setSelected(_ selected: Bool) {
        guard isSelected != selected else { return }
        isSelected = selected
        applyCardAppearance()
    }

    private func applyCardAppearance() {
        layer?.backgroundColor = PhasmColors.elevatedSurface.resolvedCGColor(in: self)
        headerBar.layer?.backgroundColor = PhasmColors.elevatedSurface.resolvedCGColor(in: headerBar)
        layer?.borderWidth = 1
        let border = isSelected ? PhasmColors.focusBorder : PhasmColors.hairline
        layer?.borderColor = border.resolvedCGColor(in: self)
    }

    private static func makeBodyView(for hunk: GitDiffHunk, viewMode: DiffViewMode) -> NSView {
        switch viewMode {
        case .unified:
            let codeView = makeCodeTextView(wrapLines: true)
            let content = attributedUnifiedLines(for: hunk.lines)
            codeView.setDiffContent(text: content.text, rowBackgrounds: content.backgrounds)
            return codeView
        case .sideBySide:
            return makeSideBySideBodyView(rows: hunk.sideBySideRows())
        }
    }

    private static func makeSideBySideBodyView(rows: [GitSideBySideRow]) -> NSView {
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false

        let leftCodeView = makeCodeTextView(wrapLines: false)
        let leftContent = attributedSideColumn(rows: rows, isLeft: true)
        leftCodeView.setDiffContent(text: leftContent.text, rowBackgrounds: leftContent.backgrounds)

        let divider = PhasmHairlineView(orientation: .vertical)

        let rightCodeView = makeCodeTextView(wrapLines: false)
        let rightContent = attributedSideColumn(rows: rows, isLeft: false)
        rightCodeView.setDiffContent(text: rightContent.text, rowBackgrounds: rightContent.backgrounds)

        container.addSubview(leftCodeView)
        container.addSubview(divider)
        container.addSubview(rightCodeView)

        NSLayoutConstraint.activate([
            leftCodeView.topAnchor.constraint(equalTo: container.topAnchor),
            leftCodeView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            leftCodeView.bottomAnchor.constraint(equalTo: container.bottomAnchor),

            divider.topAnchor.constraint(equalTo: container.topAnchor),
            divider.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            divider.leadingAnchor.constraint(equalTo: leftCodeView.trailingAnchor),
            divider.widthAnchor.constraint(equalToConstant: 1),

            rightCodeView.topAnchor.constraint(equalTo: container.topAnchor),
            rightCodeView.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
            rightCodeView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            rightCodeView.bottomAnchor.constraint(equalTo: container.bottomAnchor),

            leftCodeView.widthAnchor.constraint(equalTo: rightCodeView.widthAnchor),
        ])

        return container
    }

    private static func makeCodeTextView(wrapLines: Bool) -> DiffCodeTextView {
        let codeView = DiffCodeTextView()
        codeView.isEditable = false
        codeView.isSelectable = true
        codeView.drawsBackground = false
        codeView.isVerticallyResizable = true
        codeView.isHorizontallyResizable = false
        codeView.textContainerInset = NSSize(width: 8, height: 6)
        codeView.textContainer?.widthTracksTextView = true
        codeView.textContainer?.lineBreakMode = wrapLines ? .byWordWrapping : .byTruncatingTail
        codeView.translatesAutoresizingMaskIntoConstraints = false
        codeView.setContentCompressionResistancePriority(.required, for: .vertical)
        codeView.setContentHuggingPriority(.defaultHigh, for: .vertical)
        return codeView
    }

    private static func attributedUnifiedLines(
        for lines: [GitDiffLine]
    ) -> (text: NSAttributedString, backgrounds: [NSColor]) {
        let result = NSMutableAttributedString()
        var backgrounds: [NSColor] = []
        let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)

        for (index, line) in lines.enumerated() {
            let oldStr = line.oldLineNumber.map { String(format: "%4d", $0) } ?? "    "
            let newStr = line.newLineNumber.map { String(format: "%4d", $0) } ?? "    "
            let marker: String
            let bgColor: NSColor

            switch line.kind {
            case .context:
                marker = " "
                bgColor = .clear
            case .added:
                marker = "+"
                bgColor = PhasmColors.gitAdded.withAlphaComponent(0.12)
            case .deleted:
                marker = "-"
                bgColor = PhasmColors.gitDeleted.withAlphaComponent(0.12)
            }

            let suffix = index + 1 < lines.count ? "\n" : ""
            let formatted = "\(oldStr) \(newStr) \(marker)\(line.content)\(suffix)"
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: PhasmColors.textPrimary,
            ]
            result.append(NSAttributedString(string: formatted, attributes: attrs))
            backgrounds.append(bgColor)
        }

        return (result, backgrounds)
    }

    private static func attributedSideColumn(
        rows: [GitSideBySideRow],
        isLeft: Bool
    ) -> (text: NSAttributedString, backgrounds: [NSColor]) {
        let result = NSMutableAttributedString()
        var backgrounds: [NSColor] = []
        let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail

        for (index, row) in rows.enumerated() {
            let line = isLeft ? row.left : row.right
            let suffix = index + 1 < rows.count ? "\n" : ""

            if let line {
                let lineNumber = isLeft ? line.oldLineNumber : line.newLineNumber
                let numStr = lineNumber.map { String(format: "%4d", $0) } ?? "    "
                let marker: String
                let bgColor: NSColor

                switch line.kind {
                case .context:
                    marker = " "
                    bgColor = .clear
                case .added:
                    marker = "+"
                    bgColor = PhasmColors.gitAdded.withAlphaComponent(0.12)
                case .deleted:
                    marker = "-"
                    bgColor = PhasmColors.gitDeleted.withAlphaComponent(0.12)
                }

                let formatted = "\(numStr) \(marker)\(line.content)\(suffix)"
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: font,
                    .foregroundColor: PhasmColors.textPrimary,
                    .paragraphStyle: paragraph,
                ]
                result.append(NSAttributedString(string: formatted, attributes: attrs))
                backgrounds.append(bgColor)
            } else {
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: font,
                    .foregroundColor: PhasmColors.textTertiary,
                    .paragraphStyle: paragraph,
                ]
                result.append(NSAttributedString(string: "     \(suffix)", attributes: attrs))
                backgrounds.append(PhasmColors.rowHover)
            }
        }

        return (result, backgrounds)
    }

    @objc private func stageTapped() {
        onStage()
    }

    @objc private func unstageTapped() {
        onUnstage()
    }

    @objc private func revertTapped() {
        onRevert()
    }
}

@MainActor
private final class DiffCodeTextView: NSTextView {
    var rowBackgrounds: [NSColor] = []

    override var intrinsicContentSize: NSSize {
        guard let layoutManager, let textContainer else {
            return NSSize(width: NSView.noIntrinsicMetric, height: 20)
        }
        layoutManager.ensureLayout(for: textContainer)
        let usedHeight = layoutManager.usedRect(for: textContainer).height
        let height = max(20, ceil(usedHeight + textContainerInset.height * 2))
        return NSSize(width: NSView.noIntrinsicMetric, height: height)
    }

    override func setFrameSize(_ newSize: NSSize) {
        let previousWidth = bounds.width
        super.setFrameSize(newSize)
        if abs(newSize.width - previousWidth) > 0.01 {
            invalidateIntrinsicContentSize()
        }
    }

    override func didChangeText() {
        super.didChangeText()
        invalidateIntrinsicContentSize()
    }

    func setDiffContent(text: NSAttributedString, rowBackgrounds: [NSColor]) {
        self.rowBackgrounds = rowBackgrounds
        textStorage?.setAttributedString(text)
        invalidateIntrinsicContentSize()
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard !rowBackgrounds.isEmpty,
              let layoutManager,
              let textContainer
        else { return }

        let inset = textContainerInset
        let fullGlyphRange = layoutManager.glyphRange(for: textContainer)
        guard fullGlyphRange.length > 0 else { return }

        let storage = textStorage?.string as NSString?
        var currentLineIndex = 0
        var lastCharIndex = 0

        layoutManager.enumerateLineFragments(forGlyphRange: fullGlyphRange) { lineRect, _, _, glyphRange, _ in
            let charRange = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
            if let storage, charRange.location > lastCharIndex {
                let delta = storage.substring(with: NSRange(location: lastCharIndex, length: charRange.location - lastCharIndex))
                currentLineIndex += delta.filter { $0 == "\n" }.count
            }
            lastCharIndex = charRange.location

            if currentLineIndex < self.rowBackgrounds.count {
                let color = self.rowBackgrounds[currentLineIndex]
                if color != .clear {
                    let fillRect = NSRect(
                        x: 0,
                        y: lineRect.origin.y + inset.height,
                        width: self.bounds.width,
                        height: lineRect.height
                    )
                    if fillRect.intersects(rect) {
                        color.setFill()
                        fillRect.fill()
                    }
                }
            }
        }
    }
}
