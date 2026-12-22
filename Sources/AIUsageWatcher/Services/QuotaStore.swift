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
    static let shared = QuotaStore()

    @Published var configs: [AIProvider: ProviderConfig] = [:]
    @Published var states: [AIProvider: ProviderQuotaState] = [:]
    @Published var isRefreshing: Bool = false
    @Published var refreshingProviders: Set<AIProvider> = []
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
    @Published var floatingOpacity: Double = 0.96 {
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
            scheduleRefreshTimer()
        }
    }
    @Published var allowClaudeKeychainLookup: Bool = true {
        didSet { saveToDisk() }
    }

    // Hooks for Window Controller synchronization
    var onFloatingVisibilityChanged: ((Bool) -> Void)?
    var onFloatingStyleChanged: (() -> Void)?

    private var refreshTimer: Timer?
    private var tickTimer: Timer?

    private var storageFileURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("AIUsageWatcher", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("quota_state_v1.json")
    }

    private init() {
        loadFromDisk()
        checkExpiredManualWindows()
        scheduleTickTimer()
        scheduleRefreshTimer()

        Task {
            await refreshAll()
        }
    }

    // MARK: - Computed Helpers

    var enabledProviders: [AIProvider] {
        AIProvider.allCases.filter { configs[$0]?.isEnabled ?? true }
    }

    // Compare bucket identities, never rounded percentages. Keep the AGY card
    // so the other model groups remain available in the expanded view.
    var sharesGeminiQuota: Bool {
        let gem = state(for: .gemini)
        let agy = state(for: .antigravity)
        let gemConfig = config(for: .gemini)
        let agyConfig = config(for: .antigravity)
        return gemConfig.isEnabled && agyConfig.isEnabled
            && gemConfig.preferAutoSync && agyConfig.preferAutoSync
            && gemConfig.linkGeminiFromAntigravity
            && gem.source == .linkedAGY && agy.source == .autoCLI
            && gem.lastError == nil && agy.lastError == nil
            && gem.primaryBucket.id == agy.primaryBucket.id
            && gem.secondaryBucket?.id == agy.secondaryBucket?.id
    }

    var displayedProviders: [AIProvider] {
        sharesGeminiQuota ? enabledProviders.filter { $0 != .gemini } : enabledProviders
    }

    func quotaTitle(for provider: AIProvider) -> String {
        if provider == .antigravity && sharesGeminiQuota { return "Gemini + AGY" }
        if provider == .gemini && state(for: .gemini).source == .linkedAGY { return "Gemini · AGY" }
        return provider.displayName
    }

    var menuBarSummaryText: String {
        let active = displayedProviders.compactMap { states[$0] }
        guard !active.isEmpty else { return "AI" }
        // Show the provider with the lowest remaining primary quota so user spots bottlenecks immediately
        if let lowest = active.min(by: { $0.primaryBucket.clampedRemainingPercent < $1.primaryBucket.clampedRemainingPercent }) {
            let pct = Int(round(lowest.primaryBucket.clampedRemainingPercent))
            let code = lowest.provider == .antigravity && sharesGeminiQuota ? "GEM/AGY" : lowest.provider.shortCode
            return "\(code) \(pct)%"
        }
        return "AI"
    }

    func config(for provider: AIProvider) -> ProviderConfig {
        configs[provider] ?? ProviderConfig.defaultConfig(for: provider)
    }

    func state(for provider: AIProvider) -> ProviderQuotaState {
        states[provider] ?? ProviderQuotaState.initial(for: provider, config: config(for: provider))
    }

    func updateConfig(for provider: AIProvider, _ mutate: (inout ProviderConfig) -> Void) {
        let oldEnabled = config(for: provider).isEnabled
        var cfg = config(for: provider)
        mutate(&cfg)
        configs[provider] = cfg

        // If currently in manual mode, recalculate manual bucket ceiling & labels immediately
        var st = state(for: provider)
        if st.source == .manual {
            recalculateManualBucket(state: &st, config: cfg)
            states[provider] = st
        }
        saveToDisk()

        // A hidden card can hold an older snapshot than its visible counterpart.
        if !oldEnabled, cfg.isEnabled, cfg.preferAutoSync,
           provider == .gemini || provider == .antigravity {
            Task { await refresh(provider: provider) }
        }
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

        for provider in AIProvider.allCases where provider != .antigravity {
            let cfg = config(for: provider)
            if cfg.isEnabled && cfg.preferAutoSync {
                await refresh(provider: provider, cycle: cycle, saveAfter: false)
            }
        }
    }

    func refresh(provider: AIProvider) async {
        await refresh(provider: provider, cycle: RefreshCycle(), saveAfter: true)
    }

    private func refresh(provider: AIProvider, cycle: RefreshCycle, saveAfter: Bool) async {
        refreshingProviders.insert(provider)
        defer {
            refreshingProviders.remove(provider)
            if saveAfter {
                now = Date()
                saveToDisk()
            }
        }

        let cfg = config(for: provider)

        do {
            let snapshot = try await fetchAutoSnapshot(for: provider, config: cfg, cycle: cycle)
            applySnapshot(snapshot)
        } catch {
            var st = state(for: provider)
            st.lastError = error.localizedDescription
            if st.source == .manual {
                recalculateManualBucket(state: &st, config: cfg)
            }
            states[provider] = st
        }
    }

    private func fetchAutoSnapshot(for provider: AIProvider, config: ProviderConfig, cycle: RefreshCycle) async throws -> ProviderFetchSnapshot {
        switch provider {
        case .antigravity:
            let combined = try await cycle.antigravity()
            let gem = self.config(for: .gemini)
            if !isRefreshing, gem.isEnabled, gem.preferAutoSync, gem.linkGeminiFromAntigravity,
               state(for: .gemini).source == .linkedAGY, let linked = combined.geminiGroupSnapshot {
                applySnapshot(linked)
            }
            return combined.antigravitySnapshot

        case .claude:
            if let customCookie = config.customCookieHeader, !customCookie.isEmpty {
                await WebSessionFetcher.shared.injectCookieHeader(customCookie, domain: ".claude.ai")
                if let directSnap = try? await CLIFetchers.fetchClaudeDirectHTTP(cookieHeader: customCookie) {
                    return directSnap
                }
                if let webSnap = try? await WebSessionFetcher.shared.fetchClaudeWebUsage() {
                    return webSnap
                }
            }
            do {
                return try await CLIFetchers.fetchClaudeOAuthUsage(allowKeychain: allowClaudeKeychainLookup)
            } catch {
                // Fallback to authenticated claude.ai web session if available
                return try await WebSessionFetcher.shared.fetchClaudeWebUsage()
            }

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
            do {
                return try await CLIFetchers.fetchGeminiCLIUsage()
            } catch {
                if config.linkGeminiFromAntigravity {
                    let combined = try await cycle.antigravity()
                    let agy = self.config(for: .antigravity)
                    if !isRefreshing, agy.isEnabled, agy.preferAutoSync {
                        applySnapshot(combined.antigravitySnapshot)
                    }
                    if let gem = combined.geminiGroupSnapshot {
                        return gem
                    }
                }
                throw error
            }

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
            let snap = try await CLIFetchers.fetchClaudeOAuthUsage(allowKeychain: true)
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

        updateConfig(for: provider) {
            $0.customCookieHeader = normalized
            $0.preferAutoSync = true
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

        await refresh(provider: provider)
        let st = state(for: provider)
        if st.source == .webSession || st.source == .autoCLI {
            return .success("成功串接 \(provider.displayName)！目前 \(st.primaryBucket.label): \(st.primaryBucket.formattedRemainingText)")
        } else {
            return .failure(FetchError.notAuthenticated(st.lastError ?? "同步失敗，請確認貼上的 Cookie 是否來自已登入頁面"))
        }
    }

    private func applySnapshot(_ snapshot: ProviderFetchSnapshot) {
        var st = state(for: snapshot.provider)
        st.source = snapshot.source
        st.primaryBucket = snapshot.primaryBucket
        st.secondaryBucket = snapshot.secondaryBucket
        st.extraBuckets = snapshot.extraBuckets
        st.statusNote = snapshot.statusNote
        st.lastUpdatedAt = Date()
        st.lastError = nil
        states[snapshot.provider] = st

        if let detectedPlan = snapshot.detectedPlanLabel, !detectedPlan.isEmpty {
            var cfg = config(for: snapshot.provider)
            if cfg.planLabel == snapshot.provider.defaultPlanName {
                cfg.planLabel = detectedPlan
                configs[snapshot.provider] = cfg
            }
        }
    }

    // MARK: - Manual Tracking Actions

    func incrementManualUsage(for provider: AIProvider, delta: Int) {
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
        st.lastUpdatedAt = Date()
        st.statusNote = "手動紀錄中"
        states[provider] = st
        saveToDisk()
    }

    func setManualRemainingPercent(for provider: AIProvider, remainingPercent: Double) {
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
        st.lastUpdatedAt = Date()
        st.statusNote = clamped <= 0.5 ? "已標記達上限，開始重置倒數" : "手動調整額度"
        states[provider] = st
        saveToDisk()
    }

    func resetManualQuota(for provider: AIProvider) {
        let cfg = config(for: provider)
        var st = state(for: provider)
        st.source = .manual
        st.manualUsedCount = 0
        st.manualResetAt = nil
        recalculateManualBucket(state: &st, config: cfg)
        st.secondaryBucket = nil
        st.extraBuckets = []
        st.lastUpdatedAt = Date()
        st.statusNote = "已手動重置為 100%"
        states[provider] = st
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
        for provider in AIProvider.allCases {
            var st = state(for: provider)
            if st.source == .manual, let resetAt = st.manualResetAt, current >= resetAt {
                st.manualUsedCount = 0
                st.manualResetAt = nil
                recalculateManualBucket(state: &st, config: config(for: provider))
                st.statusNote = "倒數結束，已自動重置為 100%"
                st.lastUpdatedAt = current
                states[provider] = st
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

    private func loadFromDisk() {
        for provider in AIProvider.allCases {
            let cfg = ProviderConfig.defaultConfig(for: provider)
            configs[provider] = cfg
            states[provider] = ProviderQuotaState.initial(for: provider, config: cfg)
        }

        guard let data = try? Data(contentsOf: storageFileURL),
              let decoded = try? JSONDecoder().decode(PersistedAppStorage.self, from: data) else {
            return
        }

        for provider in AIProvider.allCases {
            if let savedCfg = decoded.configs[provider.rawValue] {
                configs[provider] = savedCfg
            }
            if let savedState = decoded.states[provider.rawValue] {
                states[provider] = savedState
            }
        }
        isFloatingWidgetVisible = decoded.isFloatingWidgetVisible
        isFloatingPinned = decoded.isFloatingPinned
        isFloatingCompact = decoded.isFloatingCompact
        floatingOpacity = decoded.floatingOpacity
        showMenuBarText = decoded.showMenuBarText
        refreshIntervalMinutes = decoded.refreshIntervalMinutes
        if states[.claude]?.isUnconnectedDefault == true {
            allowClaudeKeychainLookup = true
        } else {
            allowClaudeKeychainLookup = decoded.allowClaudeKeychainLookup
        }
    }

    func saveToDisk() {
        var rawConfigs: [String: ProviderConfig] = [:]
        var rawStates: [String: ProviderQuotaState] = [:]
        for (k, v) in configs { rawConfigs[k.rawValue] = v }
        for (k, v) in states { rawStates[k.rawValue] = v }

        let payload = PersistedAppStorage(
            configs: rawConfigs,
            states: rawStates,
            isFloatingWidgetVisible: isFloatingWidgetVisible,
            isFloatingPinned: isFloatingPinned,
            isFloatingCompact: isFloatingCompact,
            floatingOpacity: floatingOpacity,
            showMenuBarText: showMenuBarText,
            refreshIntervalMinutes: refreshIntervalMinutes,
            allowClaudeKeychainLookup: allowClaudeKeychainLookup
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let encoded = try? encoder.encode(payload) {
            try? encoded.write(to: storageFileURL, options: .atomic)
        }
    }
}
