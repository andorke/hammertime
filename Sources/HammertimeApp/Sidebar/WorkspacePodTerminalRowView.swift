import AppKit
import HammertimeCore

struct WorkspacePodTerminalRowModel: Equatable {
    let work: TerminalWorkItem
    let presentation: TerminalDisplayPresentation
    let slotBadge: StageTerminalSlotBadge?
    let isFocusedOnStage: Bool
    let showAgentStatus: Bool
    let isolationChipMode: HTIsolationChipView.IsolationMode?
    let isolationChipLabel: String?
    let canPromoteToWorktree: Bool
    let canMergeWorktree: Bool

    var isVisibleOnStage: Bool { slotBadge != nil }
}

@MainActor
final class WorkspacePodTerminalRowView: NSView, HTThemeRefreshable {
    var onSelect: (() -> Void)?
    var onSplit: (() -> Void)?
    var onClose: (() -> Void)?
    var onRename: (() -> Void)?
    var onClearManualTitle: (() -> Void)?
    var onPromoteToWorktree: (() -> Void)?
    var onMergeWorktree: (() -> Void)?

    private let focusBar = NSView()
    private let outerStack = NSStackView()
    private let mainRowContainer = NSView()
    private let topLineStack = NSStackView()
    private let statusDot = HTStatusDotView(status: .idle)
    private let titleLabel = TerminalRowPassthroughLabel(labelText: "")
    private let isolationSlot = NSStackView()
    private let slotBadgeLabel = TerminalRowPassthroughLabel(labelText: "")
    private let isolationChip = HTIsolationChipView(mode: .local)
    private let subagentChevronButton = HTHoverButton(symbolName: "chevron.right", iconSize: 10, pointSize: 10, cornerRadius: 4, toolTip: "Toggle Subagents")
    private let splitButton = HTHoverButton(symbolName: "rectangle.split.2x1", iconSize: 11, pointSize: 11, cornerRadius: 4, toolTip: "Open Side-by-Side (Split)")
    private let closeButton = HTHoverButton(symbolName: "xmark", iconSize: 10, pointSize: 10, cornerRadius: 4, toolTip: "Close Terminal")

    private let tickerLabel = TerminalRowPassthroughLabel(labelText: "")
    private let metaLabel = TerminalRowPassthroughLabel(labelText: "")
    private let subagentsStack = NSStackView()

    private var currentModel: WorkspacePodTerminalRowModel?
    private var isSubagentsExpanded = true
    private var isHovered = false
    private var hoverTrackingArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        layer?.cornerRadius = HTDesignTokens.Radius.m
        layer?.cornerCurve = .continuous
        setupUI()
        refreshTheme()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupUI() {
        focusBar.translatesAutoresizingMaskIntoConstraints = false
        focusBar.wantsLayer = true
        focusBar.layer?.cornerRadius = 1.25
        focusBar.isHidden = true
        addSubview(focusBar)

        outerStack.orientation = .vertical
        outerStack.alignment = .leading
        outerStack.spacing = 2
        outerStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(outerStack)

        mainRowContainer.translatesAutoresizingMaskIntoConstraints = false
        outerStack.addArrangedSubview(mainRowContainer)

        topLineStack.orientation = .horizontal
        topLineStack.alignment = .centerY
        topLineStack.spacing = 6
        topLineStack.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = HTTypography.bodyMedium
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        slotBadgeLabel.translatesAutoresizingMaskIntoConstraints = false
        slotBadgeLabel.font = NSFont.monospacedSystemFont(ofSize: 9.5, weight: .semibold)
        slotBadgeLabel.wantsLayer = true
        slotBadgeLabel.layer?.cornerRadius = 4
        slotBadgeLabel.layer?.cornerCurve = .continuous
        slotBadgeLabel.setContentHuggingPriority(.required, for: .horizontal)
        slotBadgeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        slotBadgeLabel.isHidden = true

        isolationSlot.orientation = .horizontal
        isolationSlot.alignment = .centerY
        isolationSlot.spacing = 4
        isolationSlot.translatesAutoresizingMaskIntoConstraints = false
        isolationChip.isHidden = true
        isolationSlot.addArrangedSubview(slotBadgeLabel)
        isolationSlot.addArrangedSubview(isolationChip)

        subagentChevronButton.target = self
        subagentChevronButton.action = #selector(toggleSubagentsTapped)
        subagentChevronButton.isHidden = true

        splitButton.target = self
        splitButton.action = #selector(splitTapped)
        splitButton.isHidden = true

        closeButton.target = self
        closeButton.action = #selector(closeTapped)
        closeButton.isHidden = true

        topLineStack.addArrangedSubview(statusDot)
        topLineStack.addArrangedSubview(titleLabel)
        topLineStack.addArrangedSubview(isolationSlot)
        topLineStack.addArrangedSubview(subagentChevronButton)
        topLineStack.addArrangedSubview(splitButton)
        topLineStack.addArrangedSubview(closeButton)

        tickerLabel.translatesAutoresizingMaskIntoConstraints = false
        tickerLabel.font = HTTypography.caption
        tickerLabel.lineBreakMode = .byTruncatingTail
        tickerLabel.isHidden = true

        metaLabel.translatesAutoresizingMaskIntoConstraints = false
        metaLabel.font = HTTypography.micro
        metaLabel.lineBreakMode = .byTruncatingTail
        metaLabel.isHidden = true

        mainRowContainer.addSubview(topLineStack)
        outerStack.addArrangedSubview(tickerLabel)
        outerStack.addArrangedSubview(metaLabel)

        subagentsStack.orientation = .vertical
        subagentsStack.alignment = .leading
        subagentsStack.spacing = 2
        subagentsStack.translatesAutoresizingMaskIntoConstraints = false
        subagentsStack.isHidden = true
        outerStack.addArrangedSubview(subagentsStack)

        NSLayoutConstraint.activate([
            focusBar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 1.5),
            focusBar.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            focusBar.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5),
            focusBar.widthAnchor.constraint(equalToConstant: 2.5),

            outerStack.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            outerStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            outerStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            outerStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5),

