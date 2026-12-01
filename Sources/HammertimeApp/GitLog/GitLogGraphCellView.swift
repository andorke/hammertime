import AppKit
import HammertimeCore

@MainActor
enum GitLogGraphHitTarget: Equatable {
    case node(rowIndex: Int)
    case jumpArrow(targetRowIndex: Int)
    case edge(upRow: Int, downRow: Int)
}

@MainActor
struct GitLogLabelPresentationOptions: Equatable {
    var compactReferences: Bool = false
    var showTagNames: Bool = true
    var alignLabelsRight: Bool = false
}

/// CoreGraphics 120fps graph + ref pills + subject cell renderer ported from IntelliJ Platform 261
/// (`SimpleGraphCellPainter.kt`, `GraphCommitCellRenderer.kt`, and `LabelPainter.java`).
@MainActor
final class GitLogCommitCellView: NSTableCellView, HTThemeRefreshable {
    var onHitTarget: ((GitLogGraphHitTarget) -> Void)?
    var onClickOverlayWIP: ((GitLogOverlayNode) -> Void)?

    private var currentRow: GitLogGraphRow?
    private var refGroups: [GitLogRefGroup] = []
    private var branchAnnotation: GitLogBranchAnnotation?
    private var presentationOptions = GitLogLabelPresentationOptions()
    private var highlightQuery: String = ""
    private var highlightIsRegex: Bool = false
    private var highlightMatchCase: Bool = false
    private var graphAreaWidth: CGFloat = 24
    private var isRowSelected: Bool = false

    private static let maxRefLabelLength = 22
    private static let labelCornerRadius: CGFloat = 5.0
    private static let labelHorizontalPadding: CGFloat = 5.0
    private static let labelGap: CGFloat = 4.0

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(
        row: GitLogGraphRow,
        refGroups: [GitLogRefGroup],
        branchAnnotation: GitLogBranchAnnotation?,
        presentationOptions: GitLogLabelPresentationOptions,
        recommendedLaneCount: Int,
        highlightQuery: String,
        highlightIsRegex: Bool,
        highlightMatchCase: Bool,
        isSelected: Bool
    ) {
        self.currentRow = row
        self.refGroups = refGroups
        self.branchAnnotation = branchAnnotation
        self.presentationOptions = presentationOptions
        self.highlightQuery = highlightQuery
        self.highlightIsRegex = highlightIsRegex
        self.highlightMatchCase = highlightMatchCase
        self.isRowSelected = isSelected

        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        let laneW = GitLogGeometry.laneWidth(for: bounds.height > 0 ? bounds.height : GitLogGeometry.defaultRowHeight, backingScale: scale)
        let lanesForRow = max(row.maxLaneIndex + 1, min(recommendedLaneCount, row.maxLaneIndex + 2))
        self.graphAreaWidth = max(laneW, CGFloat(lanesForRow) * laneW + GitLogGeometry.graphTextGap(for: GitLogGeometry.defaultRowHeight))

        self.toolTip = buildTooltip(row: row, refGroups: refGroups, annotation: branchAnnotation)
        needsDisplay = true
    }

    func refreshTheme() {
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let row = currentRow, let overlay = row.overlayNode, point.x > graphAreaWidth {
            onClickOverlayWIP?(overlay)
            super.mouseDown(with: event)
            return
        }
        if point.x <= graphAreaWidth + 4, let hit = elementUnderCursor(at: point) {
            switch hit {
            case .jumpArrow:
                onHitTarget?(hit)
                return
            case .edge:
                if event.clickCount == 1 && event.modifierFlags.contains(.option) {
                    onHitTarget?(hit)
                    return
                }
                if event.clickCount == 2 {
                    onHitTarget?(hit)
                    return
                }
            case .node:
                break
            }
        }
        super.mouseDown(with: event)
    }

