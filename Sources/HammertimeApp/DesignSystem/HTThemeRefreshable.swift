import AppKit

@MainActor
protocol HTThemeRefreshable: AnyObject {
    func refreshTheme()
}

@MainActor
func refreshHTThemeHierarchy(in rootView: NSView?) {
    guard let rootView else { return }
    if let refreshable = rootView as? HTThemeRefreshable {
        refreshable.refreshTheme()
    }
    rootView.needsDisplay = true
    for subview in rootView.subviews {
        refreshHTThemeHierarchy(in: subview)
    }
}

@MainActor
func refreshHTThemeHierarchy(in window: NSWindow?) {
    guard let window else { return }
    refreshHTThemeHierarchy(in: window.contentView?.superview ?? window.contentView)
}
