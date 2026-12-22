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
    private var contentHeight: CGFloat = 0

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
        let isValidSize = frame.width >= 240 && frame.height >= 70
        let intersectsAnyScreen = screens.contains { screen in
            screen.visibleFrame.intersects(frame.insetBy(dx: 40, dy: 20))
        }

        if !isValidSize || !intersectsAnyScreen {
            if let mainScreen = NSScreen.main ?? screens.first {
                let vis = mainScreen.visibleFrame
                let w = max(320, frame.width)
                let h = max(82, frame.height)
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
    }

    // Measure the full stack inside the scroll view, independent of its viewport.
    // Keep the top edge and width fixed. Manual resizing remains possible.
    func fitContent() {
        guard let panel, contentHeight > 0, !panel.inLiveResize else { return }
        let visible = (panel.screen ?? NSScreen.main)?.visibleFrame
        let limit = min(panel.maxSize.height, visible?.height ?? panel.maxSize.height)
        var frame = panel.frame
        let target = max(panel.minSize.height, min(contentHeight, limit))
        guard abs(frame.height - target) >= 0.5 else { return }
        frame.origin.y = max(visible?.minY ?? -CGFloat.infinity, frame.maxY - target)
        frame.size.height = target
        panel.setFrame(frame, display: true)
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

        let rootView = FloatingWidgetView(store: store) { [weak self] height in
            DispatchQueue.main.async {
                guard let self, self.contentHeight != height else { return }
                self.contentHeight = height
                self.fitContent()
            }
        }
        // The panel uses its own toolbar in a full-size content view.
        let hostingView = NSHostingView(rootView: rootView.ignoresSafeArea(.container, edges: .top))
        // Clear default .standardBounds sizingOptions so SwiftUI intrinsic/max size constraints
        // don't lock the NSWindow against free user resizing!
        hostingView.sizingOptions = []
        hostingView.frame = NSRect(origin: .zero, size: p.frame.size)
        hostingView.autoresizingMask = [.width, .height]
        p.contentView = hostingView

        self.panel = p
    }

    func windowWillClose(_ notification: Notification) {
        if QuotaStore.shared.isFloatingWidgetVisible {
            QuotaStore.shared.isFloatingWidgetVisible = false
        }
    }
}
