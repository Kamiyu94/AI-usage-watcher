import AppKit
import SwiftUI

final class DraggableVisualEffectNSView: NSVisualEffectView {
    override var mouseDownCanMoveWindow: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct VisualEffectBackground: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .popover
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = DraggableVisualEffectNSView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        nsView.state = .active
    }
}

/// Explicit native AppKit drag region that initiates `window.performDrag(with:)` immediately on first click.
final class WindowDragHandleNSView: NSView {
    override var mouseDownCanMoveWindow: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        self.window?.performDrag(with: event)
    }
}

struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        WindowDragHandleNSView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

/// Bottom-right corner resize grip so resizing works effortlessly by dragging the corner handle as well as any window edge.
final class WindowResizeHandleNSView: NSView {
    private var initialMouseLocation: NSPoint = .zero
    private var initialWindowFrame: NSRect = .zero

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    override func mouseDown(with event: NSEvent) {
        guard let win = self.window else { return }
        initialMouseLocation = NSEvent.mouseLocation
        initialWindowFrame = win.frame
    }

    override func mouseUp(with event: NSEvent) {
        FloatingWidgetController.shared.finishResize()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let win = self.window else { return }
        let current = NSEvent.mouseLocation
        let dx = current.x - initialMouseLocation.x
        let dy = current.y - initialMouseLocation.y

        let minW = win.minSize.width
        let minH = max(82, win.minSize.height)
        let newWidth = max(minW, initialWindowFrame.width + dx)
        let newHeight = max(minH, initialWindowFrame.height - dy)
        let newOriginY = initialWindowFrame.maxY - newHeight

        let newFrame = NSRect(
            x: initialWindowFrame.origin.x,
            y: newOriginY,
            width: newWidth,
            height: newHeight
        )
        win.setFrame(newFrame, display: true)
    }
}

struct WindowResizeGrip: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        WindowResizeHandleNSView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

private struct WidgetContentHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value += nextValue()
    }
}

private extension View {
    func measureWidgetHeight() -> some View {
        background(GeometryReader { geometry in
            Color.clear.preference(key: WidgetContentHeight.self, value: geometry.size.height)
        })
    }
}

extension View {
    func widgetGlass(opacity: Double, radius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return self
            .background {
                VisualEffectBackground(material: .hudWindow, blendingMode: .behindWindow)
                    .overlay {
                        Color(red: 0.10, green: 0.11, blue: 0.13)
                            .opacity(min(1, max(0.45, opacity)))
                            .allowsHitTesting(false)
                    }
            }
            .clipShape(shape)
            .overlay(shape.strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8)
                .allowsHitTesting(false))
            .environment(\.colorScheme, .dark)
    }
}

struct FloatingWidgetView: View {
    @ObservedObject var store: QuotaStore
    let onContentHeight: (CGFloat) -> Void

