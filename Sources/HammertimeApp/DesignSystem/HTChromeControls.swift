import AppKit
import HammertimeCore

@MainActor
enum HTFloatingPanelPositioner {
    static func clampedOrigin(
        desiredOrigin: NSPoint,
        panelSize: NSSize,
        screen: NSScreen?,
        margin: CGFloat = 16
    ) -> NSPoint {
        guard let visibleFrame = (screen ?? NSScreen.main)?.visibleFrame else {
            return desiredOrigin
        }
        let minX = visibleFrame.minX + margin
        let maxX = max(minX, visibleFrame.maxX - panelSize.width - margin)
        let minY = visibleFrame.minY + margin
        let maxY = max(minY, visibleFrame.maxY - panelSize.height - margin)
        return NSPoint(
            x: min(max(desiredOrigin.x, minX), maxX),
            y: min(max(desiredOrigin.y, minY), maxY)
        )
    }

    static func position(
        _ panel: NSWindow,
        relativeTo parentWindow: NSWindow?,
        topOffset: CGFloat? = nil,
        margin: CGFloat = 16
    ) {
        guard let parentWindow else {
            panel.center()
            return
        }
        let parentFrame = parentWindow.frame
        let panelSize = panel.frame.size
        let desiredX = parentFrame.midX - (panelSize.width / 2)
        let desiredY: CGFloat
        if let topOffset {
            desiredY = parentFrame.maxY - panelSize.height - topOffset
        } else {
            desiredY = parentFrame.midY - (panelSize.height / 2)
        }
        let targetScreen = parentWindow.screen ?? panel.screen ?? NSScreen.main
        let origin = clampedOrigin(
            desiredOrigin: NSPoint(x: desiredX, y: desiredY),
            panelSize: panelSize,
            screen: targetScreen,
            margin: margin
        )
        panel.setFrameOrigin(origin)
    }
}

extension NSAlert {
    @MainActor
    func hideAppIcon() {
        icon = NSImage(size: .zero)
        layout()

        guard let contentView = window.contentView else { return }
        let imageViews = collectAlertImageViews(in: contentView)
        guard !imageViews.isEmpty else { return }

        for imageView in imageViews {
            imageView.isHidden = true
            imageView.image = nil

            for constraint in imageView.constraints where constraint.firstAttribute == .width || constraint.firstAttribute == .height {
                constraint.constant = 0
            }
        }

        if contentView.constraints.isEmpty {
            guard let topImageView = imageViews.first(where: { $0.superview === contentView }) else { return }
            let topInset = max(0, contentView.frame.height - topImageView.frame.maxY)
            let maxRemainingY = contentView.subviews
                .filter { !$0.isHidden }
                .map(\.frame.maxY)
                .max() ?? 0
            let targetHeight = maxRemainingY + topInset
            guard targetHeight > 0, targetHeight < contentView.frame.height else { return }

            let savedMasks = contentView.subviews.map { ($0, $0.autoresizingMask) }
            for subview in contentView.subviews {
                subview.autoresizingMask.remove(.minYMargin)
            }
            window.setContentSize(NSSize(width: contentView.frame.width, height: targetHeight))
            for (subview, mask) in savedMasks {
                subview.autoresizingMask = mask
            }
        } else {
            let verticalAttributes: Set<NSLayoutConstraint.Attribute> = [.top, .bottom, .firstBaseline, .lastBaseline]
            for constraint in contentView.constraints {
                let referencesImageView = imageViews.contains {
                    constraint.firstItem === $0 || constraint.secondItem === $0
                }
                guard referencesImageView else { continue }
                if verticalAttributes.contains(constraint.firstAttribute) || verticalAttributes.contains(constraint.secondAttribute) {
                    constraint.constant = 0
                }
            }
        }
    }

    @MainActor
    private func collectAlertImageViews(in root: NSView) -> [NSImageView] {
        var result: [NSImageView] = []
        for subview in root.subviews where subview !== accessoryView {
            if let imageView = subview as? NSImageView {
                result.append(imageView)
            } else {
                result.append(contentsOf: collectAlertImageViews(in: subview))
            }
        }
        return result
    }
}

@MainActor
final class HTHairlineView: NSView {
    enum Orientation {
        case horizontal
        case vertical
    }

