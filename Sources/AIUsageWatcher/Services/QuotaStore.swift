import AppKit
import Foundation
import SwiftUI

struct PersistedAppStorage: Codable {
    var configs: [String: ProviderConfig]
    var states: [String: ProviderQuotaState]
    var isFloatingWidgetVisible: Bool
    var isFloatingPinned: Bool
    var isFloatingCompact: Bool
    var floatingOpacity: Double
    var showMenuBarText: Bool
    var refreshIntervalMinutes: Int
    var allowClaudeKeychainLookup: Bool
}

@MainActor
final class QuotaStore: ObservableObject {
    static let shared = QuotaStore(directory: FileManager.default.urls(for: .applicationSupportDirectory,
        in: .userDomainMask).first!.appendingPathComponent("AIUsageWatcher"), live: true)

    @Published private(set) var records: [AccountID: AccountRecord] = [:]
    @Published private(set) var accounts: [AccountID] = []
    @Published private(set) var collapsed: Set<AIProvider> = []
    @Published var sortByRemaining = false { didSet { saveToDisk() } }
    @Published private(set) var storageError: String?
    @Published private(set) var isRefreshing = false
    @Published private(set) var refreshingProviders: Set<AccountID> = []
    @Published private(set) var signingIn: Set<AccountID> = []
    private var revisions: [AccountID: UUID] = [:]
    private let directory: URL
    private let secrets: AccountSecrets
    private let live: Bool
    private var ready = false
    private let fetchOverride: ((AccountID) async throws -> ProviderFetchSnapshot)?
    private var storageFileURL: URL { directory.appendingPathComponent("quota_state_v2.json") }
    private(set) var readOnly = false
    @Published var now: Date = Date()

    // Window & UI Preferences
    @Published var isFloatingWidgetVisible: Bool = true {
        didSet {
            saveToDisk()
            onFloatingVisibilityChanged?(isFloatingWidgetVisible)
        }
    }
    @Published var isFloatingPinned: Bool = true {
        didSet {
            saveToDisk()
            onFloatingStyleChanged?()
        }
    }
    @Published var isFloatingCompact: Bool = false {
        didSet {
            saveToDisk()
            onFloatingStyleChanged?()
        }
    }
    @Published var floatingOpacity: Double = 0.80 {
        didSet {
            saveToDisk()
            onFloatingStyleChanged?()
        }
    }
    @Published var showMenuBarText: Bool = true {
        didSet { saveToDisk() }
    }
    @Published var refreshIntervalMinutes: Int = 10 {
        didSet {
            saveToDisk()
            if ready && live { scheduleRefreshTimer() }
        }
    }
    @Published var allowClaudeKeychainLookup: Bool = true {
        didSet { saveToDisk() }
    }

    // Hooks for Window Controller synchronization
    var onFloatingVisibilityChanged: ((Bool) -> Void)?
    var onFloatingStyleChanged: (() -> Void)?

    private let claudeRecovery = ClaudeRecovery()

    private func claudeSnapshot(allowed: Bool) async throws -> ProviderFetchSnapshot {
        try await claudeRecovery.fetch(allowed: allowed) {
            try await CLIFetchers.fetchClaudeOAuthUsage(allowKeychain: allowed)
        }
    }

    private var refreshTimer: Timer?
    private var tickTimer: Timer?

    init(directory: URL, live: Bool = false, secrets: AccountSecrets = KeychainSecrets(),
         fetch: ((AccountID) async throws -> ProviderFetchSnapshot)? = nil) {
        self.directory = directory
        self.live = live
        self.secrets = secrets
        self.fetchOverride = fetch
        do {
            try loadFromDisk()
            ready = true
            saveToDisk()
        } catch {
            readOnly = true
            storageError = "讀取設定或鑰匙圈失敗，原檔已保留。請確認存取權限後重啟。"
            return
        }
        checkExpiredManualWindows()
        if live {
            scheduleTickTimer()
            scheduleRefreshTimer()
            Task { await refreshAll() }
        }
    }

    var enabledProviders: [AccountID] { accounts.filter { config(for: $0).isEnabled } }

