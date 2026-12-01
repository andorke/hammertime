import AppKit

@MainActor
enum HTTypography {
    // MARK: - SF Pro UI Hierarchy

    static let title = NSFont.systemFont(ofSize: 14, weight: .semibold)
    static let sectionHeader = NSFont.systemFont(ofSize: 11, weight: .semibold)
    static let body = NSFont.systemFont(ofSize: 12.5, weight: .regular)
    static let bodyMedium = NSFont.systemFont(ofSize: 12.5, weight: .medium)
    static let bodySemibold = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
    static let control = NSFont.systemFont(ofSize: 12, weight: .medium)
    static let controlSemibold = NSFont.systemFont(ofSize: 12, weight: .semibold)
    static let caption = NSFont.systemFont(ofSize: 11, weight: .regular)
    static let captionMedium = NSFont.systemFont(ofSize: 11, weight: .medium)
    static let badge = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
    static let micro = NSFont.systemFont(ofSize: 10, weight: .medium)

    // MARK: - Tabular Figures & Monospace

    static let monoBody = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    static let monoCaption = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
    static let monoBadge = NSFont.monospacedSystemFont(ofSize: 10, weight: .semibold)
    static let monoMicro = NSFont.monospacedSystemFont(ofSize: 10, weight: .regular)

    static func tabularDigits(size: CGFloat = 11, weight: NSFont.Weight = .medium) -> NSFont {
        NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
    }

    static func mono(size: CGFloat = 12, weight: NSFont.Weight = .regular) -> NSFont {
        NSFont.monospacedSystemFont(ofSize: size, weight: weight)
    }
}