    private let orientation: Orientation
    private var color: NSColor

    init(orientation: Orientation = .horizontal, color: NSColor = HTColors.hairline) {
        self.orientation = orientation
        self.color = color
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        applyColor()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        switch orientation {
        case .horizontal:
            return NSSize(width: NSView.noIntrinsicMetric, height: 1)
        case .vertical:
            return NSSize(width: 1, height: NSView.noIntrinsicMetric)
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColor()
    }

    func setColor(_ newColor: NSColor) {
        color = newColor
        applyColor()
    }

    private func applyColor() {
        layer?.backgroundColor = color.resolvedCGColor(in: self)
    }
}

@MainActor
final class HTFrostedView: NSVisualEffectView {
    private let tintOverlay = NSView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        material = .sidebar
        blendingMode = .behindWindow
        state = .followsWindowActiveState

        tintOverlay.wantsLayer = true
        tintOverlay.translatesAutoresizingMaskIntoConstraints = false
        addSubview(tintOverlay)

        NSLayoutConstraint.activate([
            tintOverlay.topAnchor.constraint(equalTo: topAnchor),
            tintOverlay.leadingAnchor.constraint(equalTo: leadingAnchor),
            tintOverlay.trailingAnchor.constraint(equalTo: trailingAnchor),
            tintOverlay.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        applyAppearance()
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
        tintOverlay.layer?.backgroundColor = HTColors.sidebarOverlay.resolvedCGColor(in: self)
    }
}

extension HTFrostedView: HTThemeRefreshable {
    func refreshTheme() {
        applyAppearance()
    }
}

@MainActor
class HTSplitView: NSSplitView {
    private var hoveredDividerIndex: Int?
    private var trackingArea: NSTrackingArea?

    override var dividerThickness: CGFloat { 5 }
    override var dividerColor: NSColor { HTColors.strongDivider }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let nextHover = dividerIndex(at: point)
        if nextHover != hoveredDividerIndex {
            hoveredDividerIndex = nextHover
            needsDisplay = true
        }
        super.mouseMoved(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        if hoveredDividerIndex != nil {
            hoveredDividerIndex = nil
            needsDisplay = true
        }
        super.mouseExited(with: event)
    }

    private func dividerIndex(at point: NSPoint) -> Int? {
        let count = arrangedSubviews.count
        guard count > 1 else { return nil }
        for index in 0..<(count - 1) {
            let rect = dividerRect(at: index)
            if rect.insetBy(dx: -3, dy: -3).contains(point) {
                return index
            }
        }
        return nil
    }

    private func dividerRect(at index: Int) -> NSRect {
        let first = arrangedSubviews[index].frame
        if isVertical {
            return NSRect(x: first.maxX, y: 0, width: dividerThickness, height: bounds.height)
        } else {
            return NSRect(x: 0, y: first.maxY, width: bounds.width, height: dividerThickness)
        }
    }

    override func drawDivider(in rect: NSRect) {
        let isHovered = hoveredDividerIndex.map { dividerRect(at: $0).intersects(rect.insetBy(dx: -2, dy: -2)) } ?? false
        let lineColor = (isHovered ? HTColors.accent : HTColors.strongDivider).resolvedColor(in: self)
        let gripColor = (isHovered ? HTColors.accent : HTColors.focusBorder).resolvedColor(in: self)

        lineColor.setFill()
        if isVertical {
            let lineW: CGFloat = isHovered ? 2.0 : 1.5
            let lineRect = NSRect(
                x: rect.midX - lineW / 2,
                y: rect.minY,
                width: lineW,
                height: rect.height
            )
            lineRect.fill()

            let pillH = min(30, max(14, rect.height * 0.14))
            let pillW: CGFloat = 3
            let pillRect = NSRect(
                x: rect.midX - pillW / 2,
                y: rect.midY - pillH / 2,
                width: pillW,
                height: pillH
            )
            gripColor.setFill()
            NSBezierPath(roundedRect: pillRect, xRadius: 1.5, yRadius: 1.5).fill()
        } else {
            let lineH: CGFloat = isHovered ? 2.0 : 1.5
            let lineRect = NSRect(
                x: rect.minX,
                y: rect.midY - lineH / 2,
                width: rect.width,
                height: lineH
            )
            lineRect.fill()

            let pillW = min(32, max(16, rect.width * 0.16))
            let pillH: CGFloat = 3
            let pillRect = NSRect(
                x: rect.midX - pillW / 2,
                y: rect.midY - pillH / 2,
                width: pillW,
                height: pillH
            )
            gripColor.setFill()
            NSBezierPath(roundedRect: pillRect, xRadius: 1.5, yRadius: 1.5).fill()
        }
    }
}

@MainActor
final class HTRoundedSelectionRowView: NSTableRowView {
    private let horizontalInset: CGFloat
    private let verticalInset: CGFloat
    private let radius: CGFloat
    private var isHovered = false
    private var hoverTrackingArea: NSTrackingArea?

