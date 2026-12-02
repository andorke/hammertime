import AppKit
import HammertimeCore

@MainActor
enum HTColors {
    static var activePalette: HammertimeColorPalette?

    // MARK: - 90/8/2 Islands 4-Step Surface Luminance Ladder

    /// Step 0: Outer window canvas frame behind floating islands.
    static var canvasFrame: NSColor {
        if let hex = activePalette?.canvasFrame, let color = NSColor.htHex(hex) {
            return color
        }
        return dynamic(
            dark: NSColor.htHex(HammertimeThemePresets.islandsDark.canvasFrame)!,
            light: NSColor.htHex(HammertimeThemePresets.islandsLight.canvasFrame)!
        )
    }

    /// Step 1: Primary island card surface (sidebar, content cards, panels).
    static var islandSurface: NSColor {
        if let hex = activePalette?.islandSurface, let color = NSColor.htHex(hex) {
            return color
        }
        return dynamic(
            dark: NSColor.htHex(HammertimeThemePresets.islandsDark.islandSurface)!,
            light: NSColor.htHex(HammertimeThemePresets.islandsLight.islandSurface)!
        )
    }

    /// Step 2: Elevated chrome inside an island (headers, active pills, tab bars, popovers).
    static var islandElevated: NSColor {
        if let hex = activePalette?.islandElevated, let color = NSColor.htHex(hex) {
            return color
        }
        return dynamic(
            dark: NSColor.htHex(HammertimeThemePresets.islandsDark.islandElevated)!,
            light: NSColor.htHex(HammertimeThemePresets.islandsLight.islandElevated)!
        )
    }

    /// Step 3: Recessed high-focus well for embedded Ghostty terminals and editors.
    static var terminalWell: NSColor {
        if let hex = activePalette?.terminalWell, let color = NSColor.htHex(hex) {
            return color
        }
        return dynamic(
            dark: NSColor.htHex(HammertimeThemePresets.islandsDark.terminalWell)!,
            light: NSColor.htHex(HammertimeThemePresets.islandsLight.terminalWell)!
        )
    }

    /// Subtle selection surface for active rows and highlighted items.
    static var selectionSurface: NSColor {
        if let hex = activePalette?.selectionSurface, let color = NSColor.htHex(hex) {
            return color
        }
        return dynamic(
            dark: NSColor.htHex(HammertimeThemePresets.islandsDark.selectionSurface)!,
            light: NSColor.htHex(HammertimeThemePresets.islandsLight.selectionSurface)!
        )
    }

    // MARK: - 90/8/2 Semantic Signals (2% Attention Layer)

    static var signalAttention: NSColor {
        if let hex = activePalette?.signalAttention, let color = NSColor.htHex(hex) {
            return color
        }
        return dynamic(
            dark: NSColor.htHex(HammertimeThemePresets.islandsDark.signalAttention)!,
            light: NSColor.htHex(HammertimeThemePresets.islandsLight.signalAttention)!
        )
    }

    static var signalError: NSColor {
        if let hex = activePalette?.signalError, let color = NSColor.htHex(hex) {
            return color
        }
        return dynamic(
            dark: NSColor.htHex(HammertimeThemePresets.islandsDark.signalError)!,
            light: NSColor.htHex(HammertimeThemePresets.islandsLight.signalError)!
        )
    }

    static var signalLive: NSColor {
        if let hex = activePalette?.signalLive, let color = NSColor.htHex(hex) {
            return color
        }
        return dynamic(
            dark: NSColor.htHex(HammertimeThemePresets.islandsDark.signalLive)!,
            light: NSColor.htHex(HammertimeThemePresets.islandsLight.signalLive)!
        )
    }

    // MARK: - Semantic Surface Aliases

    static var windowBackground: NSColor { canvasFrame }
    static var sidebarBackground: NSColor { islandSurface }
    static var tabBarBackground: NSColor { islandElevated }
    static var terminalBackground: NSColor { terminalWell }

    // MARK: - Core Surface & Chrome Tokens

    static var mainBackground: NSColor {
        if let hex = activePalette?.background, let color = NSColor.htHex(hex) {
            return color
        }
        return terminalWell
    }

    static var elevatedSurface: NSColor {
        if let hex = activePalette?.islandSurface, let color = NSColor.htHex(hex) {
            return color
        }
        return islandSurface
    }

    static var sidebarOverlay: NSColor {
        if let hex = activePalette?.islandSurface, let color = NSColor.htHex(hex) {
            return color.withAlphaComponent(0.75)
        }
        return dynamic(
            dark: NSColor.htHex(HammertimeThemePresets.islandsDark.islandSurface)!.withAlphaComponent(0.42),
            light: NSColor.htHex(HammertimeThemePresets.islandsLight.islandSurface)!.withAlphaComponent(0.34)
        )
    }

    static var pillFill: NSColor {
        dynamic(
            dark: NSColor.white.withAlphaComponent(0.08),
            light: NSColor.black.withAlphaComponent(0.05)
        )
    }

    static var pillHover: NSColor {
        dynamic(
            dark: NSColor.white.withAlphaComponent(0.12),
            light: NSColor.black.withAlphaComponent(0.09)
        )
    }

    static var rowHover: NSColor {
        dynamic(
            dark: NSColor.white.withAlphaComponent(0.06),
            light: NSColor.black.withAlphaComponent(0.04)
        )
    }

    static var selectedRow: NSColor {
        dynamic(
            dark: NSColor.white.withAlphaComponent(0.10),
            light: NSColor.black.withAlphaComponent(0.08)
        )
    }

