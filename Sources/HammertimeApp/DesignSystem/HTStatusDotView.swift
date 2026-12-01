import AppKit
import QuartzCore

@MainActor
final class HTStatusDotView: NSView, HTThemeRefreshable {
    enum Status: Sendable, Equatable {
        case idle
        case running
        case attention
        case error
    }

    private static let pulseAnimationKey = "ht.statusDot.opacityPulse"

    var status: Status {
        didSet {
            guard status != oldValue else { return }
            applyAppearance()
            updatePulseAnimation()
        }
    }

    private let dotSize: CGFloat
    private nonisolated(unsafe) var reduceMotionObserver: NSObjectProtocol?

    init(status: Status = .idle, size: CGFloat = HTDesignTokens.Metrics.statusDotSize) {
        self.status = status
        self.dotSize = size
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .vertical)

        layer?.cornerRadius = size / 2
        layer?.masksToBounds = true

        reduceMotionObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.updatePulseAnimation()
            }
        }

        applyAppearance()
        updatePulseAnimation()
    }

    deinit {
        if let observer = reduceMotionObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: dotSize, height: dotSize)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updatePulseAnimation()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshTheme()
    }

    func refreshTheme() {
        applyAppearance()
    }

    private func resolvedStatusColor() -> NSColor {
        switch status {
        case .idle:
            return HTColors.textTertiary
        case .running:
            return HTColors.signalLive
        case .attention:
            return HTColors.signalAttention
        case .error:
            return HTColors.signalError
        }
    }

    private func applyAppearance() {
        layer?.cornerRadius = dotSize / 2
        layer?.backgroundColor = resolvedStatusColor().resolvedCGColor(in: self)
        setAccessibilityLabel("Agent status: \(status)")
    }

    private func updatePulseAnimation() {
        guard let layer else { return }
        layer.removeAnimation(forKey: Self.pulseAnimationKey)
        layer.opacity = 1.0

        guard window != nil,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            return
        }

        let duration: CFTimeInterval
        switch status {
        case .running:
            duration = 1.15
        case .attention:
            duration = 0.85
        case .idle, .error:
            return
        }

        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 1.0
        pulse.toValue = 0.38
        pulse.duration = duration
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer.add(pulse, forKey: Self.pulseAnimationKey)
    }
}