    func elementUnderCursor(at point: CGPoint) -> GitLogGraphHitTarget? {
        guard let row = currentRow else { return nil }
        let rowHeight = bounds.height > 0 ? bounds.height : GitLogGeometry.defaultRowHeight
        let scale = window?.backingScaleFactor ?? 2.0
        let laneW = GitLogGeometry.laneWidth(for: rowHeight, backingScale: scale)
        let laneCenter = GitLogGeometry.laneCenterOffset(for: rowHeight, backingScale: scale)
        let midY = GitLogGeometry.alignToPixel(rowHeight / 2.0, scale: scale)
        let radius = GitLogGeometry.circleRadius(for: rowHeight, backingScale: scale)
        let lineW = GitLogGeometry.lineThickness(for: rowHeight, backingScale: scale)

        // 1. Check jump arrows first so clicking a long-edge arrow always jumps cleanly
        for edge in row.edges where edge.hasArrow {
            if let target = edge.targetRowIndex {
                let x1 = CGFloat(edge.positionInCurrentRow) * laneW + laneCenter
                let y1 = midY
                let x2 = CGFloat(edge.positionInOtherRow) * laneW + laneCenter
                let y2 = edge.direction == .down ? (edge.isTerminal ? rowHeight : rowHeight + midY) : (edge.isTerminal ? 0 : midY - rowHeight)
                if pointNearSegment(point, p1: CGPoint(x: x1, y: y1), p2: CGPoint(x: x2, y: y2), tolerance: lineW + 4.0) {
                    return .jumpArrow(targetRowIndex: target)
                }
            }
        }

        // 2. Check nodes
        for node in row.nodes {
            let cx = CGFloat(node.positionInCurrentRow) * laneW + laneCenter
            if hypot(cx - point.x, midY - point.y) <= radius + 2.5 {
                return .node(rowIndex: node.rowIndex)
            }
        }

        // 3. Check edges
        for edge in row.edges {
            let x1 = CGFloat(edge.positionInCurrentRow) * laneW + laneCenter
            let y1 = midY
            let x2 = CGFloat(edge.positionInOtherRow) * laneW + laneCenter
            let y2 = edge.direction == .down ? rowHeight + midY : midY - rowHeight
            if pointNearSegment(point, p1: CGPoint(x: x1, y: y1), p2: CGPoint(x: x2, y: y2), tolerance: lineW + 2.5) {
                return .edge(upRow: edge.edgeUpNodeIndex, downRow: edge.edgeDownNodeIndex)
            }
        }

        return nil
    }