    init(
        horizontalInset: CGFloat = HTDesignTokens.Spacing.s,
        verticalInset: CGFloat = 1,
        cornerRadius: CGFloat = HTDesignTokens.Radius.s
    ) {
        self.horizontalInset = horizontalInset
        self.verticalInset = verticalInset
        self.radius = cornerRadius
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var interiorBackgroundStyle: NSView.BackgroundStyle {
        .normal
    }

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

        if let window {
            let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            let inside = bounds.contains(point)
            if isHovered != inside {
                isHovered = inside
                needsDisplay = true
            }
        } else if isHovered {
            isHovered = false
            needsDisplay = true
        }
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
    }

    override func drawBackground(in dirtyRect: NSRect) {
        guard !isSelected, isHovered else { return }
        drawPill(color: HTColors.rowHover)
    }

    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        drawPill(color: HTColors.selectedRow)
    }

    private func drawPill(color: NSColor) {
        let rect = bounds.insetBy(dx: horizontalInset, dy: verticalInset)
        guard rect.width > 0, rect.height > 0 else { return }
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        color.setFill()
        path.fill()
    }
}

@MainActor
final class HTHoverButton: NSButton {
    var isActiveState = false {
        didSet {
            guard isActiveState != oldValue else { return }
            applyAppearance()
        }
    }

    var activeBackgroundColor: NSColor? {
        didSet { applyAppearance() }
    }

    var hoverBackgroundColor: NSColor? {
        didSet { applyAppearance() }
    }

    var normalTintColor: NSColor? {
        didSet { applyAppearance() }
    }

    var activeTintColor: NSColor? {
        didSet { applyAppearance() }
    }

    private var isHovered = false
    private var hoverTrackingArea: NSTrackingArea?

    init(
        symbolName: String? = nil,
        lucideName: String? = nil,
        iconSize: CGFloat = 14,
        pointSize: CGFloat = 13,
        weight: NSFont.Weight = .regular,
        title: String = "",
        cornerRadius: CGFloat = HTDesignTokens.Radius.s,
        toolTip: String? = nil
    ) {
        super.init(frame: .zero)
        self.title = title
        isBordered = false
        bezelStyle = .regularSquare
        focusRingType = .none
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        translatesAutoresizingMaskIntoConstraints = false
        self.toolTip = toolTip

        if let lucideName, let icon = HammertimeIcons.lucide(lucideName, size: iconSize, fallbackSymbol: symbolName) {
            image = icon
            imageScaling = .scaleProportionallyDown
            imagePosition = title.isEmpty ? .imageOnly : .imageLeading
            setAccessibilityLabel(toolTip ?? title)
        } else if let symbolName {
            image = NSImage(systemSymbolName: symbolName, accessibilityDescription: toolTip ?? title)
            symbolConfiguration = .init(pointSize: pointSize, weight: weight)
            imagePosition = title.isEmpty ? .imageOnly : .imageLeading
        } else {
            imagePosition = .noImage
        }

        applyAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var mouseDownCanMoveWindow: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override var isEnabled: Bool {
        didSet { applyAppearance() }
    }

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

        if let window {
            let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            let inside = bounds.contains(point)
            if isHovered != inside {
                isHovered = inside
                applyAppearance()
            }
        } else if isHovered {
            isHovered = false
            applyAppearance()
        }
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        applyAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        applyAppearance()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    func applyAppearance() {
        let tint: NSColor
        if !isEnabled {
            tint = HTColors.textTertiary
        } else if isActiveState || isHovered {
            tint = activeTintColor ?? HTColors.textPrimary
        } else {
            tint = normalTintColor ?? HTColors.textSecondary
        }
        contentTintColor = tint

        let bg: NSColor
        if isActiveState {
            bg = activeBackgroundColor ?? HTColors.selectedRow
        } else if isHovered && isEnabled {
            bg = hoverBackgroundColor ?? HTColors.rowHover
        } else {
            bg = .clear
        }
        layer?.backgroundColor = bg.resolvedCGColor(in: self)
    }
}

@MainActor
final class HTPillButton: NSButton {
    var isActiveState = false {
        didSet {
            guard isActiveState != oldValue else { return }
            applyAppearance()
        }
    }

