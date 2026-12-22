import AppKit
import SwiftUI

final class FloatingWidgetPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

@MainActor
final class FloatingWidgetController: NSObject, NSWindowDelegate {
    static let shared = FloatingWidgetController()

    private var panel: FloatingWidgetPanel?
    private var lastAppliedCompactMode: Bool?
    private var lastEnabledCount: Int?

    private override init() {
        super.init()
    }

    func setupBindings(with store: QuotaStore) {
        store.onFloatingVisibilityChanged = { [weak self] visible in
            if visible {
                self?.show(store: store)
            } else {
                self?.hide()
            }
        }
        store.onFloatingStyleChanged = { [weak self] in
            self?.applyStyle(from: store)
        }

        if store.isFloatingWidgetVisible {
            show(store: store)
        }
    }

    func toggle(store: QuotaStore) {
        store.isFloatingWidgetVisible.toggle()
    }

    func show(store: QuotaStore) {
        if panel == nil {
            createPanel(store: store)
        }
        applyStyle(from: store)
        ensureOnVisibleScreen()
        panel?.makeKeyAndOrderFront(nil)
        panel?.orderFrontRegardless()
    }

    private func ensureOnVisibleScreen() {
        guard let panel = panel else { return }
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return }

        let frame = panel.frame
        let isValidSize = frame.width >= 260 && frame.height >= 70
        let intersectsAnyScreen = screens.contains { screen in
            screen.visibleFrame.intersects(frame.insetBy(dx: 40, dy: 20))
        }

        if !isValidSize || !intersectsAnyScreen {
            if let mainScreen = NSScreen.main ?? screens.first {
                let vis = mainScreen.visibleFrame
                let w = max(320, frame.width)
                let h = max(380, frame.height)
                let resetRect = NSRect(
                    x: vis.maxX - w - 24,
                    y: vis.maxY - h - 24,
                    width: w,
                    height: h
                )
                panel.setFrame(resetRect, display: true)
            }
        }
    }

    func hide() {
        panel?.orderOut(nil)
    }

    func applyStyle(from store: QuotaStore) {
        guard let panel = panel else { return }
        panel.level = store.isFloatingPinned ? .floating : .normal
        panel.isFloatingPanel = store.isFloatingPinned
        panel.alphaValue = CGFloat(max(0.35, min(1.0, store.floatingOpacity)))

        // Only auto-snap window size when toggling Compact mode or enabling/disabling AI providers,
        // so user's manual window resizing is preserved.
        let currentEnabledCount = store.enabledProviders.count
        let compactChanged = (lastAppliedCompactMode != nil && lastAppliedCompactMode != store.isFloatingCompact)
        let countChanged = (lastEnabledCount != nil && lastEnabledCount != currentEnabledCount)

        if compactChanged || countChanged {
            let enabledCount = CGFloat(max(1, currentEnabledCount))
            let targetWidth: CGFloat = store.isFloatingCompact ? max(300, panel.frame.width) : max(300, panel.frame.width)
            let targetHeight: CGFloat = store.isFloatingCompact
                ? 86
                : min(560, 52 + enabledCount * 74)

            var frame = panel.frame
            let oldTop = frame.maxY
            frame.size = NSSize(width: targetWidth, height: targetHeight)
            frame.origin.y = oldTop - targetHeight
            panel.setFrame(frame, display: true, animate: true)
        }
        lastAppliedCompactMode = store.isFloatingCompact
        lastEnabledCount = currentEnabledCount
    }

    private func createPanel(store: QuotaStore) {
        let initialRect = NSRect(x: 80, y: 500, width: 320, height: 420)
        // Omit .nonactivatingPanel so macOS WindowServer always enables 4-edge & 4-corner resize handles!
        // App remains Dock-less (.accessory) and never hides on deactivate.
        let style: NSWindow.StyleMask = [
            .titled,
            .closable,
            .resizable,
            .fullSizeContentView
        ]

        let p = FloatingWidgetPanel(
            contentRect: initialRect,
            styleMask: style,
            backing: .buffered,
            defer: false
        )
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false
        p.titleVisibility = .hidden
        p.titlebarAppearsTransparent = true
        p.isMovableByWindowBackground = true
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.delegate = self

        p.standardWindowButton(.closeButton)?.isHidden = true
        p.standardWindowButton(.miniaturizeButton)?.isHidden = true
        p.standardWindowButton(.zoomButton)?.isHidden = true

        // Position near top-right of main screen on first launch
        if let screen = NSScreen.main {
            let visibleFrame = screen.visibleFrame
            let defaultOrigin = NSPoint(
                x: visibleFrame.maxX - initialRect.width - 24,
                y: visibleFrame.maxY - initialRect.height - 24
            )
            p.setFrameOrigin(defaultOrigin)
        }
        p.minSize = NSSize(width: 240, height: 82)
        p.maxSize = NSSize(width: 1000, height: 1400)
        // Bump autosave key to V3 to reset the stretched frame from the previous run
        p.setFrameAutosaveName("AIUsageWatcherWidgetV3")

        let rootView = FloatingWidgetView(store: store)
        let hostingView = NSHostingView(rootView: rootView)
        // Clear default .standardBounds sizingOptions so SwiftUI intrinsic/max size constraints
        // don't lock the NSWindow against free user resizing!
        hostingView.sizingOptions = []
        hostingView.frame = NSRect(origin: .zero, size: p.frame.size)
        hostingView.autoresizingMask = [.width, .height]
        p.contentView = hostingView

        self.lastAppliedCompactMode = store.isFloatingCompact
        self.lastEnabledCount = store.enabledProviders.count
        self.panel = p
    }

    func windowWillClose(_ notification: Notification) {
        if QuotaStore.shared.isFloatingWidgetVisible {
            QuotaStore.shared.isFloatingWidgetVisible = false
        }
    }
}