    private func pointNearSegment(_ p: CGPoint, p1: CGPoint, p2: CGPoint, tolerance: CGFloat) -> Bool {
        let segLen = hypot(p1.x - p2.x, p1.y - p2.y)
        if segLen < 0.001 {
            return hypot(p.x - p1.x, p.y - p1.y) <= tolerance
        }
        return hypot(p1.x - p.x, p1.y - p.y) + hypot(p2.x - p.x, p2.y - p.y) <= segLen + tolerance
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext,
              let row = currentRow else { return }

        let rowHeight = bounds.height
        let scale = window?.backingScaleFactor ?? 2.0

        // 1. Draw graph lanes, edges, arrows, and nodes (clipped to cell bounds so doubled diagonals dock seamlessly)
        ctx.saveGState()
        ctx.clip(to: bounds)
        drawGraph(in: ctx, row: row, rowHeight: rowHeight, scale: scale)
        ctx.restoreGState()

        // 2. Compute label pills layout (left of subject or right-aligned)
        let contentStartX = graphAreaWidth
        let availableContentW = max(0, bounds.width - contentStartX - 6)
        guard availableContentW > 8 else { return }

        let badgeSpecs = buildBadgeSpecs(availableWidth: availableContentW)
        let totalBadgesWidth = badgeSpecs.reduce(CGFloat(0)) { acc, item in
            acc + item.width + Self.labelGap
        }

        let subjectStartX: CGFloat
        let subjectMaxWidth: CGFloat
        let badgesOriginX: CGFloat

        if presentationOptions.alignLabelsRight {
            badgesOriginX = max(contentStartX, bounds.width - 6 - totalBadgesWidth)
            subjectStartX = contentStartX
            subjectMaxWidth = max(24, badgesOriginX - contentStartX - (badgeSpecs.isEmpty ? 0 : 6))
        } else {
            badgesOriginX = contentStartX
            subjectStartX = contentStartX + (badgeSpecs.isEmpty ? 0 : totalBadgesWidth + 2)
            subjectMaxWidth = max(24, bounds.width - 6 - subjectStartX)
        }

        // Draw subject text
        let subjectText: String
        let isWipOrLoading: Bool
        if let overlay = row.overlayNode {
            subjectText = overlay.title
            isWipOrLoading = true
        } else if let commit = row.commit {
            subjectText = commit.isMetadataLoaded ? commit.subject : "Loading…"
            isWipOrLoading = !commit.isMetadataLoaded
        } else {
            subjectText = ""
            isWipOrLoading = false
        }

        if !subjectText.isEmpty && subjectMaxWidth > 8 {
            drawSubject(
                subjectText,
                in: CGRect(x: subjectStartX, y: 0, width: subjectMaxWidth, height: rowHeight),
                isItalic: isWipOrLoading,
                isCollapsed: row.isCollapsedFragment
            )
        }

        // Draw ref pills
        if !badgeSpecs.isEmpty {
            var cursorX = badgesOriginX
            for spec in badgeSpecs {
                let pillH: CGFloat = min(rowHeight - 6, 17.5)
                let pillY = floor((rowHeight - pillH) / 2.0)
                let rect = CGRect(x: cursorX, y: pillY, width: spec.width, height: pillH)
                drawBadge(spec, in: rect, context: ctx)
                cursorX += spec.width + Self.labelGap
            }
        }
    }

    // MARK: - Graph Drawing (IntelliJ SimpleGraphCellPainter port)

    private func drawGraph(
        in ctx: CGContext,
        row: GitLogGraphRow,
        rowHeight: CGFloat,
        scale: CGFloat
    ) {
        let laneW = GitLogGeometry.laneWidth(for: rowHeight, backingScale: scale)
        let laneCenter = GitLogGeometry.laneCenterOffset(for: rowHeight, backingScale: scale)
        let midY = GitLogGeometry.alignToPixel(rowHeight / 2.0, scale: scale)
        let lineW = GitLogGeometry.lineThickness(for: rowHeight, backingScale: scale)
        let selectedLineW = GitLogGeometry.selectedLineThickness(for: rowHeight, backingScale: scale)
        let radius = GitLogGeometry.circleRadius(for: rowHeight, backingScale: scale)
        let selectedRadius = radius + (selectedLineW - lineW) / 2.0

        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        // Pass 1: unselected edges
        for edge in row.edges where !edge.isSelected {
            drawEdge(
                edge,
                in: ctx,
                color: GitLogGeometry.laneColor(for: edge.colorId),
                lineWidth: lineW,
                laneW: laneW,
                laneCenter: laneCenter,
                midY: midY,
                rowHeight: rowHeight,
                radius: radius
            )
        }

        // Pass 2: selected edges halo (2.5pt) then colored core (1.5pt)
        let selectedEdges = row.edges.filter(\.isSelected)
        if !selectedEdges.isEmpty {
            let halo = GitLogGeometry.selectionHaloColor()
            for edge in selectedEdges {
                drawEdge(
                    edge,
                    in: ctx,
                    color: halo,
                    lineWidth: selectedLineW,
                    laneW: laneW,
                    laneCenter: laneCenter,
                    midY: midY,
                    rowHeight: rowHeight,
                    radius: radius
                )
            }
            for edge in selectedEdges {
                drawEdge(
                    edge,
                    in: ctx,
                    color: GitLogGeometry.laneColor(for: edge.colorId),
                    lineWidth: lineW,
                    laneW: laneW,
                    laneCenter: laneCenter,
                    midY: midY,
                    rowHeight: rowHeight,
                    radius: radius
                )
            }
        }

        // Pass 3: nodes drawn on top of edges
        for node in row.nodes {
            let cx = CGFloat(node.positionInCurrentRow) * laneW + laneCenter
            let color = GitLogGeometry.laneColor(for: node.colorId)
            if node.isSelected {
                drawNode(
                    node.nodeType,
                    center: CGPoint(x: cx, y: midY),
                    radius: selectedRadius,
                    color: GitLogGeometry.selectionHaloColor(),
                    lineWidth: selectedLineW,
                    in: ctx
                )
            }
            drawNode(
                node.nodeType,
                center: CGPoint(x: cx, y: midY),
                radius: radius,
                color: color,
                lineWidth: lineW,
                in: ctx
            )
        }
    }