    static var tabActive: NSColor {
        dynamic(
            dark: NSColor.white.withAlphaComponent(0.09),
            light: NSColor.black.withAlphaComponent(0.08)
        )
    }

    static var tabHover: NSColor {
        dynamic(
            dark: NSColor.white.withAlphaComponent(0.05),
            light: NSColor.black.withAlphaComponent(0.04)
        )
    }

    static var pillBorder: NSColor {
        dynamic(
            dark: NSColor.white.withAlphaComponent(0.17),
            light: NSColor.black.withAlphaComponent(0.14)
        )
    }

    static var islandBorder: NSColor {
        dynamic(
            dark: NSColor.white.withAlphaComponent(0.16),
            light: NSColor.black.withAlphaComponent(0.14)
        )
    }

    static var panelBorder: NSColor {
        dynamic(
            dark: NSColor.white.withAlphaComponent(0.20),
            light: NSColor.black.withAlphaComponent(0.16)
        )
    }

    static var hairline: NSColor {
        dynamic(
            dark: NSColor.white.withAlphaComponent(0.15),
            light: NSColor.black.withAlphaComponent(0.13)
        )
    }

    static var strongDivider: NSColor {
        dynamic(
            dark: NSColor.white.withAlphaComponent(0.24),
            light: NSColor.black.withAlphaComponent(0.20)
        )
    }

    static var focusBorder: NSColor {
        dynamic(
            dark: NSColor.white.withAlphaComponent(0.30),
            light: NSColor.black.withAlphaComponent(0.26)
        )
    }

    static var selectedLineHighlight: NSColor {
        if let hex = activePalette?.selectionSurface, let color = NSColor.htHex(hex) {
            return color.withAlphaComponent(0.32)
        }
        return dynamic(
            dark: NSColor.white.withAlphaComponent(0.04),
            light: NSColor.black.withAlphaComponent(0.04)
        )
    }

    static var bracketMatchHighlight: NSColor {
        if let hex = activePalette?.accent, let color = NSColor.htHex(hex) {
            return color.withAlphaComponent(0.28)
        }
        return dynamic(
            dark: NSColor.white.withAlphaComponent(0.16),
            light: NSColor.black.withAlphaComponent(0.12)
        )
    }

    // MARK: - Typography Ink Hierarchy

    static var textPrimary: NSColor {
        if let hex = activePalette?.foreground, let color = NSColor.htHex(hex) {
            return color
        }
        return dynamic(
            dark: NSColor.htHex(HammertimeThemePresets.islandsDark.foreground)!,
            light: NSColor.htHex(HammertimeThemePresets.islandsLight.foreground)!
        )
    }

    static var textSecondary: NSColor {
        if let hex = activePalette?.secondaryForeground, let color = NSColor.htHex(hex) {
            return color
        }
        return dynamic(
            dark: NSColor.htHex(HammertimeThemePresets.islandsDark.secondaryForeground)!,
            light: NSColor.htHex(HammertimeThemePresets.islandsLight.secondaryForeground)!
        )
    }

    static var textTertiary: NSColor {
        if let hex = activePalette?.tertiaryForeground, let color = NSColor.htHex(hex) {
            return color
        }
        return dynamic(
            dark: NSColor.htHex(HammertimeThemePresets.islandsDark.tertiaryForeground)!,
            light: NSColor.htHex(HammertimeThemePresets.islandsLight.tertiaryForeground)!
        )
    }

    // MARK: - Accent & Status Aliases

    static var accent: NSColor {
        if let hex = activePalette?.accent, let color = NSColor.htHex(hex) {
            return color
        }
        return dynamic(
            dark: NSColor.htHex(HammertimeThemePresets.islandsDark.accent)!,
            light: NSColor.htHex(HammertimeThemePresets.islandsLight.accent)!
        )
    }

    static var accentBlue: NSColor { accent }
    static var runningGreen: NSColor { signalLive }
    static var bellAmber: NSColor { signalAttention }
    static var gitModified: NSColor { signalAttention }
    static var gitAdded: NSColor { signalLive }
    static var gitDeleted: NSColor { signalError }

    static var folderNeutral: NSColor {
        dynamic(
            dark: NSColor(srgbRed: 0.6118, green: 0.6392, blue: 0.6863, alpha: 1),
            light: NSColor(srgbRed: 0.4196, green: 0.4275, blue: 0.4588, alpha: 1)
        )
    }

    static func dynamic(dark: NSColor, light: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(from: [.darkAqua, .aqua])
            return match == .aqua ? light : dark
        }
    }
}

extension NSColor {
    static func htHex(_ hex: String) -> NSColor? {
        guard let (r, g, b) = HammertimeColorPalette.rgbComponents(fromHex: hex) else {
            return nil
        }
        return NSColor(srgbRed: CGFloat(r), green: CGFloat(g), blue: CGFloat(b), alpha: 1)
    }

    @MainActor
    func resolvedColor(for appearance: NSAppearance) -> NSColor {
        var resolved = self
        appearance.performAsCurrentDrawingAppearance {
            resolved = NSColor(cgColor: self.cgColor) ?? self
        }
        return resolved
    }

    @MainActor
    func resolvedColor(in view: NSView) -> NSColor {
        resolvedColor(for: view.effectiveAppearance)
    }

    @MainActor
    func resolvedCGColor(in view: NSView) -> CGColor {
        var resolved: CGColor = cgColor
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            resolved = self.cgColor
        }
        return resolved
    }
}
