import AppKit
import QuartzCore

/// Vector Bifrost Hammer logo matching `Packaging/AppIcon.svg` with native CoreAnimation
/// facet layers and Split-Flap nod/flash reactions.
@MainActor
final class HTBifrostHammerView: NSView, HTThemeRefreshable {
    enum Style {
        /// Pure hammer facets (no background tile) for toolbars and the `AIDE` capsule.
        case glyph
        /// Rounded squircle icon tile with subtle dark canvas, specular crown, and glass rim.
        case appIconTile
    }

    var onTap: (() -> Void)? {
        didSet { updateCursorTracking() }
    }

    private let style: Style
    private let contentLayer = CALayer()
    private let bgLayer = CAGradientLayer()
    private let bgMaskLayer = CAShapeLayer()
    private let rimLayer = CAShapeLayer()

    private let shaftGrad = CAGradientLayer()
    private let shaftMask = CAShapeLayer()
    private let leftGrad = CAGradientLayer()
    private let leftMask = CAShapeLayer()
    private let rightGrad = CAGradientLayer()
    private let rightMask = CAShapeLayer()
    private let crownLayer = CAShapeLayer()
    private let boltLayer = CAShapeLayer()

    private var hoverTrackingArea: NSTrackingArea?
    private var isHovered = false
    private var isPressed = false

    init(style: Style) {
        self.style = style
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        setupLayers()
        refreshTheme()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupLayers() {
        guard let root = layer else { return }
        root.masksToBounds = false
        contentLayer.masksToBounds = false
        root.addSublayer(contentLayer)

        if style == .appIconTile {
            bgLayer.colors = [
                NSColor(srgbRed: 0.075, green: 0.106, blue: 0.169, alpha: 1).cgColor,
                NSColor(srgbRed: 0.051, green: 0.067, blue: 0.098, alpha: 1).cgColor,
                NSColor(srgbRed: 0.110, green: 0.067, blue: 0.098, alpha: 1).cgColor,
            ]
            bgLayer.locations = [0.0, 0.5, 1.0]
            bgLayer.startPoint = CGPoint(x: 0.12, y: 0.93)
            bgLayer.endPoint = CGPoint(x: 0.88, y: 0.07)
            bgLayer.mask = bgMaskLayer
            contentLayer.addSublayer(bgLayer)
        }

        // Handle (tapered titanium)
        shaftGrad.colors = [
            NSColor(srgbRed: 0.973, green: 0.980, blue: 0.988, alpha: 1).cgColor,
            NSColor(srgbRed: 0.796, green: 0.835, blue: 0.882, alpha: 1).cgColor,
            NSColor(srgbRed: 0.392, green: 0.455, blue: 0.545, alpha: 1).cgColor,
        ]
        shaftGrad.locations = [0.0, 0.55, 1.0]
        shaftGrad.startPoint = CGPoint(x: 0.5, y: 1.0)
        shaftGrad.endPoint = CGPoint(x: 0.5, y: 0.0)
        shaftGrad.mask = shaftMask
        contentLayer.addSublayer(shaftGrad)

        // Left Bifrost facet (cyan -> royal blue)
        leftGrad.colors = [
            NSColor(srgbRed: 0.729, green: 0.902, blue: 0.992, alpha: 1).cgColor,
            NSColor(srgbRed: 0.220, green: 0.741, blue: 0.973, alpha: 1).cgColor,
            NSColor(srgbRed: 0.114, green: 0.306, blue: 0.847, alpha: 1).cgColor,
        ]
        leftGrad.locations = [0.0, 0.42, 1.0]
        leftGrad.startPoint = CGPoint(x: 0.15, y: 0.90)
        leftGrad.endPoint = CGPoint(x: 0.55, y: 0.40)
        leftGrad.mask = leftMask
        contentLayer.addSublayer(leftGrad)

        // Right Bifrost facet (rose -> ember orange)
        rightGrad.colors = [
            NSColor(srgbRed: 0.996, green: 0.804, blue: 0.827, alpha: 1).cgColor,
            NSColor(srgbRed: 0.984, green: 0.443, blue: 0.522, alpha: 1).cgColor,
            NSColor(srgbRed: 0.918, green: 0.345, blue: 0.047, alpha: 1).cgColor,
        ]
        rightGrad.locations = [0.0, 0.42, 1.0]
        rightGrad.startPoint = CGPoint(x: 0.55, y: 0.90)
        rightGrad.endPoint = CGPoint(x: 0.90, y: 0.40)
        rightGrad.mask = rightMask
        contentLayer.addSublayer(rightGrad)

        if style == .appIconTile {
            crownLayer.fillColor = NSColor.white.withAlphaComponent(0.36).cgColor
            contentLayer.addSublayer(crownLayer)

            rimLayer.fillColor = NSColor.clear.cgColor
            rimLayer.strokeColor = NSColor.white.withAlphaComponent(0.16).cgColor
            contentLayer.addSublayer(rimLayer)
        }

        // Negative-space lightning flash layer (dormant until triggered)
        boltLayer.fillColor = NSColor.clear.cgColor
        boltLayer.strokeColor = NSColor.white.cgColor
        boltLayer.lineCap = .round
        boltLayer.lineJoin = .round
        boltLayer.opacity = 0
        contentLayer.addSublayer(boltLayer)
    }

    override func layout() {
        super.layout()
        guard bounds.width > 0, bounds.height > 0 else { return }

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        contentLayer.frame = bounds
        let w = bounds.width
        let h = bounds.height

        // Helper mapping SVG 1024x1024 coordinates (top-left origin) into non-flipped CALayer bounds.
        let pad: CGFloat = (style == .glyph) ? -0.08 : 0.0
        let drawW = w * (1 - pad * 2)
        let drawH = h * (1 - pad * 2)
        let ox = w * pad
        let oy = h * pad
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: ox + (x / 1024.0) * drawW, y: oy + (1.0 - y / 1024.0) * drawH)
        }

