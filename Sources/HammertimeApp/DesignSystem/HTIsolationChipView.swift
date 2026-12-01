import AppKit

@MainActor
final class HTIsolationChipView: NSView, HTThemeRefreshable {
    enum IsolationMode: Sendable, Equatable {
        case worktree
        case local

        var defaultLabel: String {
            switch self {
            case .worktree: return "WT"
            case .local: return "Local"
            }
        }
    }

    var mode: IsolationMode {
        didSet {
            guard mode != oldValue else { return }
            updateLabelText()
            applyAppearance()
            invalidateIntrinsicContentSize()
        }
    }

    var customText: String? {
        didSet {
            guard customText != oldValue else { return }
            updateLabelText()
            invalidateIntrinsicContentSize()
        }
    }

    private let label = NSTextField(labelWithString: "")
    private let borderLayer = CAShapeLayer()

    init(mode: IsolationMode = .local, customText: String? = nil) {
        self.mode = mode
        self.customText = customText
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .horizontal)

        layer?.cornerRadius = HTDesignTokens.Radius.s
        layer?.cornerCurve = .continuous

        borderLayer.fillColor = NSColor.clear.cgColor
        borderLayer.lineWidth = HTDesignTokens.Metrics.islandBorderWidth
        layer?.addSublayer(borderLayer)

        label.font = HTTypography.badge
        label.alignment = .center
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentHuggingPriority(.required, for: .horizontal)
        addSubview(label)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(greaterThanOrEqualToConstant: HTDesignTokens.Metrics.chipHeight),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        updateLabelText()
        applyAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        updateBorderPath()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshTheme()
    }

    func refreshTheme() {
        applyAppearance()
    }

    private func updateLabelText() {
        let text = customText?.trimmingCharacters(in: .whitespacesAndNewlines)
        label.stringValue = (text?.isEmpty == false) ? text! : mode.defaultLabel
        setAccessibilityLabel(mode == .worktree ? "Worktree isolation: \(label.stringValue)" : "Local mode: \(label.stringValue)")
    }

    private func updateBorderPath() {
        borderLayer.frame = bounds
        let insetRect = bounds.insetBy(dx: 0.5, dy: 0.5)
        guard insetRect.width > 0, insetRect.height > 0 else {
            borderLayer.path = nil
            return
        }
        let radius = max(0, HTDesignTokens.Radius.s - 0.5)
        borderLayer.path = CGPath(
            roundedRect: insetRect,
            cornerWidth: radius,
            cornerHeight: radius,
            transform: nil
        )
    }

    private func applyAppearance() {
        switch mode {
        case .worktree:
            let fill = HTColors.accent.withAlphaComponent(0.16)
            let stroke = HTColors.accent.withAlphaComponent(0.55)
            layer?.backgroundColor = fill.resolvedCGColor(in: self)
            borderLayer.strokeColor = stroke.resolvedCGColor(in: self)
            borderLayer.lineDashPattern = nil
            label.textColor = HTColors.accent
        case .local:
            layer?.backgroundColor = HTColors.islandElevated.resolvedCGColor(in: self)
            borderLayer.strokeColor = HTColors.textTertiary.withAlphaComponent(0.70).resolvedCGColor(in: self)
            borderLayer.lineDashPattern = [3, 2]
            label.textColor = HTColors.textSecondary
        }
        updateBorderPath()
    }
}