    var sharesGeminiQuota: Bool {
        let gem = state(for: .gemini)
        let agy = state(for: .antigravity)
        let g = config(for: .gemini)
        let a = config(for: .antigravity)
        return g.isEnabled && a.isEnabled && g.preferAutoSync && a.preferAutoSync
            && g.linkGeminiFromAntigravity && gem.source == .linkedAGY && agy.source == .autoCLI
            && gem.lastError == nil && agy.lastError == nil
            && gem.primaryBucket.id == agy.primaryBucket.id
            && gem.secondaryBucket?.id == agy.secondaryBucket?.id
    }

    var displayedProviders: [AccountID] {
        let enabled = enabledProviders
        let shared = sharesGeminiQuota
        return AIProvider.allCases.flatMap { platform -> [AccountID] in
            let group = enabled.filter { $0.provider == platform && !(shared && $0 == .gemini) }
            guard sortByRemaining else { return group }
            return group.sorted { remaining($0) > remaining($1) }
        }
    }

    private func remaining(_ key: AccountID) -> Double {
        let s = state(for: key)
        if s.lastError != nil || needsLogin(key) { return -1 }
        return s.primaryBucket.clampedRemainingPercent
    }

    func needsLogin(_ key: AccountID) -> Bool {
        config(for: key).preferAutoSync && state(for: key).isUnconnectedDefault
    }

    var visibleGroups: [AIProvider] {
        let visible = Set(displayedProviders.map(\.provider))
        return AIProvider.allCases.filter { visible.contains($0) }
    }

    func group(_ platform: AIProvider) -> [AccountID] {
        displayedProviders.filter { $0.provider == platform }
    }

    func toggleCollapse(_ platform: AIProvider) {
        if !collapsed.insert(platform).inserted { collapsed.remove(platform) }
        saveToDisk()
    }

    func alias(_ key: AccountID) -> String {
        let text = records[key]?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !text.isEmpty { return text }
        let same = accounts.filter { $0.provider == key.provider }
        if same.count < 2 { return "" }
        return key.isPrimary ? "預設" : "帳號 \((same.firstIndex(of: key) ?? 0) + 1)"
    }

    func quotaTitle(for key: AccountID) -> String {
        var title = key.provider.displayName
        if key == .antigravity && sharesGeminiQuota { title = "Gemini + AGY" }
        if key.provider == .gemini && state(for: key).source == .linkedAGY { title = "Gemini · AGY" }
        let suffix = alias(key)
        return suffix.isEmpty ? title : "\(title) · \(suffix)"
    }

    var lowestAccount: AccountID? {
        displayedProviders.filter { remaining($0) >= 0 }.min { remaining($0) < remaining($1) }
    }

    var menuBarSummaryText: String {
        guard let lowest = lowestAccount else { return "AI" }
        let code = lowest == .antigravity && sharesGeminiQuota ? "GEM/AGY" : lowest.provider.shortCode
        let name = alias(lowest)
        let suffix = name.isEmpty ? "" : "·" + name.prefix(6)
        return "\(code)\(suffix) \(Int(round(remaining(lowest))))%"
    }

    func config(for key: AccountID) -> ProviderConfig {
        records[key]?.config ?? .defaultConfig(for: key.provider)
    }

    func state(for key: AccountID) -> ProviderQuotaState {
        records[key]?.state ?? .initial(for: key.provider, config: config(for: key))
    }

    @discardableResult
    func addAccount(_ platform: AIProvider, name: String = "") -> AccountID {
        let key = AccountID(platform, profile: UUID())
        guard !readOnly else { return key }
        records[key] = AccountRecord(key, name: name)
        accounts.append(key)
        collapsed.remove(platform)
        saveToDisk()
        return key
    }

    func rename(_ key: AccountID, to name: String) {
        records[key]?.name = String(name.prefix(32))
        saveToDisk()
    }

