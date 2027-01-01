import AppKit
import SwiftUI
import WebKit

private final class TestVault: AccountSecrets {
    var data: [AccountID:String] = [:]
    func read(_ key: AccountID) throws -> String {
        guard let value = data[key] else { throw CocoaError(.fileNoSuchFile) }
        return value
    }
    func write(_ value: String?, for key: AccountID) throws { data[key] = value }
}

@main @MainActor struct AccountTests {
    static func testAgy() async throws {
        var waits: [UInt64] = []
        var calls = 0
        let value = try await CLIFetchers.retryAgy(sleep: { waits.append($0) }) {
            calls += 1
            if calls == 1 { throw CLIFetchers.agyFailure(status: 2, signalled: false, output: "SIGABRT") }
            if calls == 2 { throw FetchError.commandFailed("逾時") }
            return 98
        }
        precondition(value == 98 && waits == [3_000_000_000, 10_000_000_000])
        calls = 0
        do {
            try await CLIFetchers.retryAgy(sleep: { _ in }) {
                calls += 1
                throw FetchError.commandFailed("逾時")
            }
            preconditionFailure()
        } catch FetchError.commandFailed(let reason) {
            precondition(calls == 3 && reason.contains("2 次"))
        }
        do {
            try await CLIFetchers.retryAgy(sleep: { _ in preconditionFailure() }) {
                throw CLIFetchers.agyFailure(status: 1, signalled: false, output: "not logged in secret")
            }
            preconditionFailure()
        } catch FetchError.notAuthenticated(let message) { precondition(!message.contains("secret")) }
        do {
            _ = try await CLIFetchers.runCommand(executableURL: URL(fileURLWithPath: "/bin/sh"),
                arguments: ["-c", "echo partial; head -c 200000 /dev/zero >&2; echo SIGABRT >&2; exit 2"],
                timeoutSeconds: 3, checkAgy: true)
            preconditionFailure()
        } catch FetchError.commandFailed(let reason) { precondition(reason.contains("異常中止")) }
        let fixture = #"{"command":{"data":{"groups":[{"id":"other","buckets":[{"id":"weekly","remaining_fraction":1}]},{"id":"group-gemini","buckets":[{"id":"5h","remaining_fraction":0.98}]}]}}}"#
        let result = try CLIFetchers.parseAgyUsage(fixture, isolated: false)
        precondition(result.geminiGroupSnapshot?.primaryBucket.remainingPercent == 98)
        print("PASS AGY crash, timeout, retry limit, auth, pipe drainage and group selection")
        if CommandLine.arguments.contains("--live-agy") {
            let live = try await CLIFetchers.fetchAntigravityUsage()
            guard let gem = live.geminiGroupSnapshot else { throw FetchError.invalidResponse("Missing Gemini") }
            print("PASS live AGY Gemini:", gem.primaryBucket.clampedRemainingPercent)
        }
    }

