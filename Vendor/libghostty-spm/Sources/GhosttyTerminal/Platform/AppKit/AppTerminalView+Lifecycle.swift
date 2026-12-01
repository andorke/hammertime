//
//  AppTerminalView+Lifecycle.swift
//  libghostty-spm
//
//  Created by Lakr233 on 2026/3/17.
//

#if !canImport(UIKit) && canImport(AppKit)
    import AppKit

    /// SwiftUI focus-bridge hooks; behavior lives in +Lifecycle.
    struct FocusBridgeState {
        var onFocusChange: ((Bool) -> Void)?
    }

    extension AppTerminalView {
        func setupTrackingArea() {
            let options: NSTrackingArea.Options = [
                .mouseEnteredAndExited,
                .mouseMoved,
                .inVisibleRect,
                .activeAlways,
            ]
            let area = NSTrackingArea(
                rect: bounds,
                options: options,
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
        }

        override open func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach { removeTrackingArea($0) }
            setupTrackingArea()
        }

        override open var acceptsFirstResponder: Bool {
            true
        }

        override open func becomeFirstResponder() -> Bool {
            let result = super.becomeFirstResponder()
            core.setFocus(true)
            focusBridge.onFocusChange?(true)
            return result
        }

        override open func resignFirstResponder() -> Bool {
            let result = super.resignFirstResponder()
            core.setFocus(false)
            focusBridge.onFocusChange?(false)
            return result
        }

        override open func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeWindowObservers()
            if window != nil {
                // SwiftUI/AppKit can temporarily detach and reattach the terminal view while
                // diffing the view hierarchy. Rebuilding on every reattach discards Ghostty's
                // scrollback/state, so only create a new surface when one does not already exist.
                if surface == nil {
                    core.rebuildIfReady()
                } else {
                    core.synchronizeMetrics()
                }
                updateMetalLayerMetrics()
                updateColorScheme()
                core.requestImmediateTick()

                NotificationCenter.default.addObserver(
                    self,
                    selector: #selector(windowDidBecomeKey),
                    name: NSWindow.didBecomeKeyNotification,
                    object: window
                )
                NotificationCenter.default.addObserver(
                    self,
                    selector: #selector(windowDidResignKey),
                    name: NSWindow.didResignKeyNotification,
                    object: window
                )
                // Cross-display rescue: AppKit posts didChangeScreen when the
                // window's screen reference changes, even when the new screen
                // has the same backingScaleFactor (in which case
                // viewDidChangeBackingProperties does not fire). Listening
                // here lets us re-run metric sync on every screen transition
                // — required for the case where two displays share scale but
                // differ in geometry / color profile, and harmless when
                // viewDidChangeBackingProperties also fires for the
                // different-scale case.
                NotificationCenter.default.addObserver(
                    self,
                    selector: #selector(windowDidChangeScreen),
                    name: NSWindow.didChangeScreenNotification,
                    object: window
                )
                // Same runloop hop as `requestFocus`: attaching can happen
                // mid SwiftUI update, where the first-responder dance must
                // not mutate focus state.
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    (delegate as? TerminalViewState)?.replayPendingFocusIfNeeded()
                }
            } else {
                core.stopDisplayLink()
                core.setFocus(false)
            }
        }

        // Window key state is not a first-responder change: reporting it
        // through the focus bridge flips the host's FocusState, whose
        // synchronizeFocus then resigns a view that is still first responder.
        @objc func windowDidBecomeKey(_: Notification) {
            let focused = window?.isKeyWindow == true
                && window?.firstResponder === self
            core.setFocus(focused)
        }

        @objc func windowDidResignKey(_: Notification) {
            core.setFocus(false)
        }

        @objc func windowDidChangeScreen(_: Notification) {
            // Defer one runloop tick so AppKit's layout pass and the
            // window's new backingScaleFactor have both settled before we
            // re-derive metrics. Calling synchronously can race with the
            // layout pass and re-introduce the drift we're trying to fix.
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                updateMetalLayerMetrics()
                core.synchronizeMetrics()
                core.requestImmediateTick()
            }
        }

        private func removeWindowObservers() {
            // Remove any existing key-window observers before registering for the
            // current window. AppKit can move the view directly between windows
            // without an intermediate nil attachment.
            NotificationCenter.default.removeObserver(
                self,
                name: NSWindow.didBecomeKeyNotification,
                object: nil
            )
            NotificationCenter.default.removeObserver(
                self,
                name: NSWindow.didResignKeyNotification,
                object: nil
            )
            NotificationCenter.default.removeObserver(
                self,
                name: NSWindow.didChangeScreenNotification,
                object: nil
            )
        }

        override open func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            core.fitToSize()
        }

        override open func layout() {
            super.layout()
            core.fitToSize()
        }

        override open func viewDidChangeBackingProperties() {
            super.viewDidChangeBackingProperties()
            updateMetalLayerMetrics()
            core.fitToSize()
            core.requestImmediateTick()
        }

        public func fitToSize() {
            core.fitToSize()
        }

        func updateMetalLayerMetrics() {
            guard bounds.width > 0, bounds.height > 0 else { return }
            let scale = core.scaleFactor()
            let targetDrawableSize = CGSize(
                width: bounds.width * scale,
                height: bounds.height * scale
            )
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            if let layer, abs(layer.contentsScale - scale) > 0.001 {
                layer.contentsScale = scale
            }
            if let metal = layer as? CAMetalLayer, metal.drawableSize != targetDrawableSize {
                metal.drawableSize = targetDrawableSize
            }
            if let metalLayer {
                if abs(metalLayer.contentsScale - scale) > 0.001 {
                    metalLayer.contentsScale = scale
                }
                if metalLayer.drawableSize != targetDrawableSize {
                    metalLayer.drawableSize = targetDrawableSize
                }
            }
        }

        func enforceMetalLayerScale() {
            let scale = core.scaleFactor()
            let needsLayerUpdate = layer.map { abs($0.contentsScale - scale) > 0.001 } ?? false
            let needsMetalUpdate = metalLayer.map { abs($0.contentsScale - scale) > 0.001 } ?? false
            guard needsLayerUpdate || needsMetalUpdate else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            if needsLayerUpdate {
                layer?.contentsScale = scale
            }
            if needsMetalUpdate {
                metalLayer?.contentsScale = scale
            }
        }

        override open func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            updateColorScheme()
        }

        func updateColorScheme() {
            let scheme: TerminalColorScheme = switch effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) {
            case .darkAqua: .dark
            default: .light
            }
            surface?.setColorScheme(scheme.ghosttyValue)
            if let controller,
               let viewState = delegate as? TerminalViewState,
               viewState.controller === controller
            {
                viewState.adopt(terminalColorScheme: scheme)
            } else {
                controller?.setColorScheme(scheme)
            }
        }
    }
#endif