    func removeAccount(_ key: AccountID) {
        guard !readOnly, !key.isPrimary, records[key] != nil, !signingIn.contains(key) else { return }
        if enabledProviders == [key] { records[AccountID(key.provider)]?.config.isEnabled = true }
        revisions.removeValue(forKey: key)
        accounts.removeAll { $0 == key }
        records.removeValue(forKey: key)
        saveToDisk()
        guard storageError == nil else { return }
        if live && key.provider.supportsWebSessionSync {
            WebLoginWindowController.shared.dismiss(key)
            WebSessionFetcher.discard(key)
        }
        if let home = isolatedHome(key), FileManager.default.fileExists(atPath: home.path) {
            do { try FileManager.default.removeItem(at: home) }
            catch { storageError = "已移除帳號，但無法刪除對應的本機 CLI 目錄。" }
        }
    }

    func updateConfig(for key: AccountID, _ mutate: (inout ProviderConfig) -> Void) {
        guard !readOnly, var record = records[key] else { return }
        let old = record.config
        mutate(&record.config)
        if old.isEnabled && !record.config.isEnabled && enabledProviders.count <= 1 { return }
        if old.customCookieHeader != record.config.customCookieHeader {
            guard key.isPrimary else { return }
            do {
                try secrets.write(record.config.customCookieHeader, for: key)
                record.hasStoredSecret = !(record.config.customCookieHeader ?? "").isEmpty
            } catch {
                storageError = "鑰匙圈寫入失敗，已保留原有登入設定。"
                return
            }
        }
        if record.state.source == .manual &&
            (old.manualMaxCount != record.config.manualMaxCount || old.manualWindowHours != record.config.manualWindowHours) {
            recalculateManualBucket(state: &record.state, config: record.config)
        }
        revisions[key] = UUID()
        records[key] = record
        saveToDisk()
        if live && record.config.isEnabled && record.config.preferAutoSync && (!old.isEnabled || !old.preferAutoSync) {
            Task { await refresh(provider: key) }
        }
    }

    func completeWebLogin(_ key: AccountID) async {
        guard records[key] != nil, !readOnly, !refreshingProviders.contains(key) else { return }
        useWebOnly(key, true)
        records[key]?.config.preferAutoSync = true
        await refresh(provider: key)
    }

    func useWebOnly(_ key: AccountID, _ enabled: Bool) {
        guard key.isPrimary, key.provider.supportsWebSessionSync else { return }
        revisions[key] = UUID()
        records[key]?.webOnly = enabled
        saveToDisk()
    }

    // MARK: - Auto Sync Orchestration

    // Share a single CLI response only within one refresh. In particular,
    // Gemini must fetch fresh data even if the AGY card is hidden.
    @MainActor
    private final class RefreshCycle {
        private var agy: Result<AntigravityCombinedResult, Error>?

        func antigravity() async throws -> AntigravityCombinedResult {
            if let agy { return try agy.get() }
            do {
                let result = try await CLIFetchers.fetchAntigravityUsage()
                agy = .success(result)
                return result
            } catch {
                agy = .failure(error)
                throw error
            }
        }
    }

    func refreshAll() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer {
            isRefreshing = false
            now = Date()
            saveToDisk()
        }

        checkExpiredManualWindows()

        let cycle = RefreshCycle()
        if config(for: .antigravity).isEnabled && config(for: .antigravity).preferAutoSync {
            await refresh(provider: .antigravity, cycle: cycle, saveAfter: false)
        }

