import AppKit
import SwiftUI
import WebKit

// MARK: - Account Connect Window (Cookie/cURL Paste + Keychain + OAuth Popup WebView)

@MainActor
final class WebLoginWindowController: NSObject {
    static let shared = WebLoginWindowController()

    private var window: NSWindow?
    fileprivate var popupWindows: [NSWindow] = []

    private var current: AccountID?
    func dismiss(_ key: AccountID) {
        if current == key {
            window?.close()
            window?.contentView = nil
            current = nil
            popupWindows.forEach { $0.close() }
            popupWindows.removeAll()
        }
    }

    func openLogin(for key: AccountID) {
        if let current { dismiss(current) }
        current = key
        let title = QuotaStore.shared.quotaTitle(for: key)
        let contentView = AccountConnectView(
            store: QuotaStore.shared,
            account: key,
            onClose: { [weak self] in
                self?.window?.close()
            }
        )

        if let existing = window {
            existing.title = "串接 \(title) 帳號額度"
            existing.contentView = NSHostingView(rootView: contentView)
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 880, height: 680),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        win.isReleasedWhenClosed = false
        win.title = "串接 \(title) 帳號額度"
        win.center()
        win.contentView = NSHostingView(rootView: contentView)
        self.window = win

        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }

    func registerPopupWebView(_ popupWebView: WKWebView) {
        let popupWin = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 640),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        popupWin.isReleasedWhenClosed = false
        popupWin.title = "登入授權視窗"
        popupWin.center()
        popupWin.contentView = popupWebView
        popupWindows.append(popupWin)
        NSApp.activate(ignoringOtherApps: true)
        popupWin.makeKeyAndOrderFront(nil)
    }

    func closePopupWebView(_ popupWebView: WKWebView) {
        if let idx = popupWindows.firstIndex(where: { $0.contentView === popupWebView }) {
            let win = popupWindows.remove(at: idx)
            win.close()
        }
    }
}

// MARK: - WKWebView with OAuth Popup (`window.open`) Support

struct EmbeddedLoginWebView: NSViewRepresentable {
    let account: AccountID
    private var provider: AIProvider { account.provider }
    let url: URL

    final class Coordinator: NSObject, WKUIDelegate {
        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            let popup = WKWebView(frame: NSRect(x: 0, y: 0, width: 520, height: 640), configuration: configuration)
            popup.uiDelegate = self
            popup.customUserAgent = webView.customUserAgent
            Task { @MainActor in
                WebLoginWindowController.shared.registerPopupWebView(popup)
            }
            return popup
        }

        func webViewDidClose(_ webView: WKWebView) {
            Task { @MainActor in
                WebLoginWindowController.shared.closePopupWebView(webView)
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = WebSessionFetcher.forAccount(account).dataStore
        config.preferences.javaScriptCanOpenWindowsAutomatically = true
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.uiDelegate = context.coordinator
        webView.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.3 Safari/605.1.15"
        WebSessionFetcher.forAccount(account).registerInteractiveWebView(webView, for: provider)
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}
}

// MARK: - Account Connect ViewModel (Macro-free ObservableObject)

final class AccountConnectViewModel: ObservableObject {
    @Published var selectedTab: Int = 0
    @Published var cookieInput: String = ""
    @Published var isBusy: Bool = false
    @Published var feedbackMessage: String? = nil
    @Published var isSuccess: Bool = false

    init(existingCookie: String?) {
        self.cookieInput = existingCookie ?? ""
    }
}

struct AccountConnectView: View {
    @ObservedObject var store: QuotaStore
    let account: AccountID
    private var provider: AIProvider { account.provider }
    let onClose: () -> Void
    @StateObject private var vm: AccountConnectViewModel

    init(store: QuotaStore, account: AccountID, onClose: @escaping () -> Void) {
        self.store = store
        self.account = account
        self.onClose = onClose
        // Never render a previously saved secret back into a text editor.
        let model = AccountConnectViewModel(existingCookie: nil)
        if store.records[account]?.webOnly == true { model.selectedTab = 1 }
        _vm = StateObject(wrappedValue: model)
    }