    private var isHovered = false
    private var hoverTrackingArea: NSTrackingArea?
    private let horizontalPadding: CGFloat
    private let verticalPadding: CGFloat

    init(
        title: String,
        symbolName: String? = nil,
        lucideName: String? = nil,
        iconSize: CGFloat = 13,
        symbolPointSize: CGFloat = 12,
        fontSize: CGFloat = 12,
        weight: NSFont.Weight = .medium,
        cornerRadius: CGFloat = HTDesignTokens.Radius.m,
        horizontalPadding: CGFloat = 10,
        verticalPadding: CGFloat = 5,
        toolTip: String? = nil
    ) {
        self.horizontalPadding = horizontalPadding
        self.verticalPadding = verticalPadding
        super.init(frame: .zero)
        self.title = title
        self.font = .systemFont(ofSize: fontSize, weight: weight)
        isBordered = false
        bezelStyle = .regularSquare
        focusRingType = .none
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.borderWidth = 1
        translatesAutoresizingMaskIntoConstraints = false
        self.toolTip = toolTip

        if let lucideName, let icon = HammertimeIcons.lucide(lucideName, size: iconSize, fallbackSymbol: symbolName) {
            image = icon
            imageScaling = .scaleProportionallyDown
            imagePosition = .imageLeading
            imageHugsTitle = true
            setAccessibilityLabel(toolTip ?? title)
        } else if let symbolName {
            image = NSImage(systemSymbolName: symbolName, accessibilityDescription: toolTip ?? title)
            symbolConfiguration = .init(pointSize: symbolPointSize, weight: weight)
            imagePosition = .imageLeading
            imageHugsTitle = true
        } else {
            imagePosition = .noImage
        }

        applyAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var mouseDownCanMoveWindow: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override var intrinsicContentSize: NSSize {
        let base = super.intrinsicContentSize
        return NSSize(
            width: base.width + horizontalPadding * 2,
            height: max(22, base.height + verticalPadding * 2)
        )
    }

    override var isEnabled: Bool {
        didSet { applyAppearance() }
    }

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

        if let window {
            let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            let inside = bounds.contains(point)
            if isHovered != inside {
                isHovered = inside
                applyAppearance()
            }
        } else if isHovered {
            isHovered = false
            applyAppearance()
        }
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        applyAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        applyAppearance()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    fileprivate func applyAppearance() {
        let bg: NSColor
        if isActiveState {
            bg = HTColors.selectedRow
        } else if isHovered && isEnabled {
            bg = HTColors.pillHover
        } else {
            bg = HTColors.pillFill
        }
        layer?.backgroundColor = bg.resolvedCGColor(in: self)
        let border = isActiveState ? HTColors.accent.withAlphaComponent(0.55) : HTColors.pillBorder
        layer?.borderColor = border.resolvedCGColor(in: self)
        let tint: NSColor = !isEnabled ? HTColors.textTertiary : (isActiveState ? HTColors.accent : HTColors.textPrimary)
        contentTintColor = tint

        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        attributedTitle = NSAttributedString(
            string: title,
            attributes: [
                .font: font ?? HTTypography.control,
                .foregroundColor: tint,
                .paragraphStyle: paragraph,
            ]
        )
    }
}

@MainActor
final class HTHudPanelContainerView: NSVisualEffectView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        material = .hudWindow
        state = .active
        blendingMode = .behindWindow
        wantsLayer = true
        layer?.cornerRadius = HTDesignTokens.Radius.l
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        applyAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    fileprivate func applyAppearance() {
        layer?.borderColor = HTColors.panelBorder.resolvedCGColor(in: self)
    }
}

@MainActor
class HTTitlebarDragView: NSView {
    var onSingleClick: (() -> Void)?
    var backgroundColor: NSColor? {
        didSet {
            if backgroundColor != nil {
                wantsLayer = true
            }
            applyBackgroundColor()
        }
    }
    var backgroundColorProvider: (@MainActor () -> NSColor?)? {
        didSet {
            if backgroundColorProvider != nil {
                wantsLayer = true
            }
            applyBackgroundColor()
        }
    }