        if style == .appIconTile {
            bgLayer.frame = bounds
            let inset = w * (55.0 / 1024.0)
            let rect = bounds.insetBy(dx: inset, dy: inset)
            let cornerRadius = rect.width * 0.252
            let sqPath = CGPath(roundedRect: rect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
            bgMaskLayer.frame = bounds
            bgMaskLayer.path = sqPath

            rimLayer.frame = bounds
            rimLayer.path = sqPath
            rimLayer.lineWidth = max(1.0, w * 0.014)
        }

        // Shaft path
        let shaft = CGMutablePath()
        shaft.move(to: pt(434, 540))
        shaft.addLine(to: pt(590, 540))
        shaft.addLine(to: pt(571, 838))
        shaft.addCurve(to: pt(512, 894), control1: pt(569, 872), control2: pt(544, 894))
        shaft.addCurve(to: pt(453, 838), control1: pt(480, 894), control2: pt(455, 872))
        shaft.closeSubpath()
        shaftGrad.frame = bounds
        shaftMask.frame = bounds
        shaftMask.path = shaft

        // Left facet path
        let left = CGMutablePath()
        left.move(to: pt(214, 148))
        left.addLine(to: pt(518, 148))
        left.addLine(to: pt(449, 352))
        left.addLine(to: pt(519, 352))
        left.addLine(to: pt(463, 542))
        left.addLine(to: pt(214, 542))
        left.addLine(to: pt(134, 462))
        left.addLine(to: pt(134, 228))
        left.closeSubpath()
        leftGrad.frame = bounds
        leftMask.frame = bounds
        leftMask.path = left

        // Right facet path
        let right = CGMutablePath()
        right.move(to: pt(573, 148))
        right.addLine(to: pt(810, 148))
        right.addLine(to: pt(890, 228))
        right.addLine(to: pt(890, 462))
        right.addLine(to: pt(810, 542))
        right.addLine(to: pt(519, 542))
        right.addLine(to: pt(589, 338))
        right.addLine(to: pt(517, 338))
        right.closeSubpath()
        rightGrad.frame = bounds
        rightMask.frame = bounds
        rightMask.path = right

        if style == .appIconTile {
            let crown = CGMutablePath()
            crown.move(to: pt(214, 148))
            crown.addLine(to: pt(518, 148))
            crown.addLine(to: pt(502, 195))
            crown.addLine(to: pt(235, 195))
            crown.addLine(to: pt(172, 256))
            crown.addLine(to: pt(172, 228))
            crown.closeSubpath()

            crown.move(to: pt(573, 148))
            crown.addLine(to: pt(810, 148))
            crown.addLine(to: pt(852, 228))
            crown.addLine(to: pt(852, 256))
            crown.addLine(to: pt(789, 195))
            crown.addLine(to: pt(559, 195))
            crown.closeSubpath()

            crownLayer.frame = bounds
            crownLayer.path = crown
        }

        // Negative-space lightning bolt line
        let bolt = CGMutablePath()
        bolt.move(to: pt(545, 152))
        bolt.addLine(to: pt(484, 346))
        bolt.addLine(to: pt(552, 346))
        bolt.addLine(to: pt(492, 538))
        boltLayer.frame = bounds
        boltLayer.path = bolt
        boltLayer.lineWidth = max(1.2, w * 0.032)

        CATransaction.commit()
    }

