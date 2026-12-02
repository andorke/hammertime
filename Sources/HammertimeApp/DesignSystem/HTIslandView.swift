import AppKit

@MainActor
class HTIslandView: NSView, HTThemeRefreshable {
    enum SurfaceStep: Sendable, Equatable {
        case canvasFrame
        case islandSurface
        case islandElevated
        case terminalWell
    }

    var surfaceStep: SurfaceStep {
        didSet {
            guard surfaceStep != oldValue else { return }
            applyAppearance()
        }
    }

    var showsBorder: Bool {
        didSet {
            guard showsBorder != oldValue else { return }
            applyAppearance()
        }
    }

    var cornerRadius: CGFloat {
        didSet {
            guard cornerRadius != oldValue else { return }
            layer?.cornerRadius = cornerRadius
        }
    }

    var customBorderColorProvider: (@MainActor () -> NSColor)? {
        didSet { applyAppearance() }
    }

    var customBorderWidth: CGFloat? {
        didSet {
            guard customBorderWidth != oldValue else { return }
            applyAppearance()
        }
    }

    init(
        surfaceStep: SurfaceStep = .islandSurface,
        cornerRadius: CGFloat = HTDesignTokens.Radius.island,
        showsBorder: Bool = true
    ) {
        self.surfaceStep = surfaceStep
        self.cornerRadius = cornerRadius
        self.showsBorder = showsBorder
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        translatesAutoresizingMaskIntoConstraints = false
        applyAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshTheme()
    }

    func refreshTheme() {
        applyAppearance()
    }

    private func resolvedSurfaceColor() -> NSColor {
        switch surfaceStep {
        case .canvasFrame:
            return HTColors.canvasFrame
        case .islandSurface:
            return HTColors.islandSurface
        case .islandElevated:
            return HTColors.islandElevated
        case .terminalWell:
            return HTColors.terminalWell
        }
    }

    private func applyAppearance() {
        layer?.cornerRadius = cornerRadius
        layer?.backgroundColor = resolvedSurfaceColor().resolvedCGColor(in: self)
        if showsBorder {
            let borderColor = customBorderColorProvider?() ?? HTColors.islandBorder
            layer?.borderWidth = customBorderWidth ?? HTDesignTokens.Metrics.islandBorderWidth
            layer?.borderColor = borderColor.resolvedCGColor(in: self)
        } else {
            layer?.borderWidth = 0
            layer?.borderColor = nil
        }
    }
}