    private func drawEdge(
        _ edge: GitLogEdgePrintElement,
        in ctx: CGContext,
        color: NSColor,
        lineWidth: CGFloat,
        laneW: CGFloat,
        laneCenter: CGFloat,
        midY: CGFloat,
        rowHeight: CGFloat,
        radius: CGFloat
    ) {
        let isDown = edge.direction == .down
        let x1 = CGFloat(edge.positionInCurrentRow) * laneW + laneCenter
        let y1 = midY

        let x2: CGFloat
        let y2: CGFloat
        let arrowStartX: CGFloat
        let arrowStartY: CGFloat

        if edge.positionInCurrentRow == edge.positionInOtherRow {
            let gap: CGFloat = edge.isTerminal ? (radius / 2.0 + 1.5) : 0.0
            x2 = x1
            y2 = isDown ? (rowHeight - gap) : gap
            arrowStartX = x1
            arrowStartY = y2
        } else {
            // Paint non-vertical lines twice the size to dock seamlessly across cell boundaries (SimpleGraphCellPainter.kt)
            x2 = CGFloat(edge.positionInOtherRow) * laneW + laneCenter
            y2 = isDown ? (rowHeight + midY) : (midY - rowHeight)
            arrowStartX = (x1 + x2) / 2.0
            arrowStartY = (y1 + y2) / 2.0
        }

        ctx.saveGState()
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(lineWidth)

        if edge.lineStyle == .dashed && !edge.hasArrow {
            let edgeLength = (x1 == x2) ? rowHeight : hypot(x1 - x2, y1 - y2)
            let dashCount = max(1, Int(floor(edgeLength / rowHeight)))
            let spaceLen = max(2.0, rowHeight / 2.0 - 2.0)
            let dashLen = max(2.0, edgeLength / CGFloat(dashCount) - spaceLen)
            ctx.setLineDash(phase: dashLen / 2.0, lengths: [dashLen, spaceLen])
        } else {
            ctx.setLineDash(phase: 0, lengths: [])
        }

        ctx.beginPath()
        ctx.move(to: CGPoint(x: x1, y: y1))
        ctx.addLine(to: CGPoint(x: x2, y: y2))
        ctx.strokePath()

        if edge.hasArrow {
            ctx.setLineDash(phase: 0, lengths: [])
            let arrowLen = GitLogGeometry.arrowLengthRatio * rowHeight
            let (ax1, ay1) = rotateVector(
                fromX: x1, fromY: y1,
                centerX: arrowStartX, centerY: arrowStartY,
                cos: GitLogGeometry.arrowAngleCos, sin: GitLogGeometry.arrowAngleSin,
                length: arrowLen
            )
            let (ax2, ay2) = rotateVector(
                fromX: x1, fromY: y1,
                centerX: arrowStartX, centerY: arrowStartY,
                cos: GitLogGeometry.arrowAngleCos, sin: -GitLogGeometry.arrowAngleSin,
                length: arrowLen
            )
            ctx.beginPath()
            ctx.move(to: CGPoint(x: arrowStartX, y: arrowStartY))
            ctx.addLine(to: CGPoint(x: ax1, y: ay1))
            ctx.move(to: CGPoint(x: arrowStartX, y: arrowStartY))
            ctx.addLine(to: CGPoint(x: ax2, y: ay2))
            ctx.strokePath()
        }

        ctx.restoreGState()
    }