    var body: some View {
        VStack(spacing: 0) {
            // Top Header
            HStack(spacing: 12) {
                Image(systemName: provider.symbolName)
                    .foregroundColor(provider.brandColor)
                    .font(.system(size: 20, weight: .bold))

                VStack(alignment: .leading, spacing: 2) {
                    Text(store.quotaTitle(for: account))
                        .font(.system(size: 14.5, weight: .bold))
                    Text(account.isPrimary ? "預設帳號，可使用本機登入或內建瀏覽器" : "此帳號有獨立的瀏覽器資料，不會沿用預設帳號。")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }

                Spacer()

                if account.isPrimary {
                Picker("串接方式", selection: $vm.selectedTab) {
                    Text("⚡ 快速綁定 (推薦)").tag(0)
                    Text("🌐 內建瀏覽器登入").tag(1)
                }
                .pickerStyle(.segmented)
                .frame(width: 260)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(.regularMaterial)

            Divider()

            if let msg = vm.feedbackMessage {
                HStack(spacing: 8) {
                    Image(systemName: vm.isSuccess ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundColor(vm.isSuccess ? .green : .orange)
                    Text(msg)
                        .font(.system(size: 12, weight: .medium))
                    Spacer()
                    if vm.isSuccess {
                        Button("完成並關閉") {
                            onClose()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 8)
                .background((vm.isSuccess ? Color.green : Color.orange).opacity(0.12))
                Divider()
            }

            if account.isPrimary && vm.selectedTab == 0 {
                quickConnectTab
            } else {
                embeddedWebLoginTab
            }
        }
    }

    // MARK: - Tab 0: Quick Connect (Keychain + Cookie / Copy as cURL)

    private var quickConnectTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if provider == .grok {
                    GroupBox {
                        HStack(spacing: 14) {
                            Image(systemName: "terminal.fill")
                                .font(.system(size: 20))
                                .foregroundColor(provider.brandColor)

                            VStack(alignment: .leading, spacing: 3) {
                                Text("最快方式：直接串接本機 Grok CLI (~/.grok/auth.json)")
                                    .font(.system(size: 13, weight: .bold))
                                Text("如果你已安裝 Grok CLI 並登入過，點「立即讀取 Grok CLI」就能秒抓額度！若尚未登入或憑證過期，點「終端機執行 grok login」完成授權即可。")
                                    .font(.system(size: 11.5))
                                    .foregroundColor(.secondary)
                            }

                            Spacer()

                            VStack(alignment: .trailing, spacing: 6) {
                                Button {
                                    vm.isBusy = true
                                    vm.feedbackMessage = nil
                                    Task {
                                        let res = await store.connectGrokViaCLI()
                                        vm.isBusy = false
                                        switch res {
                                        case .success(let text):
                                            vm.isSuccess = true
                                            vm.feedbackMessage = text
                                        case .failure(let err):
                                            vm.isSuccess = false
                                            vm.feedbackMessage = "讀取 Grok CLI 失敗：\(err.localizedDescription)"
                                        }
                                    }
                                } label: {
                                    Label("立即讀取 Grok CLI", systemImage: "bolt.fill")
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(provider.brandColor)
                                .disabled(vm.isBusy)

                                Button {
                                    store.launchCLILoginInTerminal(command: "grok login")
                                } label: {
                                    Label("終端機執行 grok login", systemImage: "terminal")
                                        .font(.system(size: 11))
                                }
                                .controlSize(.small)
                            }
                        }
                        .padding(8)
                    }
                }

                if provider == .claude {
                    GroupBox {
                        HStack(spacing: 14) {
                            Image(systemName: "key.fill")
                                .font(.system(size: 20))
                                .foregroundColor(provider.brandColor)

                            VStack(alignment: .leading, spacing: 3) {
                                Text("最快方式：一鍵串接本機 Claude Code CLI")
                                    .font(.system(size: 13, weight: .bold))
                                Text("若你在終端機登入過 `claude`，點擊右側按鈕（若跳出系統鑰匙圈請點「永遠允許」），即可直接同步 Pro/Max 5h 與 7d 額度！")
                                    .font(.system(size: 11.5))
                                    .foregroundColor(.secondary)
                            }

                            Spacer()

                            VStack(alignment: .trailing, spacing: 6) {
                                Button {
                                    vm.isBusy = true
                                    vm.feedbackMessage = nil
                                    Task {
                                        let res = await store.connectClaudeViaKeychain()
                                        vm.isBusy = false
                                        switch res {
                                        case .success(let text):
                                            vm.isSuccess = true
                                            vm.feedbackMessage = text
                                        case .failure(let err):
                                            vm.isSuccess = false
                                            vm.feedbackMessage = "Claude Code " + ClaudeSyncFailure.reason(err)
                                        }
                                    }
                                } label: {
                                    Label("一鍵讀取 Claude Code", systemImage: "bolt.fill")
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(provider.brandColor)
                                .disabled(vm.isBusy)

                                Button {
                                    store.launchCLILoginInTerminal(command: "claude login")
                                } label: {
                                    Label("終端機執行 claude login", systemImage: "terminal")
                                        .font(.system(size: 11))
                                }
                                .controlSize(.small)
                            }
                        }
                        .padding(8)
                    }
                }

                GroupBox {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text(provider == .claude
                                 ? "方法 2：從已登入的 Chrome / Safari 複製 Cookie 或 cURL（100% 支援 Google 登入）"
                                 : "從已登入的 Chrome / Safari 複製 Cookie 或 cURL（100% 支援 Google / X 登入）")
                                .font(.system(size: 13, weight: .bold))

                            Spacer()

                            Button {
                                NSWorkspace.shared.open(provider.usageDashboardURL)
                            } label: {
                                Label("在瀏覽器開啟 \(provider.displayName)", systemImage: "safari")
                            }
                            .controlSize(.small)
                        }

                        VStack(alignment: .leading, spacing: 5) {
                            Text("操作步驟（只需做一次，約 20 秒）：")
                                .font(.system(size: 12, weight: .semibold))
                            Text(stepInstructions)
                                .font(.system(size: 11.5))
                                .foregroundColor(.secondary)
                                .lineSpacing(3)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.primary.opacity(0.04))
                        .clipShape(RoundedRectangle(cornerRadius: 8))

                        Text("將複製的 `Copy as cURL` 整段指令，或 Cookie 值貼在下方：")
                            .font(.system(size: 12, weight: .medium))

                        TextEditor(text: $vm.cookieInput)
                            .font(.system(size: 11.5, design: .monospaced))
                            .frame(minHeight: 130)
                            .overlay(
                                RoundedRectangle(cornerRadius: 6)
                                    .strokeBorder(Color.primary.opacity(0.18), lineWidth: 1)
                            )

                        HStack {
                            if !(store.config(for: account).customCookieHeader ?? "").isEmpty {
                                Button("清除已儲存 Cookie") {
                                    vm.cookieInput = ""
                                    store.updateConfig(for: account) { $0.customCookieHeader = nil }
                                    vm.feedbackMessage = store.config(for: account).customCookieHeader == nil ? "已清除儲存的 Cookie" : "無法更新鑰匙圈"
                                    vm.isSuccess = false
                                }
                                .controlSize(.small)
                            }

                            Spacer()

                            Button {
                                vm.isBusy = true
                                vm.feedbackMessage = nil
                                Task {
                                    let res = await store.saveCookieAndSync(for: provider, rawInput: vm.cookieInput)
                                    vm.isBusy = false
                                    switch res {
                                    case .success(let msg):
                                        vm.isSuccess = true
                                        vm.feedbackMessage = msg
                                    case .failure(let err):
                                        vm.isSuccess = false
                                        vm.feedbackMessage = err.localizedDescription
                                    }
                                }
                            } label: {
                                HStack(spacing: 6) {
                                    if vm.isBusy {
                                        ProgressView().controlSize(.small)
                                    } else {
                                        Image(systemName: "checkmark.seal.fill")
                                    }
                                    Text("綁定帳號並立即同步")
                                        .fontWeight(.semibold)
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(provider.brandColor)
                            .disabled(vm.isBusy || vm.cookieInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                    .padding(10)
                }
            }
            .padding(18)
        }
    }

    private var stepInstructions: String {
        switch provider {
        case .claude:
            return """
            1. 在你平常已登入的瀏覽器打開 claude.ai/settings/usage
            2. 按 Cmd + Option + I 打開開發者工具 → 切到「Network (網路)」分頁，重新整理網頁 (Cmd + R)
            3. 在左側清單隨便找一個請求（例如 usage 或 organizations）按右鍵 →「Copy」→「Copy as cURL」
               （或者切到 Application → Cookies → https://claude.ai → 複製 `sessionKey` 的值 `sk-ant-sid01-...` 也可以！）
            4. 直接貼到下方框框，點擊「綁定帳號並立即同步」即可！
            """
        case .grok:
            return """
            1. 在你平常已登入的瀏覽器打開 grok.com
            2. 按 Cmd + Option + I 打開開發者工具 → 切到「Network (網路)」分頁，重新整理網頁 (Cmd + R)
            3. 在左側清單找任一 grok.com 請求（例如 rate-limits）按右鍵 →「Copy」→「Copy as cURL」
               （或者切到 Application → Cookies → https://grok.com → 複製 `sso` 的值也可以！）
            4. 直接貼到下方框框，點擊「綁定帳號並立即同步」，就能自動顯示 Grok 4 / Grok 3 真實剩餘次數！
            """
        default:
            return """
            1. 在已登入的瀏覽器按 Cmd + Option + I →「Network (網路)」分頁並重新整理網頁
            2. 對任一請求按右鍵 →「Copy」→「Copy as cURL」
            3. 貼到下方框框並點擊「綁定帳號並立即同步」即可。
            """
        }
    }

    // MARK: - Tab 1: Embedded WebKit Login

    private var embeddedWebLoginTab: some View {
        VStack(spacing: 0) {
            HStack {
                Text("請確認登入的帳號與本張卡片相符，再按「已完成登入，立即同步」。")
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary)

                Spacer()

                Button {
                    vm.isBusy = true
                    WebSessionFetcher.forAccount(account).invalidateWorkerWebView(for: provider)
                    Task {
                        await store.completeWebLogin(account)
                        vm.isBusy = false
                        let st = store.state(for: account)
                        if st.source == .webSession && st.lastError == nil {
                            vm.isSuccess = true
                            vm.feedbackMessage = "同步成功！目前剩餘 \(st.primaryBucket.formattedRemainingText)"
                        } else {
                            vm.isSuccess = false
                            vm.feedbackMessage = st.lastError ?? "尚未偵測到登入狀態，請確認已進入對話主畫面"
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        if vm.isBusy {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "arrow.triangle.2.circlepath")
                        }
                        Text("已完成登入，立即同步")
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(provider.brandColor)
                .disabled(vm.isBusy || store.refreshingProviders.contains(account))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(Color.primary.opacity(0.03))

            Divider()

            EmbeddedLoginWebView(account: account, url: provider.webLoginURL)
        }
    }
}

// MARK: - Settings Window Controller

@MainActor
final class SettingsWindowController: NSObject {
    static let shared = SettingsWindowController()

    private var window: NSWindow?

    func show(store: QuotaStore) {
        if let existing = window {
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 830, height: 590),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.isReleasedWhenClosed = false
        win.title = "AI Usage Watcher 設定"
        win.center()
        win.contentView = NSHostingView(rootView: SettingsView(store: store))
        self.window = win

        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }
}