    var body: some View {
        GeometryReader { geometry in
            if geometry.size.width < FloatingWidgetController.wideWidth {
                verticalStrip.contextMenu { widgetMenu }
            } else {
                wideContent(width: geometry.size.width)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onPreferenceChange(WidgetContentHeight.self) { height in
            if height > 0 { onContentHeight(ceil(height)) }
        }
        .overlay(alignment: .bottomTrailing) {
            ZStack(alignment: .bottomTrailing) {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundColor(.secondary.opacity(0.45))
                    .rotationEffect(.degrees(90))
                    .padding(4)
                WindowResizeGrip()
            }
            .frame(width: 18, height: 18)
            .help("按住右下角或視窗邊緣即可自由調整大小")
        }
        .widgetGlass(opacity: store.floatingOpacity, radius: 14)
    }

    @ViewBuilder private var widgetMenu: some View {
        Button("縱向圓環") { FloatingWidgetController.shared.setVertical(true) }
        Button("展開浮窗") { FloatingWidgetController.shared.setVertical(false) }
        Toggle("置頂", isOn: $store.isFloatingPinned)
        Button("隱藏浮窗") { store.isFloatingWidgetVisible = false }
        Divider()
        Menu("顯示 / 隱藏 AI 平台與帳號") {
            ForEach(store.accounts) { account in
                let isOn = store.config(for: account).isEnabled
                Button {
                    // Keep at least 1 provider enabled
                    if isOn && store.enabledProviders.count <= 1 { return }
                    store.updateConfig(for: account) { $0.isEnabled.toggle() }
                } label: {
                    Text("\(isOn ? "✓ " : "   ")\(store.quotaTitle(for: account))")
                }
            }
        }
        Divider()
        Toggle("同平台剩餘額度由高到低", isOn: $store.sortByRemaining)
        Button("讓視窗符合內容高度") {
            FloatingWidgetController.shared.fitContent()
        }
        Button("立即同步所有額度") {
            Task { await store.refreshAll() }
        }
        Button("開啟設定與連線診斷...") {
            SettingsWindowController.shared.show(store: store)
        }
        Divider()
        Button("重啟 AI Usage Watcher") {
            store.restartApplication()
        }
        Button("完全結束 App") {
            NSApplication.shared.terminate(nil)
        }
    }

    private var refreshButton: some View {
        Button {
            Task { await store.refreshAll() }
        } label: {
            if store.isRefreshing {
                ProgressView()
                    .controlSize(.mini)
                    .frame(width: 20, height: 20)
            } else {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(.secondary)
                    .frame(width: 20, height: 20)
            }
        }
        .buttonStyle(.plain)
        .disabled(store.isRefreshing)
        .accessibilityLabel("立即重新同步所有額度")
        .help("立即重新同步所有額度")
    }

    private var verticalStrip: some View {
        VStack(spacing: 0) {
            Capsule().fill(Color.secondary.opacity(0.5))
                .frame(width: 18, height: 3)
                .frame(maxWidth: .infinity).frame(height: 22)
                .overlay(WindowDragArea())
                .measureWidgetHeight()
            refreshButton
                .measureWidgetHeight()
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 4) {
                    ForEach(store.displayedProviders) { account in
                        VerticalQuotaRing(store: store, account: account)
                    }
                }
                .frame(maxWidth: .infinity)
                .measureWidgetHeight()
            }
            Button {
                FloatingWidgetController.shared.setVertical(false)
            } label: {
                Image(systemName: "arrow.left.and.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.secondary)
                    .frame(width: 22, height: 26)
            }
            .buttonStyle(.plain)
            .help("展開浮窗")
            .measureWidgetHeight()
        }
    }

    private func wideContent(width: CGFloat) -> some View {
        VStack(spacing: 0) {
            // Drag Handle & Mini Toolbar
            HStack(spacing: width < 300 ? 4 : 8) {
                ZStack(alignment: .leading) {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(overallHealthColor)
                            .frame(width: 7, height: 7)

                        Text("AI 額度")
                            .font(.system(size: 11.5, weight: .bold))
                            .foregroundColor(.primary.opacity(0.9))

                        if store.isFloatingPinned && width >= 300 {
                            Text("置頂")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundColor(.accentColor)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.accentColor.opacity(0.15))
                                .clipShape(Capsule())
                        }

                        Spacer(minLength: 8)
                    }
                    // Overlay transparent native AppKit drag handle across title & empty header bar
                    WindowDragArea()
                        .frame(height: 24)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 24)

                // Pin Always-On-Top Toggle
                Button {
                    store.isFloatingPinned.toggle()
                } label: {
                    Image(systemName: store.isFloatingPinned ? "pin.fill" : "pin.slash")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(store.isFloatingPinned ? .accentColor : .secondary)
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.plain)
                .help(store.isFloatingPinned ? "取消最上層釘選（改為一般桌面層級）" : "釘選在所有視窗最上層")

                Button {
                    FloatingWidgetController.shared.setVertical(true)
                } label: {
                    HStack(spacing: 0) {
                        Image(systemName: "arrow.right")
                        Image(systemName: "arrow.left")
                    }
                    .font(.system(size: 9, weight: .bold))
                    .foregroundColor(.secondary)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("收合為縱向圓環")
                .help("收合為縱向圓環")

                // Compact / Detailed Mode Toggle
                Button {
                    store.isFloatingCompact.toggle()
                } label: {
                    Image(systemName: store.isFloatingCompact ? "rectangle.expand.vertical" : "rectangle.compress.vertical")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(.secondary)
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.plain)
                .help(store.isFloatingCompact ? "切換為詳細卡片模式" : "切換為精簡橫條模式")

                refreshButton

                // Settings Button
                Button {
                    SettingsWindowController.shared.show(store: store)
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(.secondary)
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.plain)
                .help("開啟設定")

                // Hide Floating Widget Button
                Button {
                    store.isFloatingWidgetVisible = false
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.secondary)
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.plain)
                .help("隱藏桌面懸浮窗（仍可從頂部選單列開啟）")
            }
            .padding(.horizontal, 12)
            .padding(.top, 7)
            .padding(.bottom, 5)
            .fixedSize(horizontal: false, vertical: true)
            .measureWidgetHeight()
            .contextMenu { widgetMenu }

            Divider().opacity(0.45).measureWidgetHeight()

            if store.isFloatingCompact {
                compactStripContent.fixedSize(horizontal: false, vertical: true).measureWidgetHeight()
                Spacer(minLength: 0)
            } else {
                detailedListContent
            }
        }
    }

    // MARK: - Compact Horizontal Ring Strip

    private var compactStripContent: some View {
        ViewThatFits(in: .horizontal) {
            compactRings
            ScrollView(.horizontal, showsIndicators: true) { compactRings }
        }
    }

    private var compactRings: some View {
        HStack(spacing: 6) {
            ForEach(store.displayedProviders) { account in
                let provider = account.provider
                let st = store.state(for: account)
                let unconnected = store.needsLogin(account) && (provider.supportsWebSessionSync || !account.isPrimary)
                let pct = unconnected || st.quotaUnavailable ? 0.0 : st.primaryBucket.clampedRemainingPercent
                let ringColor = unconnected || st.lastError != nil ? st.quotaWarningColor : QuotaFormatters.statusColor(forRemainingPercent: pct)

                let isAuto = store.config(for: account).preferAutoSync

                Button {
                    if unconnected {
                        store.login(account)
                    } else if isAuto {
                        Task { await store.refresh(provider: account) }
                    } else {
                        store.incrementManualUsage(for: account, delta: 1)
                    }
                } label: {
                    VStack(spacing: 3) {
                        ZStack {
                            Circle()
                                .stroke(Color.primary.opacity(0.12), lineWidth: 3.2)
                                .frame(width: 28, height: 28)

                            Circle()
                                .trim(from: 0, to: CGFloat(pct / 100.0))
                                .stroke(ringColor, style: StrokeStyle(lineWidth: 3.2, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                                .frame(width: 28, height: 28)

                            Text(st.ringLabel(offline: unconnected, compact: true))
                                .font(.system(size: 8.5, weight: .bold, design: .rounded))
                                .foregroundColor(st.isGoogleQuota && st.lastError != nil ? st.quotaWarningColor : unconnected ? .orange : .primary)
                        }

                        QuotaIcon(provider: provider, shared: account == .antigravity && store.sharesGeminiQuota, size: 13)
                        if !store.alias(account).isEmpty {
                            Text(store.alias(account)).font(.system(size: 9)).lineLimit(1)
                        }
                    }
                    .frame(minWidth: store.alias(account).isEmpty ? 38 : 52, maxWidth: .infinity)
                    .padding(.vertical, 4)
                    .background(Color.primary.opacity(0.03))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .help(st.lastError.map { store.quotaTitle(for: account) + " · " + st.historicalLabel + " · " + $0 } ?? (unconnected
                      ? "\(store.quotaTitle(for: account)): 尚未串接（點此綁定帳號）"
                      : "\(store.quotaTitle(for: account)): 剩餘 \(st.primaryBucket.formattedRemainingText)（點擊\(isAuto ? "重新同步" : "記 1 次")）"))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    // MARK: - Detailed Floating Rows

    private var cardsStack: some View {
        VStack(spacing: 7) {
            AccountStack(store: store) { account in
                FloatingProviderRow(store: store, account: account)
            }
        }
        .padding(10)
    }

    private var detailedListContent: some View {
        ScrollView(.vertical, showsIndicators: false) {
            cardsStack.measureWidgetHeight()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var overallHealthColor: Color {
        guard let key = store.lowestAccount else { return .secondary }
        let minPct = store.state(for: key).primaryBucket.clampedRemainingPercent
        return QuotaFormatters.statusColor(forRemainingPercent: minPct)
    }
}

private struct VerticalQuotaRing: View {
    @ObservedObject var store: QuotaStore
    let account: AccountID
    @ObservedObject private var controller = FloatingWidgetController.shared

    var body: some View {
        let state = store.state(for: account)
        let offline = store.needsLogin(account) && (account.provider.supportsWebSessionSync || !account.isPrimary)
        let pct = offline || state.quotaUnavailable ? 0 : state.primaryBucket.clampedRemainingPercent
        let color = offline || state.lastError != nil ? state.quotaWarningColor : QuotaFormatters.statusColor(forRemainingPercent: pct)
        let shared = account == .antigravity && store.sharesGeminiQuota
        let label = state.ringLabel(offline: offline, compact: false)
        VStack(spacing: 4) {
            ZStack {
                Circle().stroke(Color.primary.opacity(0.12), lineWidth: 3)
                Circle().trim(from: 0, to: pct / 100)
                    .stroke(color, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                QuotaIcon(provider: account.provider, shared: shared, size: shared ? 12 : 18)
            }
            .frame(width: 34, height: 34)
            .overlay(alignment: .bottomTrailing) {
                if state.showCachedQuota {
                    Image(systemName: "clock.fill").font(.system(size: 10)).foregroundColor(.orange)
                        .background(Color.black, in: Circle())
                }
            }
            Text(label).font(.system(size: 11, weight: .bold, design: .rounded))
                .monospacedDigit().foregroundColor(color)
            if !store.alias(account).isEmpty {
                Text(store.alias(account)).font(.system(size: 9)).lineLimit(1).truncationMode(.middle)
            }
        }
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity)
        .background(Color.primary.opacity(controller.previewAccount == account ? 0.09 : 0), in: RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal, 4)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(store.quotaTitle(for: account) + " " + label + (state.lastError == nil ? "" : " " + state.historicalLabel)))
        .help(state.lastError.map { state.historicalLabel + " · " + $0 } ?? store.quotaTitle(for: account))
        .onHover { inside in
            if inside {
                controller.preview(account, store: store)
            } else {
                controller.dismissPreview(for: account)
            }
        }
        .onDisappear { controller.dismissPreview(for: account) }
    }
}

struct FloatingProviderRow: View {
    var readOnly = false
    @ObservedObject var store: QuotaStore
    let account: AccountID
    private var provider: AIProvider { account.provider }

    private var state: ProviderQuotaState { store.state(for: account) }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                QuotaIcon(provider: provider, shared: account == .antigravity && store.sharesGeminiQuota, size: 15)

                Text(store.quotaTitle(for: account))
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1)
                    .layoutPriority(1)
                    .help(state.source == .linkedAGY || (account == .antigravity && store.sharesGeminiQuota)
                          ? "Gemini 額度來自 Antigravity（AGY）" : provider.displayName)

                if state.lastError != nil && !store.needsLogin(account) {
                    Text(state.historicalLabel)
                        .font(.system(size: 9.5, weight: .semibold)).foregroundColor(.orange)
                        .lineLimit(1).minimumScaleFactor(0.8)
                } else if let countdown = QuotaFormatters.countdownString(to: state.primaryBucket.resetAt, now: store.now) {
                    Text(countdown)
                        .font(.system(size: 9.5))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                if let error = state.lastError, !store.needsLogin(account) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.orange)
                        .font(.caption).help(state.historicalLabel + " · " + error)
                }
                if store.needsLogin(account) && (provider.supportsWebSessionSync || !account.isPrimary) {
                    Text(store.signingIn.contains(account) ? "登入中" : "尚未串接")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(.orange)

                    if !readOnly {
                        Button {
                            store.login(account)
                        } label: {
                            Text("串接")
                                .font(.system(size: 9.5, weight: .bold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(provider.brandColor)
                                .foregroundColor(.white)
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .help("點此串接你的 \(provider.displayName) 真實帳號額度")
                    }
                } else {
                    Text(state.quotaUnavailable ? "!" : "\(Int(state.primaryBucket.clampedRemainingPercent.rounded()))%")
                        .fixedSize()
                        .help(state.primaryBucket.formattedRemainingText)
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundColor(state.lastError == nil ? QuotaFormatters.statusColor(forRemainingPercent: state.primaryBucket.clampedRemainingPercent) : state.isGoogleQuota ? state.quotaWarningColor : .secondary)

                    // Only show manual "+1" counter button when auto-sync is turned off (pure manual counter mode)
                    if !readOnly && !store.config(for: account).preferAutoSync {
                        Button {
                            store.incrementManualUsage(for: account, delta: 1)
                        } label: {
                            Text("記1次")
                                .font(.system(size: 9, weight: .bold, design: .rounded))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(provider.brandColor.opacity(0.18))
                                .foregroundColor(provider.brandColor)
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .help("手動記一次 \(provider.displayName) 對話使用（扣減 1 次額度）")
                    }
                }
            }

            if provider == .claude || state.isGoogleQuota, let error = state.lastError {
                Text(error).font(.system(size: 10)).foregroundColor(state.quotaWarningColor)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true).help(error)
            }

            // Primary mini progress bar
            GeometryReader { geo in
                let w = max(0, geo.size.width)
                let unconnected = store.needsLogin(account) && (provider.supportsWebSessionSync || !account.isPrimary)
                let fill = unconnected || state.quotaUnavailable ? 0 : w * CGFloat(state.primaryBucket.clampedRemainingPercent / 100.0)
                let statusColor = QuotaFormatters.statusColor(forRemainingPercent: state.primaryBucket.clampedRemainingPercent)

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.10))
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [provider.brandColor, statusColor],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: max(fill > 0 ? 3 : 0, fill))
                }
            }
            .frame(height: 5)
            .opacity(state.lastError == nil ? 1 : 0.35)

            // Secondary subtle line if weekly/reasoning bucket exists
            if let sec = state.secondaryBucket {
                HStack {
                    Text("\(sec.label): \(Int(round(sec.clampedRemainingPercent)))%")
                        .font(.system(size: 9))
                        .foregroundColor(.secondary)
                    Spacer()
                    if let secReset = QuotaFormatters.countdownString(to: sec.resetAt, now: store.now) {
                        Text(secReset)
                            .font(.system(size: 9))
                            .foregroundColor(.secondary.opacity(0.8))
                    }
                }
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
    }
}