    static func main() async throws {
        try await testAgy()
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let vault = TestVault()
        let legacy = root.appendingPathComponent("quota_state_v1.json")
        let archive = root.appendingPathComponent("quota_state_v2.json")
        let marker = UUID().uuidString
        var configs = [String:ProviderConfig]()
        var states = [String:ProviderQuotaState]()
        for platform in AIProvider.allCases {
            var config = ProviderConfig.defaultConfig(for: platform)
            config.isEnabled = platform == .claude
            if platform == .claude { config.customCookieHeader = marker }
            if platform == .grok { config.manualMaxCount = 64; config.planLabel = "test plan" }
            configs[platform.id] = config
            var state = ProviderQuotaState.initial(for: platform, config: config)
            if platform == .grok { state.manualUsedCount = 7; state.manualResetAt = Date().addingTimeInterval(5000) }
            states[platform.id] = state
        }
        let v1 = PersistedAppStorage(configs: configs, states: states, isFloatingWidgetVisible: false,
              isFloatingPinned: true, isFloatingCompact: false, floatingOpacity: 0.8,
              showMenuBarText: false, refreshIntervalMinutes: 30, allowClaudeKeychainLookup: false)
        let original = try JSONEncoder().encode(v1)
        try original.write(to: legacy)
        var quotas: [AccountID: Int] = [:]
        var failing: AccountID?
        var calls: [AccountID] = []
        var slow: AccountID?
        let googleStore = QuotaStore(directory: root.appendingPathComponent("google"), secrets: TestVault()) { key in
            if failing == key { throw FetchError.commandFailed("模擬連線逾時") }
            if slow == key { throw FetchError.notAuthenticated("模擬登入失效") }
            return ProviderFetchSnapshot(provider: .gemini, source: .linkedAGY,
                primaryBucket: QuotaBucket(id: "5h", label: "5h", remainingPercent: 98))
        }
        for key in AccountID.defaults { googleStore.updateConfig(for: key) { $0.isEnabled = key == .gemini } }
        failing = .gemini
        await googleStore.refresh(provider: .gemini)
        precondition(googleStore.state(for: .gemini).quotaUnavailable)
        failing = nil
        await googleStore.refresh(provider: .gemini)
        let good = googleStore.state(for: .gemini)
        failing = .gemini
        await googleStore.refresh(provider: .gemini)
        let cached = googleStore.state(for: .gemini)
        precondition(cached.showCachedQuota && cached.lastUpdatedAt == good.lastUpdatedAt && cached.primaryBucket.remainingPercent == 98)
        if let path = ProcessInfo.processInfo.environment["PREVIEW_DIR"] {
            try await preview(googleStore, directory: URL(fileURLWithPath: path), cached: true)
        }
        failing = nil
        slow = .gemini
        await googleStore.refresh(provider: .gemini)
        precondition(googleStore.state(for: .gemini).loginExpired == true && googleStore.state(for: .gemini).quotaUnavailable)
        slow = nil
        await googleStore.refresh(provider: .gemini)
        precondition(googleStore.state(for: .gemini).lastError == nil && googleStore.state(for: .gemini).loginExpired == nil)
        print("PASS Google: no history, cached timestamp, expired login, recovery")
        let store = QuotaStore(directory: root, secrets: vault) { key in
            calls.append(key)
            if key == failing { throw FetchError.notAuthenticated("offline fixture") }
            if key == slow { try await Task.sleep(nanoseconds: 60_000_000) }
            let value = quotas[key] ?? 42
            if key.provider == .claude {
                let json = ["five_hour": ["utilization": 100 - value, "resetsAt": Int(Date().timeIntervalSince1970) + value * 100],
                            "seven_day": ["utilization": value, "resetsAt": Int(Date().timeIntervalSince1970) + value * 5000]]
                return try CLIFetchers.parseClaudeUsageJSON(data: JSONSerialization.data(withJSONObject: json), source: .webSession)
            }
            return ProviderFetchSnapshot(provider: key.provider, source: key.provider == .gemini ? .linkedAGY : .autoCLI,
                primaryBucket: QuotaBucket(id: "same-id", label: "test", remainingPercent: Double(value)))
        }
        precondition(!store.readOnly && store.storageError == nil && store.accounts == AccountID.defaults)
        for key in AccountID.defaults {
            precondition(store.config(for: key) == configs[key.id] && store.state(for: key) == states[key.id])
        }
        precondition(!store.allowClaudeKeychainLookup && !store.showMenuBarText && !store.isFloatingWidgetVisible)
        precondition(store.refreshIntervalMinutes == 30 && store.floatingOpacity == 0.8 && store.isFloatingPinned)
        let savedData = try Data(contentsOf: archive)
        precondition(!String(decoding: savedData, as: UTF8.self).contains(marker) && vault.data[.claude] == marker)
        // The backup error must not replace the primary failure or expose response contents.
        let reject: ClaudeSync.Attempt = ("Claude Code", { throw FetchError.httpError(401, marker) })
        let anonymous: ClaudeSync.Attempt = ("內建網頁", { throw FetchError.notAuthenticated(marker) })
        do {
            _ = try await ClaudeSync.run([reject, anonymous])
            preconditionFailure("expected both failures")
        } catch let error as ClaudeSyncFailure {
            precondition(error.causes.count == 2 && error.causes[0].contains("401"))
            precondition(error.causes[1].contains("未登入") && !error.localizedDescription.contains(marker))
        }
        let backup: ClaudeSync.Attempt = ("內建網頁", {
            try CLIFetchers.parseClaudeUsageJSON(data: Data(#"{"five_hour":{"utilization":25}}"#.utf8),source:.webSession)
        })
        let recovered = try await ClaudeSync.run([reject,backup])
        precondition(recovered.primaryBucket.remainingPercent == 75 && recovered.statusNote?.contains("401") == true)
        precondition(ClaudeSyncFailure.reason(URLError(.timedOut)) == "連線逾時")
        precondition(ClaudeSyncFailure.reason(FetchError.invalidResponse(marker)) == "無法解析額度回應")
        print("PASS Claude errors by source, fallback recovery, redaction, transport and format")
        typealias Auth = ClaudeSyncFailure.Authorization
        precondition(Auth.classify(Data(#"{"error":{"message":"OAuth token has expired"}}"#.utf8)) == .expired)
        precondition(Auth.classify(Data(#"{"error":{"message":"revoked"}}"#.utf8)) == .revoked)
        precondition(Auth.classify(Data("bad".utf8)) == .rejected)
        let recovery = ClaudeRecovery()
        var requests = 0, boots = 0
        let retried = try await recovery.fetch(allowed:true, initialize:{ boots += 1 }) {
            requests += 1
            if requests == 1 { throw Auth.expired }
            return recovered
        }
        precondition(boots == 1 && requests == 2 && retried.statusNote?.contains("重試成功") == true)
        let blocked = try? await recovery.fetch(allowed:true, initialize:{ boots += 1 }) {throw Auth.expired}
        precondition(blocked == nil && boots == 1)
        requests = 0
        let failed = try? await ClaudeRecovery().fetch(allowed:true, initialize:{boots += 1}) {
            requests += 1
            throw Auth.expired
        }
        precondition(failed == nil && requests == 2 && boots == 2)
        let disabled = try? await ClaudeRecovery().fetch(allowed:false, initialize:{boots += 1}) {throw Auth.expired}
        precondition(disabled == nil && boots == 2)
        for error: Error in [Auth.invalid, Auth.revoked, Auth.rejected, FetchError.httpError(429,"limited"), URLError(.timedOut)] {
            let result = try? await ClaudeRecovery().fetch(allowed:true, initialize:{boots += 1}) {throw error}
            precondition(result == nil && boots == 2)
        }
        print("PASS expired only, max one retry, 10-minute cooldown, opt-out and network/429 handling")
        if CommandLine.arguments.contains("--check-client") {
            var checks = 0
            let ok = try await ClaudeRecovery().fetch(allowed:true) {
                checks += 1
                if checks == 1 { throw Auth.expired }
                return recovered
            }
            precondition(checks == 2 && ok.statusNote?.contains("重試成功") == true)
            print("PASS installed CLI initialization with simulated expiry")
        }
        if let path = ProcessInfo.processInfo.environment["PREVIEW_DIR"] {
            quotas = [.claude: 82, AccountID(.chatgpt): 99, .gemini: 65, .antigravity: 65, .grok: 15]
            for key in AccountID.defaults { store.updateConfig(for: key) { $0.isEnabled = true } }
            await store.refreshAll()
            try await preview(store, directory: URL(fileURLWithPath: path), multiPlatform: true)
            for key in AccountID.defaults where key != .claude { store.updateConfig(for: key) { $0.isEnabled = false } }
            calls.removeAll()
        }
        let work = AccountID.claude
        store.rename(work, to: "工作")
        let dev = store.addAccount(.claude, name: "開發")
        let personal = store.addAccount(.claude, name: "個人")
        quotas = [work:82, dev:15, personal:96]
        await store.refreshAll()
        let keys = [work, dev, personal]
        precondition(calls == keys)
        for key in keys {
            let state = store.state(for: key)
            precondition(state.primaryBucket.remainingPercent == Double(quotas[key]!))
            precondition(state.secondaryBucket?.remainingPercent == Double(100 - quotas[key]!))
        }
        precondition(Set(keys.compactMap { store.state(for: $0).primaryBucket.resetAt }).count == 3)
        precondition(store.menuBarSummaryText == "CL·開發 15%")
        print("PASS Claude x3: 82/15/96, weekly 18/85/4, 3 independent reset timers, lowest account")
        if let path = ProcessInfo.processInfo.environment["PREVIEW_DIR"] {
            try await preview(store, directory: URL(fileURLWithPath: path))
        }
        store.sortByRemaining = true
        precondition(store.group(.claude) == [personal, work, dev])
        store.toggleCollapse(.claude)
        let other = QuotaStore(directory: root, secrets: vault)
        precondition(other.collapsed == [.claude] && other.sortByRemaining && other.accounts == store.accounts)
        precondition(other.alias(dev) == "開發" && other.config(for: .claude).customCookieHeader == marker)
        for key in keys { precondition(other.state(for: key) == store.state(for: key)) }
        let devState = store.state(for: dev)
        failing = dev
        quotas[personal] = 91
        quotas[work] = 73
        await store.refreshAll()
        precondition(store.state(for: dev).lastError != nil && store.state(for: dev).primaryBucket == devState.primaryBucket)
        precondition(store.state(for: work).primaryBucket.remainingPercent == 73 && store.state(for: personal).primaryBucket.remainingPercent == 91)
        precondition(store.lowestAccount == work)
        precondition(store.state(for: dev).lastUpdatedAt == devState.lastUpdatedAt)
        precondition(store.state(for: dev).historicalLabel.contains("舊值"))
        failing = nil
        await store.refresh(provider: dev)
        precondition(store.state(for: dev).lastError == nil)
        store.updateConfig(for: personal) { $0.isEnabled = false }
        store.updateConfig(for: dev) { $0.preferAutoSync = false }
        store.incrementManualUsage(for: dev, delta: 1)
        calls = []
        await store.refreshAll()
        precondition(calls == [work] && store.state(for: dev).source == .manual && store.state(for: dev).secondaryBucket == nil)
        store.removeAccount(dev)
        precondition(!store.accounts.contains(dev) && store.state(for: personal).primaryBucket.remainingPercent == 91)
        let v1After = try Data(contentsOf: legacy)
        precondition(original == v1After)
        print("PASS failed login, manual mode, hidden account, deletion, sort, fold, migration, restart, vault isolation")
        var extras: [AccountID] = []
        for platform in AIProvider.allCases {
            let new = store.addAccount(platform, name: "A")
            let second = store.addAccount(platform, name: "A")
            quotas[new] = 27
            quotas[second] = 58
            extras += [new, second]
            store.updateConfig(for: AccountID(platform)) { $0.isEnabled = true }
        }
        await store.refreshAll()
        precondition(store.sharesGeminiQuota && !store.displayedProviders.contains(.gemini))
        for key in extras {
            precondition(store.displayedProviders.contains(key) && store.state(for: key).primaryBucket.remainingPercent == Double(quotas[key]!))
            precondition(store.config(for: key).customCookieHeader == nil)
        }
        let old = extras[0]
        slow = old
        let pending = Task { await store.refresh(provider: old) }
        while !store.refreshingProviders.contains(old) { await Task.yield() }
        store.removeAccount(old)
        await pending.value
        precondition(store.records[old] == nil)
        print("PASS 5 platforms, additional accounts, repeated names, same-bucket isolation, late response after deletion")
        let corrupt = Data("{".utf8)
        try corrupt.write(to: archive)
        let bad = QuotaStore(directory: root, secrets: vault)
        bad.saveToDisk()
        let still = try Data(contentsOf: archive)
        precondition(bad.readOnly && still == corrupt)
        print("PASS malformed archive left untouched")
        if CommandLine.arguments.contains("--webkit") {
            _ = NSApplication.shared
            let a = WebSessionFetcher.forAccount(dev)
            let b = WebSessionFetcher.forAccount(personal)
            precondition(a !== b && a.dataStore !== b.dataStore && a === WebSessionFetcher.forAccount(dev))
            precondition(a.dataStore !== WKWebsiteDataStore.default())
            if #available(macOS 14, *) {
                precondition(a.dataStore.identifier == dev.profile && b.dataStore.identifier == personal.profile)
            } else { precondition(!a.dataStore.isPersistent && !b.dataStore.isPersistent) }
            WebSessionFetcher.discard(dev)
            WebSessionFetcher.discard(personal)
            try await Task.sleep(nanoseconds: 400_000_000)
            print("PASS WebKit data stores: default, development and personal are distinct")
        }
    }

    static func preview(_ store: QuotaStore, directory: URL, multiPlatform: Bool = false, cached: Bool = false) async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        NSApp.appearance = NSAppearance(named: .darkAqua)
        func capture<V: View>(_ view: V, _ name: String, _ w: CGFloat, _ h: CGFloat) async throws {
            let frame = NSRect(x: 0, y: 0, width: w, height: h)
            let win = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
            win.isReleasedWhenClosed = false
            win.alphaValue = 0
            let host = NSHostingView(rootView: view)
            host.sizingOptions = []
            host.frame = frame
            win.contentView = host
            win.orderFrontRegardless()
            try await Task.sleep(nanoseconds: 400_000_000)
            let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])!.write(to: directory.appendingPathComponent(name + ".png"))
            win.orderOut(nil)
        }
        var height: CGFloat = 300
        let widget = FloatingWidgetView(store: store) { height = $0 }
        if cached {
            try await capture(widget, "cached", 56, 154)
            try await capture(FloatingProviderRow(readOnly: true, store: store, account: .gemini)
                .widgetGlass(opacity: 0.8, radius: 10), "cached-hover", 312, 90)
            return
        }
        if multiPlatform {
            try await capture(widget, "narrow", 48, 360)
            try await capture(widget, "platforms", 56, height)
            let controller = FloatingWidgetController.shared
            controller.show(store: store)
            controller.setVertical(true)
            try await Task.sleep(nanoseconds: 300_000_000)
            let window = NSApp.windows.compactMap { $0 as? FloatingWidgetPanel }.first!
            precondition(window.frame.width == 56)
            controller.preview(.claude, store: store)
            let card = window.childWindows!.first!
            precondition(card.frame.width >= 300 && card.frame.height > 48 && !card.frame.intersects(window.frame))
            controller.preview(.grok, store: store)
            controller.dismissPreview(for: .claude)
            precondition(controller.previewAccount == .grok && window.childWindows?.count == 1)
            controller.dismissPreview(for: .grok)
            precondition(window.childWindows?.isEmpty != false)
            controller.setVertical(false)
            precondition(window.frame.width == 320)
            controller.setVertical(true)
            precondition(window.frame.width == 56)
            controller.hide()
            print("PASS vertical panel, hover preview, switching, dismissal, expansion")
            return
        }
        try await capture(widget, "toolbar", 240, height)
        try await capture(widget, "first", 320, height)
        try await capture(widget, "accounts", 320, height)
        try await capture(widget, "rail", 48, 340)
        precondition(height > 200 && height < 340)
        try await capture(widget, "vertical", 56, height)
        try await capture(FloatingProviderRow(readOnly: true, store: store, account: .claude)
            .frame(width: 312).background(Color(nsColor: .windowBackgroundColor)), "hover", 312, 60)
        try await capture(AccountSettings(store: store).padding().background(Color(nsColor: .windowBackgroundColor)), "settings", 800, 500)
        store.isFloatingCompact = true
        try await capture(widget, "small", 320, 135)
        print("Compact height",height)
        try await capture(widget, "compact", 320, height)
        store.isFloatingCompact = false
    }
}