    private func drawNode(
        _ type: GitLogNodePrintType,
        center: CGPoint,
        radius: CGFloat,
        color: NSColor,
        lineWidth: CGFloat,
        in ctx: CGContext
    ) {
        let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        ctx.saveGState()
        switch type {
        case .fill:
            ctx.setFillColor(color.cgColor)
            ctx.fillEllipse(in: rect)

        case .headOutlineAndFill:
            let outerR = radius + 1.5
            let outerRect = CGRect(x: center.x - outerR, y: center.y - outerR, width: outerR * 2, height: outerR * 2)
            ctx.setFillColor(HTColors.islandSurface.cgColor)
            ctx.fillEllipse(in: outerRect)
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(max(1.6, lineWidth))
            ctx.strokeEllipse(in: outerRect)
            let innerR = max(2.0, radius - 1.3)
            let innerRect = CGRect(x: center.x - innerR, y: center.y - innerR, width: innerR * 2, height: innerR * 2)
            ctx.setFillColor(color.cgColor)
            ctx.fillEllipse(in: innerRect)

        case .outline:
            ctx.setFillColor(HTColors.islandSurface.cgColor)
            ctx.fillEllipse(in: rect)
            ctx.setStrokeColor(HTColors.textSecondary.cgColor)
            ctx.setLineWidth(max(1.4, lineWidth))
            ctx.strokeEllipse(in: rect)

        case .wip:
            let outerR = radius + 1.2
            let outerRect = CGRect(x: center.x - outerR, y: center.y - outerR, width: outerR * 2, height: outerR * 2)
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(1.6)
            ctx.setLineDash(phase: 0, lengths: [2.5, 2.0])
            ctx.strokeEllipse(in: outerRect)
            ctx.setLineDash(phase: 0, lengths: [])
            let dotR = max(2.0, radius * 0.55)
            let dotRect = CGRect(x: center.x - dotR, y: center.y - dotR, width: dotR * 2, height: dotR * 2)
            ctx.setFillColor(color.cgColor)
            ctx.fillEllipse(in: dotRect)
        }
        ctx.restoreGState()
    }

    private func rotateVector(
        fromX x: CGFloat, fromY y: CGFloat,
        centerX cx: CGFloat, centerY cy: CGFloat,
        cos: CGFloat, sin: CGFloat,
        length: CGFloat
    ) -> (CGFloat, CGFloat) {
        let tx = x - cx
        let ty = y - cy
        let d = hypot(tx, ty)
        guard d > 0.0001 else { return (cx, cy) }
        let sx = length * tx / d
        let sy = length * ty / d
        let rx = sx * cos - sy * sin
        let ry = sx * sin + sy * cos
        return (rx + cx, ry + cy)
    }

    // MARK: - Ref Pills (LabelPainter port)

    private struct BadgeDrawSpec {
        let text: String
        let width: CGFloat
        let fillColor: NSColor
        let borderColor: NSColor
        let textColor: NSColor
        let dotColor: NSColor?
        let isDashedBorder: Bool
    }

