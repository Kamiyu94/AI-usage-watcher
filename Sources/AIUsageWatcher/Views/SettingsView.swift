import AppKit
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    @ObservedObject var store: QuotaStore

    var body: some View {
        TabView {
            generalTab
                .tabItem {
                    Label("外觀與視窗", systemImage: "macwindow.on.rectangle")
                }

            providersTab
                .tabItem {
                    Label("各 AI 額度設定", systemImage: "slider.horizontal.3")
                }

            diagnosticsTab
                .tabItem {
                    Label("自動同步與診斷", systemImage: "stethoscope")
                }
        }
        .padding(16)
        .frame(minWidth: 620, minHeight: 520)
    }

    // MARK: - Tab 1: General & Appearance

    private var generalTab: some View {
        Form {
            Section("要顯示的 AI 平台（可依個人使用的服務自由開關）") {
                HStack(spacing: 10) {
                    ForEach(AIProvider.allCases) { provider in
                        let isOn = store.config(for: provider).isEnabled
                        Button {
                            if isOn && store.enabledProviders.count <= 1 { return }
                            store.updateConfig(for: provider) { $0.isEnabled.toggle() }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                                    .foregroundColor(isOn ? provider.brandColor : .secondary)
                                Text(provider.displayName)
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(isOn ? provider.brandColor.opacity(0.14) : Color.primary.opacity(0.04))
                            .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 2)
            }

            Section("桌面懸浮小視窗") {
                Toggle("顯示桌面懸浮小視窗", isOn: $store.isFloatingWidgetVisible)
                Toggle("釘選在所有視窗最上層 (Always on Top)", isOn: $store.isFloatingPinned)
                Toggle("使用精簡圓環橫條模式", isOn: $store.isFloatingCompact)

                HStack {
                    Text("懸浮視窗透明度")
                    Slider(value: $store.floatingOpacity, in: 0.45...1.0, step: 0.05)
                    Text("\(Int(round(store.floatingOpacity * 100)))%")
                        .font(.system(.body, design: .monospaced))
                        .frame(width: 48, alignment: .trailing)
                }
            }

            Section("頂部選單列與啟動 (Menu Bar)") {
                Toggle("登入 Mac 時自動啟動 (需安裝於 /Applications)", isOn: Binding(
                    get: { SMAppService.mainApp.status == .enabled },
                    set: { enable in
                        do {
                            if enable {
                                try SMAppService.mainApp.register()
                            } else {
                                try SMAppService.mainApp.unregister()
                            }
                            store.objectWillChange.send()
                        } catch {
                            print("Launch at login toggle error: \(error)")
                        }
                    }
                ))

                Toggle("在選單列圖示旁顯示最低剩餘額度 (例如 CL 65%)", isOn: $store.showMenuBarText)

                Picker("背景自動同步間隔", selection: $store.refreshIntervalMinutes) {
                    Text("每 5 分鐘").tag(5)
                    Text("每 10 分鐘").tag(10)
                    Text("每 15 分鐘").tag(15)
                    Text("每 30 分鐘").tag(30)
                    Text("每 60 分鐘").tag(60)
                }
            }

            Section("本機憑證權限") {
                Toggle("允許讀取 Claude Code 系統鑰匙圈 (Keychain)", isOn: $store.allowClaudeKeychainLookup)
                Text("開啟後若找不到 ~/.claude/.credentials.json，會嘗試透過 macOS 鑰匙圈讀取 Claude Code OAuth Token（首次可能跳出系統鑰匙圈授權提示）。若不開啟，亦可直接使用內建網頁登入同步。")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Tab 2: Per-Provider Configuration

    private var providersTab: some View {
        ScrollView {
            VStack(spacing: 14) {
                ForEach(AIProvider.allCases) { provider in
                    ProviderSettingCard(store: store, provider: provider)
                }
            }
            .padding(8)
        }
    }

    // MARK: - Tab 3: Diagnostics & Web Login

    private var diagnosticsTab: some View {
        DiagnosticStatusView(store: store)
    }
}

struct ProviderSettingCard: View {
    @ObservedObject var store: QuotaStore
    let provider: AIProvider

    private var cfg: ProviderConfig { store.config(for: provider) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: provider.symbolName)
                    .foregroundColor(provider.brandColor)
                    .font(.system(size: 15, weight: .semibold))

                Text(provider.displayName)
                    .font(.system(size: 14, weight: .bold))

                Spacer()

                if provider.supportsWebSessionSync {
                    Button {
                        WebLoginWindowController.shared.openLogin(for: provider)
                    } label: {
                        Label("登入網頁同步", systemImage: "globe")
                    }
                    .controlSize(.small)
                }

                Toggle("啟用顯示", isOn: Binding(
                    get: { cfg.isEnabled },
                    set: { val in store.updateConfig(for: provider) { $0.isEnabled = val } }
                ))
                .toggleStyle(.switch)
                .controlSize(.small)
            }

            Divider()

            HStack(spacing: 16) {
                HStack(spacing: 6) {
                    Text("方案標籤:")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                    TextField("方案名稱", text: Binding(
                        get: { cfg.planLabel },
                        set: { val in store.updateConfig(for: provider) { $0.planLabel = val } }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 130)
                }

                Toggle("優先嘗試自動同步", isOn: Binding(
                    get: { cfg.preferAutoSync },
                    set: { val in store.updateConfig(for: provider) { $0.preferAutoSync = val } }
                ))
                .font(.system(size: 12))
            }

            HStack(spacing: 16) {
                Stepper(value: Binding(
                    get: { cfg.manualMaxCount },
                    set: { val in store.updateConfig(for: provider) { $0.manualMaxCount = max(1, val) } }
                ), in: 1...5000, step: 5) {
                    Text("手動額度上限：\(cfg.manualMaxCount) 次")
                        .font(.system(size: 12))
                }

                Stepper(value: Binding(
                    get: { cfg.manualWindowHours },
                    set: { val in store.updateConfig(for: provider) { $0.manualWindowHours = max(0.5, val) } }
                ), in: 0.5...168.0, step: 1.0) {
                    Text("重置週期：\(String(format: "%.1f", cfg.manualWindowHours)) 小時")
                        .font(.system(size: 12))
                }
            }

            if provider == .gemini {
                HStack(spacing: 12) {
                    Toggle("若無獨立 Gemini CLI，自動連動 Antigravity 的 Gemini 額度池", isOn: Binding(
                        get: { cfg.linkGeminiFromAntigravity },
                        set: { val in store.updateConfig(for: provider) { $0.linkGeminiFromAntigravity = val } }
                    ))
                    .font(.system(size: 11.5))

                    Spacer()

                    Button("套用 AI Studio 500 RPD 預設") {
                        store.updateConfig(for: .gemini) {
                            $0.planLabel = "AI Studio 500 RPD"
                            $0.preferAutoSync = false
                            $0.manualMaxCount = 500
                            $0.manualWindowHours = 24.0
                        }
                        store.resetManualQuota(for: .gemini)
                    }
                    .controlSize(.small)
                }
            }

            if provider == .grok {
                HStack(spacing: 8) {
                    Text("Grok 查詢模型代號:")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)

                    TextField("例如 grok-3 或 grok-4", text: Binding(
                        get: { cfg.grokModelName },
                        set: { val in store.updateConfig(for: .grok) { $0.grokModelName = val } }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 140)

                    Button("grok-4") {
                        store.updateConfig(for: .grok) { $0.grokModelName = "grok-4" }
                    }
                    .controlSize(.mini)

                    Button("grok-4-heavy") {
                        store.updateConfig(for: .grok) { $0.grokModelName = "grok-4-heavy" }
                    }
                    .controlSize(.mini)

                    Button("grok-3") {
                        store.updateConfig(for: .grok) { $0.grokModelName = "grok-3" }
                    }
                    .controlSize(.mini)
                }
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.8)
        )
    }
}

final class DiagnosticViewModel: ObservableObject {
    @Published var agyPathStatus: String = "檢測中..."
    @Published var claudeFileStatus: String = "檢測中..."
    @Published var codexFileStatus: String = "檢測中..."
    @Published var geminiFileStatus: String = "檢測中..."
    @Published var grokFileStatus: String = "檢測中..."
    @Published var webCookieSummary: String = "檢測中..."

    @MainActor
    func runLocalChecks(store: QuotaStore) async {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser

        if let agyURL = CLIFetchers.findAgyExecutable() {
            agyPathStatus = "已找到 (\(agyURL.path))"
        } else {
            agyPathStatus = "未在預設路徑找到 (將嘗試 PATH 環境變數)"
        }

        let claudeCred = home.appendingPathComponent(".claude/.credentials.json").path
        claudeFileStatus = fm.fileExists(atPath: claudeCred)
            ? "已找到 credentials.json"
            : (store.allowClaudeKeychainLookup ? "無檔案 (已啟用 Keychain 備援)" : "未找到 (可開 Keychain 或用網頁登入)")

        let codexAuth = home.appendingPathComponent(".codex/auth.json").path
        codexFileStatus = fm.fileExists(atPath: codexAuth)
            ? "已找到 ~/.codex/auth.json"
            : "未找到 (可使用 ChatGPT 網頁登入或手動追蹤)"

        let geminiCred = home.appendingPathComponent(".gemini/oauth_creds.json").path
        geminiFileStatus = fm.fileExists(atPath: geminiCred)
            ? "已找到 ~/.gemini/oauth_creds.json"
            : "未找到 (預設自動連動 Antigravity Gemini 額度)"

        let grokAuthURL = CLIFetchers.findGrokAuthFileURL()
        grokFileStatus = fm.fileExists(atPath: grokAuthURL.path)
            ? "已找到 \(grokAuthURL.path)"
            : "未找到 ~/.grok/auth.json (可執行 grok login)"

        let hasClaude = await WebSessionFetcher.shared.hasSessionCookies(for: "claude.ai")
        let hasGPT = await WebSessionFetcher.shared.hasSessionCookies(for: "chatgpt.com")
        let hasGrok = await WebSessionFetcher.shared.hasSessionCookies(for: "grok.com")

        webCookieSummary = "Claude: \(hasClaude ? "已登入" : "未登入")  |  ChatGPT: \(hasGPT ? "已登入" : "未登入")  |  Grok: \(hasGrok ? "已登入" : "未登入")"
    }
}

struct DiagnosticStatusView: View {
    @ObservedObject var store: QuotaStore
    @StateObject private var vm = DiagnosticViewModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("各平台自動抓取來源檢測")
                    .font(.system(size: 14, weight: .bold))
                Spacer()
                Button {
                    Task {
                        await vm.runLocalChecks(store: store)
                        await store.refreshAll()
                    }
                } label: {
                    Label("重新檢測並同步全部", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }

            GroupBox("本機 CLI / OAuth 憑證狀態") {
                VStack(alignment: .leading, spacing: 8) {
                    diagRow(title: "Antigravity CLI (agy usage --json)", detail: vm.agyPathStatus)
                    diagRow(title: "Grok CLI (~/.grok/auth.json)", detail: vm.grokFileStatus)
                    diagRow(title: "Claude Code (Keychain / credentials.json)", detail: vm.claudeFileStatus)
                    diagRow(title: "ChatGPT / Codex (~/.codex/auth.json)", detail: vm.codexFileStatus)
                    diagRow(title: "Gemini CLI (~/.gemini/oauth_creds.json)", detail: vm.geminiFileStatus)
                }
                .padding(6)
            }

            GroupBox("內建 WebKit 網頁登入狀態 (免讀取外部瀏覽器加密資料庫)") {
                VStack(alignment: .leading, spacing: 8) {
                    Text(vm.webCookieSummary)
                        .font(.system(size: 12))

                    HStack(spacing: 10) {
                        ForEach([AIProvider.claude, .chatgpt, .grok]) { provider in
                            Button {
                                WebLoginWindowController.shared.openLogin(for: provider)
                            } label: {
                                Label("登入 \(provider.displayName)", systemImage: "person.crop.circle.badge.checkmark")
                            }
                            .controlSize(.small)
                        }
                    }
                }
                .padding(6)
            }

            GroupBox("目前各 AI 最新同步回報") {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(AIProvider.allCases) { p in
                            let st = store.state(for: p)
                            HStack(alignment: .top) {
                                Text(p.displayName)
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .frame(width: 86, alignment: .leading)
                                Text("[\(st.source.rawValue)] \(st.primaryBucket.formattedRemainingText)")
                                    .font(.system(size: 11.5, design: .monospaced))
                                Spacer()
                                Text(st.lastError ?? st.statusNote ?? "正常")
                                    .font(.system(size: 11))
                                    .foregroundColor(st.lastError != nil ? .orange : .secondary)
                                    .multilineTextAlignment(.trailing)
                            }
                        }
                    }
                    .padding(6)
                }
            }
        }
        .padding(8)
        .task {
            await vm.runLocalChecks(store: store)
        }
    }

    private func diagRow(title: String, detail: String) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 12, weight: .medium))
            Spacer()
            Text(detail)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundColor(.secondary)
        }
    }
}
