import AppKit

@MainActor
final class HTSegmentedPillView: NSView, HTThemeRefreshable {
    struct Item: Identifiable, Sendable, Equatable {
        let id: String
        let title: String
        let lucideName: String?
        let symbolName: String?

        init(
            id: String,
            title: String,
            lucideName: String? = nil,
            symbolName: String? = nil
        ) {
            self.id = id
            self.title = title
            self.lucideName = lucideName
            self.symbolName = symbolName
        }
    }

    var onSelect: ((String) -> Void)?

    private(set) var items: [Item] = []
    private(set) var selectedID: String?

    private let stack = NSStackView()
    private var segmentButtons: [String: SegmentButton] = [:]

    init(items: [Item] = [], selectedID: String? = nil) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = HTDesignTokens.Radius.m
        layer?.cornerCurve = .continuous
        layer?.borderWidth = HTDesignTokens.Metrics.islandBorderWidth
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)

        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = HTDesignTokens.Spacing.xxs
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(greaterThanOrEqualToConstant: HTDesignTokens.Metrics.segmentedPillHeight),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
        ])

        setItems(items, selectedID: selectedID)
        applyAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var mouseDownCanMoveWindow: Bool { false }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshTheme()
    }

    func setItems(_ newItems: [Item], selectedID: String? = nil) {
        items = newItems
        for view in stack.arrangedSubviews {
            stack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        segmentButtons.removeAll()

        for item in newItems {
            let button = SegmentButton(item: item)
            button.target = self
            button.action = #selector(segmentClicked(_:))
            stack.addArrangedSubview(button)
            segmentButtons[item.id] = button
        }

        let resolvedSelected = selectedID ?? self.selectedID ?? newItems.first?.id
        select(id: resolvedSelected, notify: false)
    }

    func select(id: String?, notify: Bool = false) {
        let resolved: String?
        if let id, segmentButtons[id] != nil {
            resolved = id
        } else {
            resolved = items.first?.id
        }
        selectedID = resolved

        for (itemID, button) in segmentButtons {
            button.isSelectedSegment = (itemID == resolved)
        }

        if notify, let resolved {
            onSelect?(resolved)
        }
    }

    func refreshTheme() {
        applyAppearance()
        for button in segmentButtons.values {
            button.refreshTheme()
        }
    }

    @objc private func segmentClicked(_ sender: SegmentButton) {
        guard sender.itemID != selectedID else { return }
        select(id: sender.itemID, notify: true)
    }

    private func applyAppearance() {
        layer?.backgroundColor = HTColors.canvasFrame.resolvedCGColor(in: self)
        layer?.borderColor = HTColors.hairline.resolvedCGColor(in: self)
    }

    @MainActor
    private final class SegmentButton: NSButton, HTThemeRefreshable {
        let itemID: String
        var isSelectedSegment = false {
            didSet {
                guard isSelectedSegment != oldValue else { return }
                applyAppearance()
            }
        }

        private var isHovered = false
        private var hoverTrackingArea: NSTrackingArea?

        init(item: Item) {
            self.itemID = item.id
            super.init(frame: .zero)
            title = item.title
            font = HTTypography.captionMedium
            isBordered = false
            bezelStyle = .regularSquare
            focusRingType = .none
            wantsLayer = true
            layer?.cornerRadius = HTDesignTokens.Radius.s
            layer?.cornerCurve = .continuous
            translatesAutoresizingMaskIntoConstraints = false
            setContentHuggingPriority(.required, for: .horizontal)

            if let lucideName = item.lucideName,
               let icon = HammertimeIcons.lucide(lucideName, size: 12, fallbackSymbol: item.symbolName) {
                image = icon
                imageScaling = .scaleProportionallyDown
                imagePosition = item.title.isEmpty ? .imageOnly : .imageLeading
                imageHugsTitle = true
            } else if let symbolName = item.symbolName {
                image = NSImage(systemSymbolName: symbolName, accessibilityDescription: item.title)
                symbolConfiguration = .init(pointSize: 11, weight: .medium)
                imagePosition = item.title.isEmpty ? .imageOnly : .imageLeading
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
            return NSSize(width: base.width + 14, height: max(20, base.height + 4))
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

        private func applyAppearance() {
            let textColor: NSColor
            if isSelectedSegment {
                layer?.backgroundColor = HTColors.islandElevated.resolvedCGColor(in: self)
                layer?.borderWidth = HTDesignTokens.Metrics.islandBorderWidth
                layer?.borderColor = HTColors.pillBorder.resolvedCGColor(in: self)
                textColor = HTColors.textPrimary
            } else if isHovered {
                layer?.backgroundColor = HTColors.rowHover.resolvedCGColor(in: self)
                layer?.borderWidth = 0
                layer?.borderColor = nil
                textColor = HTColors.textPrimary
            } else {
                layer?.backgroundColor = NSColor.clear.cgColor
                layer?.borderWidth = 0
                layer?.borderColor = nil
                textColor = HTColors.textSecondary
            }

            contentTintColor = textColor
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            attributedTitle = NSAttributedString(
                string: title,
                attributes: [
                    .font: isSelectedSegment ? HTTypography.captionMedium : HTTypography.caption,
                    .foregroundColor: textColor,
                    .paragraphStyle: paragraph,
                ]
            )
        }
    }
}
