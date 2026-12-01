import AppKit

enum HTDesignTokens {
    enum Spacing {
        static let xxs: CGFloat = 2
        static let xs: CGFloat = 4
        static let s: CGFloat = 8
        static let sm: CGFloat = 12
        static let m: CGFloat = 16
        static let l: CGFloat = 24
        static let xl: CGFloat = 32
        static let xxl: CGFloat = 48
    }

    enum Radius {
        static let xs: CGFloat = 4
        static let s: CGFloat = 6
        static let m: CGFloat = 8
        static let island: CGFloat = 11
        static let l: CGFloat = 12
        static let pill: CGFloat = 999
    }

    enum Metrics {
        static let titlebarHeight: CGFloat = 40
        static let toolRailWidth: CGFloat = 44
        static let defaultSidebarWidth: CGFloat = 260
        static let pathBarHeight: CGFloat = 30
        static let tabPillHeight: CGFloat = 26
        static let collapsedTabsLeadingInset: CGFloat = 36
        static let islandCornerRadius: CGFloat = Radius.island
        static let islandBorderWidth: CGFloat = 1
        static let statusDotSize: CGFloat = 6
        static let islandGap: CGFloat = 8
        static let chipHeight: CGFloat = 20
        static let segmentedPillHeight: CGFloat = 26
    }
}