        for provider in accounts where provider != .antigravity && !signingIn.contains(provider) {
            let cfg = config(for: provider)
            if cfg.isEnabled && cfg.preferAutoSync {
                await refresh(provider: provider, cycle: cycle, saveAfter: false)
            }
        }
    }

    func refresh(provider: AccountID) async {
        await refresh(provider: provider, cycle: RefreshCycle(), saveAfter: true)
    }

    private func refresh(provider: AccountID, cycle: RefreshCycle, saveAfter: Bool) async {
        guard !readOnly, records[provider] != nil, refreshingProviders.insert(provider).inserted else { return }
        let ticket = UUID()
        revisions[provider] = ticket
        defer {
            refreshingProviders.remove(provider)
            if saveAfter {
                now = Date()
                saveToDisk()
            }
        }

        let cfg = config(for: provider)

        do {
            let snapshot: ProviderFetchSnapshot
            if let fetchOverride {
                snapshot = try await fetchOverride(provider)
            } else if !provider.isPrimary || records[provider]?.webOnly == true {
                snapshot = try await profileSnapshot(provider, config: cfg)
            } else {
                snapshot = try await fetchAutoSnapshot(for: provider.provider, config: cfg, cycle: cycle)
            }
            guard revisions[provider] == ticket else { return }
            guard snapshot.provider == provider.provider else { throw FetchError.invalidResponse("帳號來源不符") }
            applySnapshot(snapshot, to: provider)
        } catch {
            guard revisions[provider] == ticket else { return }
            var st = state(for: provider)
            if error is CancellationError { return }
            if provider.provider == .claude && !(error is ClaudeSyncFailure) {
                st.lastError = "網頁 " + ClaudeSyncFailure.reason(error)
            } else {
                st.lastError = error.localizedDescription
            }
            if st.isGoogleQuota {
                if case FetchError.notAuthenticated = error { st.loginExpired = true }
                else { st.loginExpired = nil }
            }
            records[provider]?.state = st
        }
    }

    private func isolatedHome(_ key: AccountID) -> URL? {
        guard let profile = key.profile, !key.provider.supportsWebSessionSync else { return nil }
        return directory.appendingPathComponent("Profiles").appendingPathComponent(profile.uuidString)
    }

    func login(_ key: AccountID) {
        guard !readOnly, records[key] != nil else { return }
        if key.provider.supportsWebSessionSync {
            WebLoginWindowController.shared.openLogin(for: key)
            return
        }
        guard let home = isolatedHome(key), !refreshingProviders.contains(key), signingIn.insert(key).inserted else { return }
        Task {
            defer { signingIn.remove(key) }
            do {
                try await CLIFetchers.loginGoogleProfile(home)
                guard records[key] != nil else { return }
                records[key]?.config.preferAutoSync = true
                await refresh(provider: key)
            } catch {
                records[key]?.state.lastError = "登入未完成，請確認 agy 已安裝並在瀏覽器完成授權。"
                saveToDisk()
            }
        }
    }

    private func profileSnapshot(_ key: AccountID, config: ProviderConfig) async throws -> ProviderFetchSnapshot {
        switch key.provider {
        case .claude: return try await WebSessionFetcher.forAccount(key).fetchClaudeWebUsage()
        case .chatgpt: return try await WebSessionFetcher.forAccount(key).fetchChatGPTWebUsage()
        case .grok: return try await WebSessionFetcher.forAccount(key).fetchGrokWebUsage(modelName: config.grokModelName)
        case .gemini, .antigravity:
            guard let home = isolatedHome(key) else { throw FetchError.notAuthenticated("請登入 Google 帳號") }
            let result = try await CLIFetchers.fetchAntigravityUsage(profileHome: home)
            if key.provider == .antigravity { return result.antigravitySnapshot }
            guard let gem = result.geminiGroupSnapshot else {
                throw FetchError.invalidResponse("這個 Google 帳號沒有回傳 Gemini 額度群組")
            }
            return gem
        }
    }

    private func fetchAutoSnapshot(for provider: AIProvider, config: ProviderConfig, cycle: RefreshCycle) async throws -> ProviderFetchSnapshot {
        switch provider {
        case .antigravity:
            let combined = try await cycle.antigravity()
            let gem = self.config(for: .gemini)
            if !isRefreshing, gem.isEnabled, gem.preferAutoSync, gem.linkGeminiFromAntigravity,
               records[.gemini]?.webOnly != true, state(for: .gemini).source == .linkedAGY, let linked = combined.geminiGroupSnapshot {
                applySnapshot(linked)
            }
            return combined.antigravitySnapshot

        case .claude:
            var attempts: [ClaudeSync.Attempt] = []
            if let customCookie = config.customCookieHeader, !customCookie.isEmpty {
                await WebSessionFetcher.shared.injectCookieHeader(customCookie, domain: ".claude.ai")
                attempts.append(("自訂網頁", { try await CLIFetchers.fetchClaudeDirectHTTP(cookieHeader: customCookie) }))
                attempts.append(("內建網頁", { try await WebSessionFetcher.shared.fetchClaudeWebUsage() }))
            }
            let triedWeb = !attempts.isEmpty
            let allowed = allowClaudeKeychainLookup
            attempts.append(("Claude Code", { try await self.claudeSnapshot(allowed: allowed) }))
            if !triedWeb {
                attempts.append(("內建網頁", { try await WebSessionFetcher.shared.fetchClaudeWebUsage() }))
            }
            return try await ClaudeSync.run(attempts)

        case .chatgpt:
            if let customCookie = config.customCookieHeader, !customCookie.isEmpty {
                await WebSessionFetcher.shared.injectCookieHeader(customCookie, domain: ".chatgpt.com")
                if let webSnap = try? await WebSessionFetcher.shared.fetchChatGPTWebUsage() {
                    return webSnap
                }
            }
            do {
                return try await CLIFetchers.fetchChatGPTCodexUsage()
            } catch {
                // Fallback to authenticated chatgpt.com web session if available
                return try await WebSessionFetcher.shared.fetchChatGPTWebUsage()
            }

        case .gemini:
            guard config.linkGeminiFromAntigravity else {
                return try await CLIFetchers.fetchGeminiCLIUsage()
            }
            let combined = try await cycle.antigravity()
            let agy = self.config(for: .antigravity)
            if !isRefreshing, agy.isEnabled, agy.preferAutoSync, records[.antigravity]?.webOnly != true {
                applySnapshot(combined.antigravitySnapshot)
            }
            guard let gem = combined.geminiGroupSnapshot else {
                throw FetchError.invalidResponse("Antigravity 未回傳 Gemini 額度群組")
            }
            return gem

        case .grok:
            // 1. Automatic zero-config Grok CLI (~/.grok/auth.json -> cli-chat-proxy.grok.com/v1/billing?format=credits)
            if let cliSnap = try? await CLIFetchers.fetchGrokCLIUsage() {
                return cliSnap
            }
            // 2. Fallback to pasted browser Cookie or WebKit session
            if let customCookie = config.customCookieHeader, !customCookie.isEmpty {
                await WebSessionFetcher.shared.injectCookieHeader(customCookie, domain: ".grok.com")
                if let directSnap = try? await CLIFetchers.fetchGrokDirectHTTP(cookieHeader: customCookie, modelName: config.grokModelName) {
                    return directSnap
                }
            }
            if await WebSessionFetcher.shared.hasSessionCookies(for: "grok.com") {
                return try await WebSessionFetcher.shared.fetchGrokWebUsage(modelName: config.grokModelName)
            }
            // Surface the CLI error directly if neither CLI auth.json nor web session is present
            return try await CLIFetchers.fetchGrokCLIUsage()
        }
    }

    // MARK: - Interactive Account Connection Helpers

    func connectGrokViaCLI() async -> Result<String, Error> {
        do {
            let snap = try await CLIFetchers.fetchGrokCLIUsage()
            useWebOnly(.grok, false)
            applySnapshot(snap)
            saveToDisk()
            return .success("成功串接本機 Grok CLI！目前\(snap.primaryBucket.label)剩餘 \(snap.primaryBucket.formattedRemainingText)")
        } catch {
            return .failure(error)
        }
    }

    func launchCLILoginInTerminal(command: String) {
        let scriptContent = """
        #!/usr/bin/env bash
        clear
        echo "=========================================="
        echo " 🚀 正在啟動 \(command) ..."
        echo " 完成瀏覽器登入授權後，回到 AI Usage Watcher 點擊同步即可！"
        echo "=========================================="
        echo ""
        \(command)
        echo ""
        exec "$SHELL"
        """
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("ai_usage_watcher_cli_login.command")
        try? scriptContent.write(to: tempURL, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tempURL.path)
        NSWorkspace.shared.open(tempURL)
    }

    func restartApplication() {
        saveToDisk()
        let bundleURL = Bundle.main.bundleURL
        if bundleURL.pathExtension == "app" {
            let config = NSWorkspace.OpenConfiguration()
            config.createsNewApplicationInstance = true
            NSWorkspace.shared.openApplication(at: bundleURL, configuration: config) { _, _ in
                DispatchQueue.main.async {
                    NSApplication.shared.terminate(nil)
                }
            }
        } else {
            let exePath = Bundle.main.executablePath ?? ProcessInfo.processInfo.arguments[0]
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/bin/sh")
            task.arguments = ["-c", "sleep 0.4 && \"\(exePath)\" &"]
            try? task.run()
            NSApplication.shared.terminate(nil)
        }
    }

    func connectClaudeViaKeychain() async -> Result<String, Error> {
        allowClaudeKeychainLookup = true
        do {
            let snap = try await claudeSnapshot(allowed: true)
            useWebOnly(.claude, false)
            applySnapshot(snap)
            saveToDisk()
            return .success("成功串接 Claude Code！目前剩餘 \(snap.primaryBucket.formattedRemainingText)")
        } catch {
            return .failure(error)
        }
    }

    func saveCookieAndSync(for provider: AIProvider, rawInput: String) async -> Result<String, Error> {
        let normalized = CLIFetchers.normalizeCookieHeader(from: rawInput, for: provider)
        guard !normalized.isEmpty else {
            return .failure(FetchError.invalidResponse("請先貼上有效的 Cookie 或 cURL 內容"))
        }

        updateConfig(for: AccountID(provider)) {
            $0.customCookieHeader = normalized
            $0.preferAutoSync = true
        }

        guard config(for: AccountID(provider)).customCookieHeader == normalized else {
            return .failure(FetchError.invalidResponse("無法保存登入設定"))
        }
        let domain: String
        switch provider {
        case .claude: domain = ".claude.ai"
        case .grok: domain = ".grok.com"
        case .chatgpt: domain = ".chatgpt.com"
        default: domain = ""
        }
        if !domain.isEmpty {
            await WebSessionFetcher.shared.injectCookieHeader(normalized, domain: domain)
        }

        await refresh(provider: AccountID(provider))
        let st = state(for: AccountID(provider))
        if st.lastError == nil && (st.source == .webSession || st.source == .autoCLI) {
            return .success("成功串接 \(provider.displayName)！目前 \(st.primaryBucket.label): \(st.primaryBucket.formattedRemainingText)")
        } else {
            return .failure(FetchError.notAuthenticated(st.lastError ?? "同步失敗，請確認貼上的 Cookie 是否來自已登入頁面"))
        }
    }

    private func applySnapshot(_ snapshot: ProviderFetchSnapshot, to target: AccountID? = nil) {
        let key = target ?? AccountID(snapshot.provider)
        guard records[key] != nil else { return }
        var st = state(for: key)
        st.source = snapshot.source
        st.primaryBucket = snapshot.primaryBucket
        st.secondaryBucket = snapshot.secondaryBucket
        st.extraBuckets = snapshot.extraBuckets
        st.statusNote = snapshot.statusNote
        st.lastUpdatedAt = Date()
        st.lastError = nil
        st.loginExpired = nil
        records[key]?.state = st

        if let detectedPlan = snapshot.detectedPlanLabel, !detectedPlan.isEmpty {
            var cfg = config(for: key)
            if cfg.planLabel == snapshot.provider.defaultPlanName {
                cfg.planLabel = detectedPlan
                records[key]?.config = cfg
            }
        }
    }

    // MARK: - Manual Tracking Actions

    func incrementManualUsage(for provider: AccountID, delta: Int) {
        guard !readOnly, records[provider] != nil else { return }
        revisions[provider] = UUID()
        let cfg = config(for: provider)
        var st = state(for: provider)
        let maxCount = max(1, cfg.manualMaxCount)

        // If transitioning from auto mode to manual quick adjustment, derive initial count from current %
        if st.source != .manual {
            let impliedUsed = Int(round((100.0 - st.primaryBucket.clampedRemainingPercent) / 100.0 * Double(maxCount)))
            st.manualUsedCount = impliedUsed
            st.source = .manual
        }

        st.manualUsedCount = max(0, min(maxCount, st.manualUsedCount + delta))
        if st.manualUsedCount > 0 && st.manualResetAt == nil {
            st.manualResetAt = Date().addingTimeInterval(cfg.manualWindowHours * 3600.0)
        } else if st.manualUsedCount == 0 {
            st.manualResetAt = nil
        }

        recalculateManualBucket(state: &st, config: cfg)
        st.secondaryBucket = nil
        st.extraBuckets = []
        st.lastError = nil
        st.lastUpdatedAt = Date()
        st.statusNote = "手動紀錄中"
        records[provider]?.state = st
        saveToDisk()
    }

    func setManualRemainingPercent(for provider: AccountID, remainingPercent: Double) {
        guard !readOnly, records[provider] != nil else { return }
        revisions[provider] = UUID()
        let cfg = config(for: provider)
        var st = state(for: provider)
        let clamped = max(0.0, min(100.0, remainingPercent))
        let maxCount = max(1, cfg.manualMaxCount)

        st.source = .manual
        st.manualUsedCount = max(0, min(maxCount, Int(round((100.0 - clamped) / 100.0 * Double(maxCount)))))
        if clamped < 100.0 && st.manualResetAt == nil {
            st.manualResetAt = Date().addingTimeInterval(cfg.manualWindowHours * 3600.0)
        } else if clamped >= 100.0 {
            st.manualResetAt = nil
        }

        st.primaryBucket = QuotaBucket(
            id: "manual-primary",
            label: ProviderQuotaState.windowLabel(hours: cfg.manualWindowHours),
            remainingPercent: clamped,
            remainingCount: max(0, maxCount - st.manualUsedCount),
            maxCount: maxCount,
            resetAt: st.manualResetAt
        )
        st.secondaryBucket = nil
        st.extraBuckets = []
        st.lastError = nil
        st.lastUpdatedAt = Date()
        st.statusNote = clamped <= 0.5 ? "已標記達上限，開始重置倒數" : "手動調整額度"
        records[provider]?.state = st
        saveToDisk()
    }

    func resetManualQuota(for provider: AccountID) {
        guard !readOnly, records[provider] != nil else { return }
        revisions[provider] = UUID()
        let cfg = config(for: provider)
        var st = state(for: provider)
        st.source = .manual
        st.manualUsedCount = 0
        st.manualResetAt = nil
        recalculateManualBucket(state: &st, config: cfg)
        st.secondaryBucket = nil
        st.extraBuckets = []
        st.lastError = nil
        st.lastUpdatedAt = Date()
        st.statusNote = "已手動重置為 100%"
        records[provider]?.state = st
        saveToDisk()
    }

    private func recalculateManualBucket(state st: inout ProviderQuotaState, config cfg: ProviderConfig) {
        let maxCount = max(1, cfg.manualMaxCount)
        let used = max(0, min(maxCount, st.manualUsedCount))
        let remaining = max(0, maxCount - used)
        let pct = Double(remaining) / Double(maxCount) * 100.0
        st.primaryBucket = QuotaBucket(
            id: "manual-primary",
            label: ProviderQuotaState.windowLabel(hours: cfg.manualWindowHours),
            remainingPercent: pct,
            remainingCount: remaining,
            maxCount: maxCount,
            resetAt: st.manualResetAt
        )
    }

    private func checkExpiredManualWindows() {
        let current = Date()
        var changed = false
        for provider in accounts {
            var st = state(for: provider)
            if st.source == .manual, let resetAt = st.manualResetAt, current >= resetAt {
                st.manualUsedCount = 0
                st.manualResetAt = nil
                recalculateManualBucket(state: &st, config: config(for: provider))
                st.statusNote = "倒數結束，已自動重置為 100%"
                st.lastUpdatedAt = current
                records[provider]?.state = st
                changed = true
            }
        }
        if changed {
            saveToDisk()
        }
    }

    // MARK: - Timers

    private func scheduleTickTimer() {
        tickTimer?.invalidate()
        tickTimer = Timer.scheduledTimer(withTimeInterval: 30.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self = self else { return }
                self.now = Date()
                self.checkExpiredManualWindows()
            }
        }
    }

    private func scheduleRefreshTimer() {
        refreshTimer?.invalidate()
        let interval = TimeInterval(max(1, refreshIntervalMinutes) * 60)
        refreshTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                await self?.refreshAll()
            }
        }
    }

    // MARK: - Persistence

    private func loadFromDisk() throws {
        let fm = FileManager.default
        let legacy = directory.appendingPathComponent("quota_state_v1.json")
        let decoder = JSONDecoder()
        var list = AccountID.defaults.map { AccountRecord($0) }
        // Never let @Published observers save a partially restored archive.
        if fm.fileExists(atPath: storageFileURL.path) {
            let data = try Data(contentsOf: storageFileURL)
            let saved = try decoder.decode(AccountArchive.self, from: data)
            try saved.validate()
            list = saved.records
            for index in list.indices where list[index].hasStoredSecret {
                let key = list[index].key
                guard key.isPrimary else { throw CocoaError(.fileReadCorruptFile) }
                list[index].config.customCookieHeader = try secrets.read(key)
            }
            collapsed = saved.collapsed
            sortByRemaining = saved.sortByRemaining
            isFloatingWidgetVisible = saved.isFloatingWidgetVisible
            isFloatingPinned = saved.isFloatingPinned
            isFloatingCompact = saved.isFloatingCompact
            floatingOpacity = saved.floatingOpacity
            showMenuBarText = saved.showMenuBarText
            refreshIntervalMinutes = saved.refreshIntervalMinutes
            allowClaudeKeychainLookup = saved.allowClaudeKeychainLookup
        } else if fm.fileExists(atPath: legacy.path) {
            let saved = try decoder.decode(PersistedAppStorage.self, from: Data(contentsOf: legacy))
            // Preserve the original for rollback, with access limited to its owner.
            if live { try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: legacy.path) }
            for i in list.indices {
                let key = list[i].key
                let config = saved.configs[key.id] ?? list[i].config
                let state = saved.states[key.id] ?? .initial(for: key.provider, config: config)
                guard state.provider == key.provider else { throw CocoaError(.fileReadCorruptFile) }
                list[i].config = config
                list[i].state = state
                if let secret = config.customCookieHeader, !secret.isEmpty {
                    try secrets.write(secret, for: key)
                    list[i].hasStoredSecret = true
                }
            }
            isFloatingWidgetVisible = saved.isFloatingWidgetVisible
            isFloatingPinned = saved.isFloatingPinned
            isFloatingCompact = saved.isFloatingCompact
            floatingOpacity = saved.floatingOpacity
            showMenuBarText = saved.showMenuBarText
            refreshIntervalMinutes = saved.refreshIntervalMinutes
            allowClaudeKeychainLookup = saved.allowClaudeKeychainLookup
        }
        accounts = list.map(\.key)
        records = Dictionary(uniqueKeysWithValues: list.map { ($0.key, $0) })
    }

    func saveToDisk() {
        guard ready, !readOnly else { return }
        let clean = accounts.compactMap { key -> AccountRecord? in
            guard var record = records[key] else { return nil }
            record.config.customCookieHeader = nil
            return record
        }
        let saved = AccountArchive(version: 2, records: clean, collapsed: collapsed, sortByRemaining: sortByRemaining,
            isFloatingWidgetVisible: isFloatingWidgetVisible, isFloatingPinned: isFloatingPinned,
            isFloatingCompact: isFloatingCompact, floatingOpacity: floatingOpacity,
            showMenuBarText: showMenuBarText, refreshIntervalMinutes: refreshIntervalMinutes,
            allowClaudeKeychainLookup: allowClaudeKeychainLookup)
        do {
            try saved.validate()
            let fm = FileManager.default
            try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let data = try JSONEncoder().encode(saved)
            try data.write(to: storageFileURL, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: storageFileURL.path)
            storageError = nil
        } catch {
            storageError = "多帳號設定儲存失敗，請檢查磁碟空間與資料夾權限。"
        }
    }
}