    private func buildBadgeSpecs(availableWidth: CGFloat) -> [BadgeDrawSpec] {
        var specs: [BadgeDrawSpec] = []
        let font = HTTypography.micro
        let maxTotalBadgeBudget = presentationOptions.compactReferences
            ? min(availableWidth * 0.32, 160)
            : max(availableWidth * 0.45, availableWidth - 90)

        var usedWidth: CGFloat = 0

        if let overlay = currentRow?.overlayNode {
            let label = overlay.isWorktree ? "WT · \(shorten(overlay.branchName))" : "Local · \(shorten(overlay.branchName))"
            let fill = overlay.isWorktree ? HTColors.accent.withAlphaComponent(0.18) : HTColors.islandElevated
            let border = overlay.isWorktree ? HTColors.accent.withAlphaComponent(0.45) : HTColors.hairline
            let textCol = overlay.isWorktree ? HTColors.accent : HTColors.textPrimary
            let dotCol = overlay.agentStatus.map(statusDotColor)
            let w = measureBadgeWidth(label, font: font, hasDot: dotCol != nil)
            specs.append(BadgeDrawSpec(
                text: label,
                width: w,
                fillColor: fill,
                borderColor: border,
                textColor: textCol,
                dotColor: dotCol,
                isDashedBorder: !overlay.isWorktree
            ))
            usedWidth += w + Self.labelGap

            if let agentName = overlay.agentName {
                let agentW = measureBadgeWidth(agentName, font: font, hasDot: false)
                specs.append(BadgeDrawSpec(
                    text: agentName,
                    width: agentW,
                    fillColor: HTColors.islandElevated,
                    borderColor: HTColors.hairline,
                    textColor: HTColors.textSecondary,
                    dotColor: nil,
                    isDashedBorder: false
                ))
            }
            return specs
        }

        let groupsToRender: [GitLogRefGroup]
        let overflowCount: Int
        if presentationOptions.compactReferences && refGroups.count > 1 {
            groupsToRender = [refGroups[0]]
            overflowCount = refGroups.count - 1
        } else {
            groupsToRender = refGroups
            overflowCount = 0
        }

        for (index, group) in groupsToRender.enumerated() {
            let labelText: String
            if group.kind == .tag && !presentationOptions.showTagNames {
                labelText = group.displayName.isEmpty ? "tag" : group.displayName
            } else {
                labelText = shorten(group.displayName)
            }

            let style = badgeColors(for: group)
            let w = measureBadgeWidth(labelText, font: font, hasDot: style.dotColor != nil)
            if index > 0 && usedWidth + w > maxTotalBadgeBudget {
                let rem = groupsToRender.count - index + overflowCount
                let moreText = "+\(rem)"
                let moreW = measureBadgeWidth(moreText, font: font, hasDot: false)
                specs.append(BadgeDrawSpec(
                    text: moreText,
                    width: moreW,
                    fillColor: HTColors.islandElevated,
                    borderColor: HTColors.hairline,
                    textColor: HTColors.textSecondary,
                    dotColor: nil,
                    isDashedBorder: false
                ))
                return specs
            }
            specs.append(BadgeDrawSpec(
                text: labelText,
                width: w,
                fillColor: style.fill,
                borderColor: style.border,
                textColor: style.text,
                dotColor: style.dotColor,
                isDashedBorder: style.isDashed
            ))
            usedWidth += w + Self.labelGap
        }

        if overflowCount > 0 {
            let moreText = "+\(overflowCount)"
            let moreW = measureBadgeWidth(moreText, font: font, hasDot: false)
            specs.append(BadgeDrawSpec(
                text: moreText,
                width: moreW,
                fillColor: HTColors.islandElevated,
                borderColor: HTColors.hairline,
                textColor: HTColors.textSecondary,
                dotColor: nil,
                isDashedBorder: false
            ))
        }

        if let ann = branchAnnotation, let agentName = ann.agentName {
            let dot = ann.agentStatus.map(statusDotColor) ?? HTColors.signalLive
            let w = measureBadgeWidth(agentName, font: font, hasDot: true)
            if usedWidth + w <= maxTotalBadgeBudget + 60 {
                specs.append(BadgeDrawSpec(
                    text: agentName,
                    width: w,
                    fillColor: HTColors.islandElevated,
                    borderColor: HTColors.hairline,
                    textColor: HTColors.textSecondary,
                    dotColor: dot,
                    isDashedBorder: false
                ))
            }
        }

        return specs
    }

