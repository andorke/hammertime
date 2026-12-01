import AppKit
import HammertimeCore

@MainActor
final class HTActionButton: NSButton, HTThemeRefreshable {
    enum Role: Sendable, Equatable {
        case neutral
        case primary
        case accent
        case attention
    }

    var role: Role {
        didSet {
            guard role != oldValue else { return }
            applyAppearance()
        }
    }

    private let horizontalPadding: CGFloat
    private let verticalPadding: CGFloat
    private var isHovered = false
    private var isPressed = false
    private var hoverTrackingArea: NSTrackingArea?

    init(
        title: String,
        role: Role = .neutral,
        lucideName: String? = nil,
        symbolName: String? = nil,
        iconSize: CGFloat = 13,
        cornerRadius: CGFloat = HTDesignTokens.Radius.m,
        horizontalPadding: CGFloat = 10,
        verticalPadding: CGFloat = 5,
        toolTip: String? = nil
    ) {
        self.role = role
        self.horizontalPadding = horizontalPadding
        self.verticalPadding = verticalPadding
        super.init(frame: .zero)

        self.title = title
        self.font = (role == .primary || role == .accent) ? HTTypography.controlSemibold : HTTypography.control
        isBordered = false
        bezelStyle = .regularSquare
        focusRingType = .none
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.cornerCurve = .continuous
        layer?.borderWidth = HTDesignTokens.Metrics.islandBorderWidth
        translatesAutoresizingMaskIntoConstraints = false
        self.toolTip = toolTip

        if let lucideName, let icon = HammertimeIcons.lucide(lucideName, size: iconSize, fallbackSymbol: symbolName) {
            image = icon
            imageScaling = .scaleProportionallyDown
            imagePosition = title.isEmpty ? .imageOnly : .imageLeading
            imageHugsTitle = true
            setAccessibilityLabel(toolTip ?? title)
        } else if let symbolName {
            image = NSImage(systemSymbolName: symbolName, accessibilityDescription: toolTip ?? title)
            symbolConfiguration = .init(pointSize: iconSize - 1, weight: .medium)
            imagePosition = title.isEmpty ? .imageOnly : .imageLeading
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
            height: max(24, base.height + verticalPadding * 2)
        )
    }

    override var isEnabled: Bool {
        didSet { applyAppearance() }
    }

    override func highlight(_ flag: Bool) {
        super.highlight(flag)
        if isPressed != flag {
            isPressed = flag
            applyAppearance()
        }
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
        refreshTheme()
    }

    func refreshTheme() {
        applyAppearance()
    }

    private func resolvedColors() -> (background: NSColor, border: NSColor, foreground: NSColor) {
        guard isEnabled else {
            return (
                background: HTColors.pillFill.withAlphaComponent(0.5),
                border: HTColors.hairline,
                foreground: HTColors.textTertiary
            )
        }

        switch role {
        case .neutral:
            let bg: NSColor = isPressed ? HTColors.selectedRow : (isHovered ? HTColors.pillHover : HTColors.pillFill)
            return (background: bg, border: HTColors.pillBorder, foreground: HTColors.textPrimary)

        case .primary:
            let bg: NSColor = isPressed ? HTColors.selectedRow : (isHovered ? HTColors.pillHover : HTColors.islandElevated)
            return (background: bg, border: HTColors.focusBorder, foreground: HTColors.textPrimary)

        case .accent:
            let base = HTColors.accent
            let bg: NSColor
            if isPressed {
                bg = base.withAlphaComponent(0.82)
            } else if isHovered {
                bg = base.withAlphaComponent(0.92)
            } else {
                bg = base
            }
            let border = base.withAlphaComponent(0.95)
            let foreground = Self.contrastingForeground(for: base, in: self)
            return (background: bg, border: border, foreground: foreground)

        case .attention:
            let base = HTColors.signalAttention
            let bgAlpha: CGFloat = isPressed ? 0.30 : (isHovered ? 0.24 : 0.16)
            return (
                background: base.withAlphaComponent(bgAlpha),
                border: base.withAlphaComponent(0.50),
                foreground: base
            )
        }
    }

    private static func contrastingForeground(for background: NSColor, in view: NSView) -> NSColor {
        let resolved = background.resolvedColor(in: view)
        if let srgb = resolved.usingColorSpace(.sRGB) {
            let hex = HammertimeColorPalette.hexString(
                r: Double(srgb.redComponent),
                g: Double(srgb.greenComponent),
                b: Double(srgb.blueComponent)
            )
            if let luminance = HammertimeColorPalette.relativeLuminance(ofHex: hex), luminance > 0.42 {
                return NSColor.htHex(HammertimeThemePresets.islandsDark.canvasFrame) ?? HTColors.canvasFrame
            }
        }
        return NSColor.htHex(HammertimeThemePresets.islandsLight.islandSurface) ?? HTColors.textPrimary
    }

    private func applyAppearance() {
        let colors = resolvedColors()
        layer?.backgroundColor = colors.background.resolvedCGColor(in: self)
        layer?.borderColor = colors.border.resolvedCGColor(in: self)
        contentTintColor = colors.foreground

        let buttonFont = (role == .primary || role == .accent) ? HTTypography.controlSemibold : HTTypography.control
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        attributedTitle = NSAttributedString(
            string: title,
            attributes: [
                .font: buttonFont,
                .foregroundColor: colors.foreground,
                .paragraphStyle: paragraph,
            ]
        )
    }
}