    /// Mechanical vertical split-flap nod + crisp white lightning pulse.
    func playSplitFlapNod() {
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        // White flash along negative-space bolt
        let flash = CAKeyframeAnimation(keyPath: "opacity")
        flash.values = [0.0, 0.95, 0.65, 0.0]
        flash.keyTimes = [0.0, 0.22, 0.55, 1.0]
        flash.duration = 0.34
        flash.timingFunction = CAMediaTimingFunction(name: .easeOut)
        boltLayer.removeAnimation(forKey: "bifrostBoltFlash")
        boltLayer.add(flash, forKey: "bifrostBoltFlash")

        guard !reduceMotion else { return }

        // Crisp vertical flip-nod matching an airport split-flap vane
        var perspective = CATransform3DIdentity
        perspective.m34 = -1.0 / 320.0
        let dip = CATransform3DRotate(perspective, 0.58, 1, 0, 0)
        let dipScaled = CATransform3DScale(dip, 1.04, 0.82, 1.0)
        let bounce = CATransform3DRotate(perspective, -0.14, 1, 0, 0)
        let rest = CATransform3DIdentity

        let nod = CAKeyframeAnimation(keyPath: "transform")
        nod.values = [
            NSValue(caTransform3D: rest),
            NSValue(caTransform3D: dipScaled),
            NSValue(caTransform3D: bounce),
            NSValue(caTransform3D: rest),
        ]
        nod.keyTimes = [0.0, 0.38, 0.72, 1.0]
        nod.duration = 0.28
        nod.timingFunction = CAMediaTimingFunction(name: .easeOut)
        contentLayer.removeAnimation(forKey: "bifrostNod")
        contentLayer.add(nod, forKey: "bifrostNod")
    }