    private func badgeColors(for group: GitLogRefGroup) -> (fill: NSColor, border: NSColor, text: NSColor, dotColor: NSColor?, isDashed: Bool) {
        if group.isCurrentHead || group.kind == .head {
            return (
                fill: HTColors.accent.withAlphaComponent(0.20),
                border: HTColors.accent.withAlphaComponent(0.50),
                text: HTColors.accent,
                dotColor: HTColors.accent,
                isDashed: false
            )
        }
        switch group.kind {
        case .worktree:
            return (
                fill: HTColors.accent.withAlphaComponent(0.14),
                border: HTColors.accent.withAlphaComponent(0.38),
                text: HTColors.textPrimary,
                dotColor: HTColors.signalLive,
                isDashed: false
            )
        case .localBranch:
            return (
                fill: HTColors.islandElevated,
                border: HTColors.hairline,
                text: HTColors.textPrimary,
                dotColor: group.isCombinedLocalRemote ? HTColors.signalLive : HTColors.accent.withAlphaComponent(0.8),
                isDashed: false
            )
        case .remoteBranch:
            return (
                fill: HTColors.islandElevated.withAlphaComponent(0.85),
                border: HTColors.hairline,
                text: HTColors.textSecondary,
                dotColor: GitLogGeometry.laneColor(for: 3),
                isDashed: false
            )
        case .tag:
            return (
                fill: HTColors.signalAttention.withAlphaComponent(0.12),
                border: HTColors.signalAttention.withAlphaComponent(0.30),
                text: HTColors.textSecondary,
                dotColor: HTColors.signalAttention,
                isDashed: false
            )
        case .head:
            return (HTColors.accent.withAlphaComponent(0.2), HTColors.accent, HTColors.accent, HTColors.accent, false)
        }
    }

    private func statusDotColor(_ status: AgentSessionStatus) -> NSColor {
        switch status {
        case .working: return HTColors.signalLive
        case .needsInput: return HTColors.signalAttention
        case .error: return HTColors.signalError
        case .done, .idle: return HTColors.textTertiary
        }
    }

    private func measureBadgeWidth(_ text: String, font: NSFont, hasDot: Bool) -> CGFloat {
        let textW = (text as NSString).size(withAttributes: [.font: font]).width
        let dotW: CGFloat = hasDot ? 9.0 : 0.0
        return ceil(textW + dotW + Self.labelHorizontalPadding * 2)
    }

