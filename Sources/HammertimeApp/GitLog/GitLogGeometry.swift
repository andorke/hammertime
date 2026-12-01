import AppKit

/// Exact IntelliJ Platform 261 (`PaintParameters.java`) proportions scaled to AppKit row height,
/// paired with 90/8/2 Islands-compatible lane colors.
@MainActor
enum GitLogGeometry {
    static let baseRowHeight: CGFloat = 22.0
    static let defaultRowHeight: CGFloat = 26.0
    static let baseLaneWidth: CGFloat = 16.0
    static let baseCircleRadius: CGFloat = 4.0
    static let baseLineThickness: CGFloat = 1.5
    static let baseSelectedLineThickness: CGFloat = 2.5
    static let baseGraphTextGap: CGFloat = 4.0

    static let arrowAngleCos: CGFloat = sqrt(0.7)
    static let arrowAngleSin: CGFloat = sqrt(0.3)
    static let arrowLengthRatio: CGFloat = 0.3

    static func laneWidth(for rowHeight: CGFloat, backingScale: CGFloat) -> CGFloat {
        alignToPixel((baseLaneWidth * rowHeight) / baseRowHeight, scale: backingScale)
    }

    static func laneCenterOffset(for rowHeight: CGFloat, backingScale: CGFloat) -> CGFloat {
        alignToPixel(laneWidth(for: rowHeight, backingScale: backingScale) / 2.0, scale: backingScale)
    }

    static func circleRadius(for rowHeight: CGFloat, backingScale: CGFloat) -> CGFloat {
        max(3.0, alignToPixel((baseCircleRadius * rowHeight) / baseRowHeight, scale: backingScale))
    }

    static func lineThickness(for rowHeight: CGFloat, backingScale: CGFloat) -> CGFloat {
        max(1.0 / max(1.0, backingScale), alignToPixel((baseLineThickness * rowHeight) / baseRowHeight, scale: backingScale))
    }

    static func selectedLineThickness(for rowHeight: CGFloat, backingScale: CGFloat) -> CGFloat {
        let normal = lineThickness(for: rowHeight, backingScale: backingScale)
        let scaled = alignToPixel((baseSelectedLineThickness * rowHeight) / baseRowHeight, scale: backingScale)
        return max(normal + 1.0, scaled)
    }

    static func graphTextGap(for rowHeight: CGFloat) -> CGFloat {
        max(4.0, (baseGraphTextGap * rowHeight) / baseRowHeight)
    }

    static func alignToPixel(_ value: CGFloat, scale: CGFloat) -> CGFloat {
        let s = max(1.0, scale)
        return floor(value * s) / s
    }

    static func laneColor(for colorId: Int) -> NSColor {
        if colorId == 0 {
            return HTColors.accent
        }
        let isDark = isCurrentAppearanceDark()
        let palette: [UInt32] = isDark
            ? [
                0x528BFF, // 0: main accent blue
                0x4EA870, // 1: muted emerald
                0xD49B4B, // 2: warm amber
                0x9B82DB, // 3: soft violet
                0x4DA6B8, // 4: cool cyan
                0xD96B78, // 5: muted coral
                0x68B39A, // 6: seafoam
                0xC783B8, // 7: orchid
                0x8FA85E, // 8: olive
                0x6F8CE6, // 9: periwinkle
                0xD17E5A, // 10: terracotta
                0x5BA3A8, // 11: slate teal
                0xB59B5E, // 12: ochre
                0x8C7AE6, // 13: iris
                0x59A57C, // 14: jade
                0xC96F8F, // 15: rose
            ]
            : [
                0x2F66D0, // 0: main accent blue
                0x267A47, // 1: emerald
                0xA36818, // 2: amber
                0x6A4DC2, // 3: violet
                0x1E758A, // 4: cyan
                0xB84352, // 5: coral
                0x2A826B, // 6: seafoam
                0x944B85, // 7: orchid
                0x5E7A2E, // 8: olive
                0x3E5BB8, // 9: periwinkle
                0xA65232, // 10: terracotta
                0x2B7378, // 11: teal
                0x856D30, // 12: ochre
                0x5E4BC2, // 13: iris
                0x2C7850, // 14: jade
                0x9E4365, // 15: rose
            ]
        let idx = abs(colorId) % palette.count
        let hex = palette[idx]
        let r = CGFloat((hex >> 16) & 0xFF) / 255.0
        let g = CGFloat((hex >> 8) & 0xFF) / 255.0
        let b = CGFloat(hex & 0xFF) / 255.0
        return NSColor(srgbRed: r, green: g, blue: b, alpha: 1.0)
    }

    static func selectionHaloColor() -> NSColor {
        isCurrentAppearanceDark()
            ? NSColor.black.withAlphaComponent(0.75)
            : NSColor.white.withAlphaComponent(0.92)
    }

    static func isCurrentAppearanceDark() -> Bool {
        if let palette = HTColors.activePalette {
            return palette.appearance == .dark
        }
        return NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }
}