    func refreshTheme() {
        if style == .appIconTile {
            rimLayer.strokeColor = NSColor.white.withAlphaComponent(0.16).cgColor
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshTheme()
    }

    // MARK: - Pointer Interaction

    private func updateCursorTracking() {
        window?.invalidateCursorRects(for: self)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if onTap != nil {
            addCursorRect(bounds, cursor: .pointingHand)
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
    }

    override func mouseEntered(with event: NSEvent) {
        guard onTap != nil else { return }
        isHovered = true
        applyInteractiveScale()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        isPressed = false
        applyInteractiveScale()
    }

    override func mouseDown(with event: NSEvent) {
        guard onTap != nil else {
            super.mouseDown(with: event)
            return
        }
        isPressed = true
        applyInteractiveScale()
    }

    override func mouseUp(with event: NSEvent) {
        guard onTap != nil else {
            super.mouseUp(with: event)
            return
        }
        let local = convert(event.locationInWindow, from: nil)
        let inside = bounds.contains(local)
        isPressed = false
        applyInteractiveScale()
        if inside {
            onTap?()
        }
    }

    private func applyInteractiveScale() {
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let scale: CGFloat = isPressed ? 0.92 : (isHovered ? 1.07 : 1.0)
        guard !reduceMotion else { return }
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.14)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        contentLayer.transform = CATransform3DMakeScale(scale, scale, 1.0)
        CATransaction.commit()
    }
}

/// Native Split-Flap ("Табло вылета") text animator that flips characters one-by-one into
/// a Bifrost-gradient target string (`МОЛОТИЛКА`) and cleanly flips back to the original text.
@MainActor
final class HTSplitFlapAnimator {
    private static let scrambleAlphabet = Array("АБВГДЕЖЗИКЛМНОПРСТУФХЦЧШ01")
    private static let bifrostCyan = NSColor(srgbRed: 0.220, green: 0.741, blue: 0.973, alpha: 1)
    private static let bifrostTitan = NSColor(srgbRed: 0.886, green: 0.910, blue: 0.941, alpha: 1)
    private static let bifrostRose = NSColor(srgbRed: 0.984, green: 0.443, blue: 0.522, alpha: 1)

    private var activeTask: Task<Void, Never>?
    private var currentRestoreHandler: (() -> Void)?

    var isAnimating: Bool {
        activeTask != nil
    }

    func cancel(restore: Bool = true) {
        activeTask?.cancel()
        activeTask = nil
        if restore {
            currentRestoreHandler?()
        }
        currentRestoreHandler = nil
    }