    private func drawBadge(_ spec: BadgeDrawSpec, in rect: CGRect, context ctx: CGContext) {
        let path = CGPath(roundedRect: rect, cornerWidth: Self.labelCornerRadius, cornerHeight: Self.labelCornerRadius, transform: nil)
        ctx.saveGState()
        ctx.addPath(path)
        ctx.setFillColor(spec.fillColor.cgColor)
        ctx.fillPath()

        ctx.addPath(path)
        ctx.setStrokeColor(spec.borderColor.cgColor)
        ctx.setLineWidth(1.0)
        if spec.isDashedBorder {
            ctx.setLineDash(phase: 0, lengths: [3.0, 2.0])
        }
        ctx.strokePath()
        ctx.restoreGState()

        var textX = rect.minX + Self.labelHorizontalPadding
        if let dotColor = spec.dotColor {
            let dotSize: CGFloat = 5.0
            let dotRect = CGRect(x: textX, y: rect.midY - dotSize / 2.0, width: dotSize, height: dotSize)
            ctx.saveGState()
            ctx.setFillColor(dotColor.cgColor)
            ctx.fillEllipse(in: dotRect)
            ctx.restoreGState()
            textX += 8.0
        }

        let font = HTTypography.micro
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: spec.textColor,
        ]
        let textSize = (spec.text as NSString).size(withAttributes: attrs)
        let textY = floor(rect.midY - textSize.height / 2.0)
        (spec.text as NSString).draw(at: CGPoint(x: textX, y: textY), withAttributes: attrs)
    }

    private func drawSubject(
        _ subject: String,
        in rect: CGRect,
        isItalic: Bool,
        isCollapsed: Bool
    ) {
        let baseFont: NSFont
        if isItalic {
            baseFont = NSFontManager.shared.convert(HTTypography.control, toHaveTrait: .italicFontMask)
        } else if isCollapsed {
            baseFont = HTTypography.bodyMedium
        } else {
            baseFont = HTTypography.control
        }

        let textColor: NSColor = isRowSelected
            ? HTColors.textPrimary
            : (isItalic ? HTColors.textSecondary : HTColors.textPrimary)

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail

        let display = isCollapsed ? "\(subject)  […]" : subject
        let attributed = NSMutableAttributedString(
            string: display,
            attributes: [
                .font: baseFont,
                .foregroundColor: textColor,
                .paragraphStyle: paragraph,
            ]
        )

        let query = highlightQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty {
            let nsDisplay = display as NSString
            let fullRange = NSRange(location: 0, length: nsDisplay.length)
            let highlightBg = HTColors.signalAttention.withAlphaComponent(0.32)
            if highlightIsRegex {
                let opts: NSRegularExpression.Options = highlightMatchCase ? [] : [.caseInsensitive]
                if let regex = try? NSRegularExpression(pattern: query, options: opts) {
                    for match in regex.matches(in: display, range: fullRange) {
                        attributed.addAttribute(.backgroundColor, value: highlightBg, range: match.range)
                    }
                }
            } else {
                let opts: NSString.CompareOptions = highlightMatchCase ? [] : [.caseInsensitive]
                var searchRange = fullRange
                while searchRange.location < nsDisplay.length {
                    let found = nsDisplay.range(of: query, options: opts, range: searchRange)
                    if found.location == NSNotFound || found.length == 0 { break }
                    attributed.addAttribute(.backgroundColor, value: highlightBg, range: found)
                    let nextLoc = found.location + found.length
                    searchRange = NSRange(location: nextLoc, length: nsDisplay.length - nextLoc)
                }
            }
        }

        let textHeight = attributed.size().height
        let drawRect = CGRect(
            x: rect.minX,
            y: floor(rect.midY - textHeight / 2.0),
            width: rect.width,
            height: ceil(textHeight)
        )
        attributed.draw(in: drawRect)
    }

    private func shorten(_ raw: String) -> String {
        guard raw.count > Self.maxRefLabelLength else { return raw }
        let prefix = raw.prefix(Self.maxRefLabelLength - 1)
        return "\(prefix)…"
    }

    private func buildTooltip(
        row: GitLogGraphRow,
        refGroups: [GitLogRefGroup],
        annotation: GitLogBranchAnnotation?
    ) -> String? {
        if let overlay = row.overlayNode {
            var parts = ["\(overlay.isWorktree ? "Worktree" : "Local") · \(overlay.branchName)", overlay.title]
            if let agent = overlay.agentName { parts.append("Agent: \(agent)") }
            return parts.joined(separator: "\n")
        }
        guard let commit = row.commit else { return nil }
        var lines: [String] = []
        if !refGroups.isEmpty {
            let names = refGroups.flatMap { $0.refs.map(\.name) }
            lines.append("Refs: \(names.joined(separator: ", "))")
        }
        if let ann = annotation, let agent = ann.agentName {
            lines.append("Active Agent: \(agent) (\(ann.isWorktree ? "WT" : "Local"))")
        }
        lines.append("\(commit.shortHash) · \(commit.subject)")
        return lines.joined(separator: "\n")
    }
}