    override var mouseDownCanMoveWindow: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyBackgroundColor()
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            window?.performZoom(nil)
            return
        }
        onSingleClick?()
        window?.performDrag(with: event)
    }

    fileprivate func applyBackgroundColor() {
        let resolved = backgroundColorProvider?() ?? backgroundColor
        if let resolved {
            wantsLayer = true
            layer?.backgroundColor = resolved.resolvedCGColor(in: self)
        } else {
            layer?.backgroundColor = nil
        }
    }
}

@MainActor
final class HTWorkspaceStatusPillView: NSView {
    private let stack = NSStackView()
    private let workspaceLabel = NSTextField(labelWithString: "")
    private let branchIcon = NSImageView()
    private let branchLabel = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = HTDesignTokens.Radius.s
        layer?.borderWidth = 1
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)

        let font = HTTypography.monoCaption

        workspaceLabel.font = font
        workspaceLabel.textColor = HTColors.textSecondary
        workspaceLabel.lineBreakMode = .byTruncatingTail
        workspaceLabel.setContentHuggingPriority(.required, for: .horizontal)

        branchIcon.image = HammertimeIcons.lucide("git-branch", size: 10, fallbackSymbol: "arrow.triangle.branch")
        branchIcon.imageScaling = .scaleProportionallyDown
        branchIcon.contentTintColor = HTColors.textSecondary
        branchIcon.translatesAutoresizingMaskIntoConstraints = false

        branchLabel.font = font
        branchLabel.textColor = HTColors.textSecondary
        branchLabel.lineBreakMode = .byTruncatingTail
        branchLabel.setContentHuggingPriority(.required, for: .horizontal)

        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 3
        stack.detachesHiddenViews = true
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(workspaceLabel)
        stack.addArrangedSubview(branchIcon)
        stack.addArrangedSubview(branchLabel)
        stack.setCustomSpacing(6, after: workspaceLabel)

        addSubview(stack)
        NSLayoutConstraint.activate([
            branchIcon.widthAnchor.constraint(equalToConstant: 10),
            branchIcon.heightAnchor.constraint(equalToConstant: 10),

            stack.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
        ])

        applyAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    func update(workspaceName: String?, branchName: String?) {
        workspaceLabel.stringValue = workspaceName ?? ""

        if let branchName, !branchName.isEmpty {
            branchLabel.stringValue = branchName
            branchIcon.isHidden = false
            branchLabel.isHidden = false
        } else {
            branchLabel.stringValue = ""
            branchIcon.isHidden = true
            branchLabel.isHidden = true
        }
    }

    private func applyAppearance() {
        layer?.backgroundColor = HTColors.islandElevated.resolvedCGColor(in: self)
        layer?.borderColor = HTColors.panelBorder.resolvedCGColor(in: self)
        workspaceLabel.textColor = HTColors.textSecondary
        branchLabel.textColor = HTColors.textSecondary
        branchIcon.contentTintColor = HTColors.textSecondary
    }
}

extension HTWorkspaceStatusPillView: HTThemeRefreshable {
    func refreshTheme() {
        applyAppearance()
    }
}

extension HTHairlineView: HTThemeRefreshable {
    func refreshTheme() {
        setColor(HTColors.hairline)
    }
}

extension HTHoverButton: HTThemeRefreshable {
    func refreshTheme() {
        applyAppearance()
    }
}

extension HTPillButton: HTThemeRefreshable {
    func refreshTheme() {
        applyAppearance()
    }
}

extension HTHudPanelContainerView: HTThemeRefreshable {
    func refreshTheme() {
        applyAppearance()
    }
}

extension HTTitlebarDragView: HTThemeRefreshable {
    func refreshTheme() {
        applyBackgroundColor()
    }
}