    func run(
        originalText: String,
        targetText: String = "МОЛОТИЛКА",
        font: NSFont,
        baseColor: @escaping () -> NSColor,
        applyAttributed: @escaping (NSAttributedString) -> Void,
        onPeakStart: (() -> Void)? = nil,
        onFinish: (() -> Void)? = nil
    ) {
        cancel(restore: false)

        let restoreClosure: () -> Void = {
            applyAttributed(
                NSAttributedString(
                    string: originalText,
                    attributes: [.font: font, .foregroundColor: baseColor()]
                )
            )
            onFinish?()
        }
        currentRestoreHandler = restoreClosure

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        activeTask = Task { @MainActor [weak self] in
            defer {
                if let self, !Task.isCancelled {
                    self.activeTask = nil
                    self.currentRestoreHandler = nil
                }
            }

            if reduceMotion {
                applyAttributed(Self.gradientString(targetText, font: font))
                onPeakStart?()
                try? await Task.sleep(nanoseconds: 1_300_000_000)
                guard !Task.isCancelled else { return }
                restoreClosure()
                return
            }

            let origChars = Array(originalText)
            let targetChars = Array(targetText)
            let slotCount = max(origChars.count, targetChars.count)

            // Phase 1: Forward split-flap wave (original -> scramble -> flash -> Bifrost target)
            let stepMs: UInt64 = 36
            let totalForwardTicks = slotCount + 4
            var peakTriggered = false

            for tick in 0...totalForwardTicks {
                guard !Task.isCancelled else { return }
                let out = NSMutableAttributedString()
                for idx in 0..<slotCount {
                    let delta = tick - idx
                    if delta < 0 {
                        if idx < origChars.count {
                            out.append(NSAttributedString(
                                string: String(origChars[idx]),
                                attributes: [.font: font, .foregroundColor: baseColor()]
                            ))
                        }
                    } else if delta == 0 || delta == 1 {
                        let glyph = Self.scrambleAlphabet[(idx * 7 + tick * 5 + 3) % Self.scrambleAlphabet.count]
                        let muted = baseColor().withAlphaComponent(0.45)
                        out.append(NSAttributedString(
                            string: String(glyph),
                            attributes: [.font: font, .foregroundColor: muted]
                        ))
                    } else if delta == 2 {
                        if idx < targetChars.count {
                            out.append(NSAttributedString(
                                string: String(targetChars[idx]),
                                attributes: [.font: font, .foregroundColor: NSColor.white]
                            ))
                        }
                    } else {
                        if idx < targetChars.count {
                            let color = Self.bifrostColor(at: idx, total: targetChars.count)
                            out.append(NSAttributedString(
                                string: String(targetChars[idx]),
                                attributes: [.font: font, .foregroundColor: color]
                            ))
                        }
                    }
                }
                applyAttributed(out)

                if !peakTriggered && tick >= max(3, slotCount / 2) {
                    peakTriggered = true
                    onPeakStart?()
                }
                try? await Task.sleep(nanoseconds: stepMs * 1_000_000)
            }

            // Hold clean Bifrost target
            applyAttributed(Self.gradientString(targetText, font: font))
            try? await Task.sleep(nanoseconds: 1_350_000_000)
            guard !Task.isCancelled else { return }

            // Phase 2: Reverse split-flap wave back to original text
            let backStepMs: UInt64 = 26
            let totalBackTicks = slotCount + 3
            for tick in 0...totalBackTicks {
                guard !Task.isCancelled else { return }
                let out = NSMutableAttributedString()
                for idx in 0..<slotCount {
                    let delta = tick - idx
                    if delta < 0 {
                        if idx < targetChars.count {
                            let color = Self.bifrostColor(at: idx, total: targetChars.count)
                            out.append(NSAttributedString(
                                string: String(targetChars[idx]),
                                attributes: [.font: font, .foregroundColor: color]
                            ))
                        }
                    } else if delta == 0 {
                        let glyph = Self.scrambleAlphabet[(idx * 5 + tick * 3 + 11) % Self.scrambleAlphabet.count]
                        out.append(NSAttributedString(
                            string: String(glyph),
                            attributes: [.font: font, .foregroundColor: baseColor().withAlphaComponent(0.45)]
                        ))
                    } else {
                        if idx < origChars.count {
                            out.append(NSAttributedString(
                                string: String(origChars[idx]),
                                attributes: [.font: font, .foregroundColor: baseColor()]
                            ))
                        }
                    }
                }
                applyAttributed(out)
                try? await Task.sleep(nanoseconds: backStepMs * 1_000_000)
            }

            guard !Task.isCancelled else { return }
            restoreClosure()
        }
    }

    static func gradientString(_ text: String, font: NSFont) -> NSAttributedString {
        let chars = Array(text)
        let out = NSMutableAttributedString()
        for (idx, ch) in chars.enumerated() {
            out.append(NSAttributedString(
                string: String(ch),
                attributes: [.font: font, .foregroundColor: bifrostColor(at: idx, total: chars.count)]
            ))
        }
        return out
    }

    private static func bifrostColor(at index: Int, total: Int) -> NSColor {
        let t = total > 1 ? CGFloat(index) / CGFloat(total - 1) : 0.5
        if t <= 0.5 {
            return blend(bifrostCyan, bifrostTitan, fraction: t * 2.0)
        } else {
            return blend(bifrostTitan, bifrostRose, fraction: (t - 0.5) * 2.0)
        }
    }

    private static func blend(_ a: NSColor, _ b: NSColor, fraction: CGFloat) -> NSColor {
        let f = max(0, min(1, fraction))
        let ca = a.usingColorSpace(.sRGB) ?? a
        let cb = b.usingColorSpace(.sRGB) ?? b
        return NSColor(
            srgbRed: ca.redComponent + (cb.redComponent - ca.redComponent) * f,
            green: ca.greenComponent + (cb.greenComponent - ca.greenComponent) * f,
            blue: ca.blueComponent + (cb.blueComponent - ca.blueComponent) * f,
            alpha: ca.alphaComponent + (cb.alphaComponent - ca.alphaComponent) * f
        )
    }
}