            mainRowContainer.widthAnchor.constraint(equalTo: outerStack.widthAnchor),
            topLineStack.topAnchor.constraint(equalTo: mainRowContainer.topAnchor),
            topLineStack.leadingAnchor.constraint(equalTo: mainRowContainer.leadingAnchor),
            topLineStack.trailingAnchor.constraint(equalTo: mainRowContainer.trailingAnchor),
            topLineStack.bottomAnchor.constraint(equalTo: mainRowContainer.bottomAnchor),

            subagentChevronButton.widthAnchor.constraint(equalToConstant: 18),
            subagentChevronButton.heightAnchor.constraint(equalToConstant: 18),
            splitButton.widthAnchor.constraint(equalToConstant: 20),
            splitButton.heightAnchor.constraint(equalToConstant: 20),
            closeButton.widthAnchor.constraint(equalToConstant: 18),
            closeButton.heightAnchor.constraint(equalToConstant: 18),

            tickerLabel.widthAnchor.constraint(lessThanOrEqualTo: outerStack.widthAnchor, constant: -12),
            metaLabel.widthAnchor.constraint(lessThanOrEqualTo: outerStack.widthAnchor, constant: -12),
            subagentsStack.widthAnchor.constraint(equalTo: outerStack.widthAnchor),
        ])
    }

    func update(_ model: WorkspacePodTerminalRowModel) {
        let changed = currentModel != model
        currentModel = model
        guard changed else { return }

        // Status dot
        let dotStatus: HTStatusDotView.Status
        switch model.presentation.severity {
        case .error: dotStatus = .error
        case .attention: dotStatus = .attention
        case .working: dotStatus = .running
        case .done, .idle: dotStatus = .idle
        }
        statusDot.status = dotStatus

        // Layer 1: primary title
        titleLabel.stringValue = model.presentation.primaryTitle

        // Slot badge (Слева / Справа / #1..#4 / П1..) + Isolation chip
        let shortSlotLabel = model.slotBadge?.shortLabel
        if let shortSlotLabel {
            slotBadgeLabel.stringValue = " \(shortSlotLabel) "
            slotBadgeLabel.isHidden = false
        } else {
            slotBadgeLabel.stringValue = ""
            slotBadgeLabel.isHidden = true
        }

        if let isoMode = model.isolationChipMode {
            isolationChip.mode = isoMode
            isolationChip.customText = model.isolationChipLabel
            isolationChip.isHidden = false
        } else {
            isolationChip.isHidden = true
        }
        isolationSlot.isHidden = slotBadgeLabel.isHidden && isolationChip.isHidden

        // Layer 2: live ticker
        if let ticker = model.presentation.tickerText, !ticker.isEmpty {
            tickerLabel.stringValue = "   \(ticker)"
            tickerLabel.isHidden = false
        } else {
            tickerLabel.isHidden = true
        }

        // Layer 3: compact context metadata
        if let meta = model.presentation.contextMeta, !meta.isEmpty {
            metaLabel.stringValue = "   \(meta)"
            metaLabel.isHidden = false
        } else {
            metaLabel.isHidden = true
        }

        var tooltipLines = [model.presentation.primaryTitle]
        if let ticker = model.presentation.tickerText, !ticker.isEmpty {
            tooltipLines.append(ticker)
        }
        if let meta = model.presentation.contextMeta, !meta.isEmpty {
            tooltipLines.append(meta)
        }
        toolTip = tooltipLines.joined(separator: "\n")

        // Subagents
        let subagents = model.showAgentStatus ? model.work.session.agentState.subagents : []
        subagentChevronButton.isHidden = subagents.isEmpty
        if !subagents.isEmpty {
            subagentChevronButton.image = NSImage(
                systemSymbolName: isSubagentsExpanded ? "chevron.down" : "chevron.right",
                accessibilityDescription: "Toggle Subagents"
            )
        }
        rebuildSubagents(subagents)

        updateHoverControls()
        applyAppearance()
    }

    private func rebuildSubagents(_ subagents: [AgentSubagentState]) {
        for view in subagentsStack.arrangedSubviews {
            subagentsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        guard !subagents.isEmpty, isSubagentsExpanded else {
            subagentsStack.isHidden = true
            return
        }
        subagentsStack.isHidden = false
        for sub in subagents {
            let row = NSStackView()
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 5
            row.edgeInsets = NSEdgeInsets(top: 1, left: 16, bottom: 1, right: 4)
            let dot = HTStatusDotView(
                status: sub.status == .error ? .error : (sub.status == .needsInput ? .attention : (sub.status == .working ? .running : .idle)),
                size: 5
            )
            let label = NSTextField(labelWithString: sub.name)
            label.font = HTTypography.micro
            label.textColor = HTColors.textSecondary
            label.lineBreakMode = .byTruncatingTail
            row.addArrangedSubview(dot)
            row.addArrangedSubview(label)
            subagentsStack.addArrangedSubview(row)
        }
    }

    // MARK: - Hover & Click

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea {
            removeTrackingArea(hoverTrackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateHoverControls()
        applyAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateHoverControls()
        applyAppearance()
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if !splitButton.isHidden, splitButton.frame.contains(convert(pt, to: topLineStack)) {
            super.mouseDown(with: event)
            return
        }
        if !closeButton.isHidden, closeButton.frame.contains(convert(pt, to: topLineStack)) {
            super.mouseDown(with: event)
            return
        }
        if !subagentChevronButton.isHidden, subagentChevronButton.frame.contains(convert(pt, to: topLineStack)) {
            super.mouseDown(with: event)
            return
        }
        onSelect?()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let model = currentModel else { return nil }
        let menu = NSMenu()

        let focusItem = NSMenuItem(title: "Focus Terminal", action: #selector(contextFocus), keyEquivalent: "")
        focusItem.target = self
        menu.addItem(focusItem)

        let splitItem = NSMenuItem(title: "Open Side-by-Side (Split)", action: #selector(splitTapped), keyEquivalent: "")
        splitItem.target = self
        menu.addItem(splitItem)

        menu.addItem(.separator())

        let renameItem = NSMenuItem(title: "Rename Session…", action: #selector(renameTapped), keyEquivalent: "")
        renameItem.target = self
        menu.addItem(renameItem)

        if model.presentation.isManualTitle {
            let clearItem = NSMenuItem(title: "Reset Custom Name", action: #selector(clearManualTitleTapped), keyEquivalent: "")
            clearItem.target = self
            menu.addItem(clearItem)
        }

        if model.canPromoteToWorktree || model.canMergeWorktree {
            menu.addItem(.separator())
            if model.canPromoteToWorktree {
                let promoteItem = NSMenuItem(title: "→ Перенести в Worktree…", action: #selector(promoteTapped), keyEquivalent: "")
                promoteItem.target = self
                menu.addItem(promoteItem)
            }
            if model.canMergeWorktree {
                let mergeItem = NSMenuItem(title: "Squash & Merge Worktree…", action: #selector(mergeTapped), keyEquivalent: "")
                mergeItem.target = self
                menu.addItem(mergeItem)
            }
        }

        menu.addItem(.separator())

        let closeItem = NSMenuItem(title: "Close Terminal", action: #selector(closeTapped), keyEquivalent: "")
        closeItem.target = self
        menu.addItem(closeItem)

        return menu
    }

    private func updateHoverControls() {
        splitButton.isHidden = !isHovered
        closeButton.isHidden = !isHovered
    }

    @objc private func contextFocus() { onSelect?() }
    @objc private func splitTapped() { onSplit?() }
    @objc private func closeTapped() { onClose?() }
    @objc private func renameTapped() { onRename?() }
    @objc private func clearManualTitleTapped() { onClearManualTitle?() }
    @objc private func promoteTapped() { onPromoteToWorktree?() }
    @objc private func mergeTapped() { onMergeWorktree?() }

    @objc private func toggleSubagentsTapped() {
        isSubagentsExpanded.toggle()
        if let model = currentModel {
            let subs = model.showAgentStatus ? model.work.session.agentState.subagents : []
            subagentChevronButton.image = NSImage(
                systemSymbolName: isSubagentsExpanded ? "chevron.down" : "chevron.right",
                accessibilityDescription: "Toggle Subagents"
            )
            rebuildSubagents(subs)
        }
    }

    // MARK: - Theme

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshTheme()
    }

    func refreshTheme() {
        applyAppearance()
        statusDot.refreshTheme()
        isolationChip.refreshTheme()
    }

    private func applyAppearance() {
        guard let model = currentModel else {
            layer?.backgroundColor = NSColor.clear.cgColor
            return
        }

        let bg: NSColor
        if model.isFocusedOnStage {
            bg = HTColors.selectionSurface
        } else if model.isVisibleOnStage {
            bg = HTColors.accent.withAlphaComponent(0.12)
        } else if isHovered {
            bg = HTColors.rowHover
        } else {
            bg = HTColors.terminalWell.withAlphaComponent(0.52)
        }
        layer?.backgroundColor = bg.resolvedCGColor(in: self)

        focusBar.isHidden = !model.isFocusedOnStage
        focusBar.layer?.backgroundColor = HTColors.accent.resolvedCGColor(in: focusBar)

        if model.isFocusedOnStage {
            layer?.borderWidth = 1.5
            layer?.borderColor = HTColors.accent.withAlphaComponent(0.72).resolvedCGColor(in: self)
        } else if model.isVisibleOnStage {
            layer?.borderWidth = 1.0
            layer?.borderColor = HTColors.accent.withAlphaComponent(0.45).resolvedCGColor(in: self)
        } else {
            layer?.borderWidth = 1.0
            layer?.borderColor = HTColors.hairline.withAlphaComponent(0.85).resolvedCGColor(in: self)
        }

        if !slotBadgeLabel.isHidden {
            slotBadgeLabel.textColor = model.isFocusedOnStage ? HTColors.accent : HTColors.textPrimary
            slotBadgeLabel.layer?.backgroundColor = (model.isFocusedOnStage
                ? HTColors.accent.withAlphaComponent(0.22)
                : HTColors.accent.withAlphaComponent(0.13)
            ).resolvedCGColor(in: slotBadgeLabel)
            slotBadgeLabel.layer?.borderWidth = 0.75
            slotBadgeLabel.layer?.borderColor = HTColors.accent.withAlphaComponent(model.isFocusedOnStage ? 0.55 : 0.35).resolvedCGColor(in: slotBadgeLabel)
        }

        switch model.presentation.severity {
        case .error:
            titleLabel.textColor = HTColors.signalError
            tickerLabel.textColor = HTColors.signalError
        case .attention:
            titleLabel.textColor = HTColors.signalAttention
            tickerLabel.textColor = HTColors.signalAttention
        case .working:
            titleLabel.textColor = HTColors.textPrimary
            tickerLabel.textColor = HTColors.signalLive
        case .done, .idle:
            titleLabel.textColor = model.isVisibleOnStage ? HTColors.textPrimary : HTColors.textSecondary
            tickerLabel.textColor = HTColors.textSecondary
        }

        metaLabel.textColor = HTColors.textTertiary
    }
}

@MainActor
private final class TerminalRowPassthroughLabel: NSTextField {
    convenience init(labelText: String) {
        self.init(frame: .zero)
        stringValue = labelText
        isBezeled = false
        isBordered = false
        drawsBackground = false
        isEditable = false
        isSelectable = false
        usesSingleLineMode = true
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
