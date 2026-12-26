import Foundation
import WebKit

/// Executes authenticated usage queries inside a persistent WKWebView session
/// so SameSite cookies and browser sessions work natively after the user signs in once.
@MainActor
final class WebSessionFetcher: NSObject, WKNavigationDelegate {
    static let shared = WebSessionFetcher(dataStore: .default())
    private static var profiles: [UUID: WebSessionFetcher] = [:]
    let dataStore: WKWebsiteDataStore

    static func forAccount(_ key: AccountID) -> WebSessionFetcher {
        guard let uuid = key.profile else { return shared }
        if let session = profiles[uuid] { return session }
        let store: WKWebsiteDataStore
        if #available(macOS 14, *) { store = WKWebsiteDataStore(forIdentifier: uuid) }
        else { store = .nonPersistent() }
        let session = WebSessionFetcher(dataStore: store)
        profiles[uuid] = session
        return session
    }

    static func discard(_ key: AccountID) {
        guard let uuid = key.profile else { return }
        let session = forAccount(key)
        profiles.removeValue(forKey: uuid)
        session.workerWebViews.removeAll()
        session.interactiveWebViews.removeAll()
        session.dataStore.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {
            if #available(macOS 14, *) {
                WKWebsiteDataStore.remove(forIdentifier: uuid) { _ in }
            }
        }
    }

    private var workerWebViews: [AIProvider: WKWebView] = [:]
    private var interactiveWebViews: [AIProvider: WKWebView] = [:]
    private var navigationContinuations: [ObjectIdentifier: CheckedContinuation<Void, Error>] = [:]

    private init(dataStore: WKWebsiteDataStore) {
        self.dataStore = dataStore
        super.init()
    }

    func registerInteractiveWebView(_ webView: WKWebView, for provider: AIProvider) {
        interactiveWebViews[provider] = webView
    }

    func invalidateWorkerWebView(for provider: AIProvider) {
        workerWebViews.removeValue(forKey: provider)
    }

    private func activeWebView(for provider: AIProvider, expectedHost: String) -> (webView: WKWebView, alreadyLoaded: Bool) {
        if let interactive = interactiveWebViews[provider],
           let host = interactive.url?.host,
           host == expectedHost, interactive.url?.scheme == "https",
           !interactive.isLoading {
            return (interactive, true)
        }
        return (webView(for: provider), false)
    }

    private func webView(for provider: AIProvider) -> WKWebView {
        if let existing = workerWebViews[provider] {
            return existing
        }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = dataStore
        let wv = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), configuration: config)
        wv.navigationDelegate = self
        wv.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
        workerWebViews[provider] = wv
        return wv
    }

    private func ensureOriginLoaded(_ originURL: URL, in webView: WKWebView) async throws {
        if let currentHost = webView.url?.host, currentHost == originURL.host {
            return
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let key = ObjectIdentifier(webView)
            if let old = navigationContinuations.removeValue(forKey: key) {
                old.resume(throwing: FetchError.commandFailed("導覽已取消"))
            }
            navigationContinuations[key] = continuation
            let req = URLRequest(url: originURL, timeoutInterval: 15)
            webView.load(req)

            // Timeout safeguard
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                if let pending = self.navigationContinuations.removeValue(forKey: key) {
                    pending.resume(throwing: FetchError.commandFailed("載入 \(originURL.host ?? "") 逾時"))
                }
            }
        }
    }

    private func evalAsyncJS(_ script: String, arguments: [String: Any] = [:], in webView: WKWebView, host: String) async throws -> String {
        guard let url = webView.url, url.scheme == "https",
              url.host == host else {
            throw FetchError.notAuthenticated("請先完成網頁登入")
        }
        let result = try await webView.callAsyncJavaScript(
            script,
            arguments: arguments,
            in: nil,
            contentWorld: .page
        )
        if let str = result as? String {
            return str
        }
        throw FetchError.invalidResponse("網頁腳本未回傳字串資料")
    }

    // MARK: - Has Existing Cookies Check & Cookie Injection

    func hasSessionCookies(for domainKeyword: String) async -> Bool {
        let cookies = await dataStore.httpCookieStore.allCookies()
        return cookies.contains { $0.domain.localizedCaseInsensitiveContains(domainKeyword) }
    }

    func injectCookieHeader(_ cookieHeader: String, domain: String) async {
        let store = dataStore.httpCookieStore
        let pairs = cookieHeader.split(separator: ";")
        for pair in pairs {
            let trimmed = pair.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let eqIdx = trimmed.firstIndex(of: "=") else { continue }
            let name = String(trimmed[..<eqIdx]).trimmingCharacters(in: .whitespaces)
            let value = String(trimmed[trimmed.index(after: eqIdx)...]).trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, !value.isEmpty else { continue }

            let props: [HTTPCookiePropertyKey: Any] = [
                .domain: domain,
                .path: "/",
                .name: name,
                .value: value,
                .secure: "TRUE"
            ]
            if let cookie = HTTPCookie(properties: props) {
                await store.setCookie(cookie)
            }
        }
    }

    // MARK: - 1. Grok (`POST https://grok.com/rest/rate-limits`)

    func fetchGrokWebUsage(modelName: String) async throws -> ProviderFetchSnapshot {
        guard await hasSessionCookies(for: "grok.com") else {
            throw FetchError.notAuthenticated("尚未串接 Grok 帳號（請點「串接」登入或貼上 Cookie）")
        }

        let target = activeWebView(for: .grok, expectedHost: "grok.com")
        let wv = target.webView
        if !target.alreadyLoaded {
            try await ensureOriginLoaded(URL(string: "https://grok.com/")!, in: wv)
        }

        var candidateModels: [String] = [modelName]
        if !candidateModels.contains("grok-4") { candidateModels.append("grok-4") }
        if !candidateModels.contains("grok-3") { candidateModels.append("grok-3") }

        let js = """
        const resp = await fetch('/rest/rate-limits', {
            method: 'POST',
            credentials: 'include',
            headers: { 'Content-Type': 'application/json', 'Accept': 'application/json' },
            body: JSON.stringify({ requestKind: 'DEFAULT', modelName: model })
        });
        if (!resp.ok) {
            return JSON.stringify({ errorStatus: resp.status });
        }
        const data = await resp.json();
        return JSON.stringify(data);
        """

        var lastError: Error?
        for model in candidateModels {
            do {
                let rawJSON = try await evalAsyncJS(js, arguments: ["model": model], in: wv, host: "grok.com")
                guard let data = rawJSON.data(using: .utf8),
                      let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    throw FetchError.invalidResponse("無法解析 Grok rate-limits 回應")
                }
                if let errCode = dict["errorStatus"] as? Int {
                    throw FetchError.httpError(errCode, "Grok Session 已過期或尚未登入 (HTTP \(errCode))")
                }
                return try CLIFetchers.parseGrokRateLimitsJSON(data: data, modelName: model)
            } catch {
                lastError = error
            }
        }
        throw lastError ?? FetchError.invalidResponse("Grok 額度查詢失敗")
    }

    // MARK: - 2. Claude Web (`claude.ai/api/organizations/{id}/usage`)

    func fetchClaudeWebUsage() async throws -> ProviderFetchSnapshot {
        guard await hasSessionCookies(for: "claude.ai") else {
            throw FetchError.notAuthenticated("尚未在內建同步視窗登入 claude.ai")
        }

        let target = activeWebView(for: .claude, expectedHost: "claude.ai")
        let wv = target.webView
        if !target.alreadyLoaded {
            try await ensureOriginLoaded(URL(string: "https://claude.ai/")!, in: wv)
        }

        let js = """
        const orgResp = await fetch('/api/organizations', {
            credentials: 'include',
            headers: { 'Accept': 'application/json' }
        });
        if (!orgResp.ok) {
            return JSON.stringify({ errorStatus: orgResp.status });
        }
        const orgs = await orgResp.json();
        const orgId = Array.isArray(orgs) && orgs.length > 0 ? orgs[0].uuid : null;
        if (!orgId) {
            return JSON.stringify({ errorMessage: '找不到 Claude organization UUID' });
        }
        const usageResp = await fetch(`/api/organizations/${orgId}/usage`, {
            credentials: 'include',
            headers: { 'Accept': 'application/json' }
        });
        if (!usageResp.ok) {
            return JSON.stringify({ errorStatus: usageResp.status });
        }
        const usage = await usageResp.json();
        return JSON.stringify(usage);
        """

        let rawJSON = try await evalAsyncJS(js, in: wv, host: "claude.ai")
        guard let data = rawJSON.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw FetchError.invalidResponse("無法解析 Claude 網頁版回應")
        }
        if let code = dict["errorStatus"] as? Int {
            throw FetchError.httpError(code, "Claude 網頁 Session 已過期，請重新登入")
        }
        if let msg = dict["errorMessage"] as? String {
            throw FetchError.notAuthenticated(msg)
        }

        return try CLIFetchers.parseClaudeUsageJSON(data: data, source: .webSession)
    }

    // MARK: - 3. ChatGPT Web (`chatgpt.com/api/auth/session` -> `/backend-api/wham/usage`)

    func fetchChatGPTWebUsage() async throws -> ProviderFetchSnapshot {
        guard await hasSessionCookies(for: "chatgpt.com") else {
            throw FetchError.notAuthenticated("尚未在內建同步視窗登入 chatgpt.com")
        }

        let target = activeWebView(for: .chatgpt, expectedHost: "chatgpt.com")
        let wv = target.webView
        if !target.alreadyLoaded {
            try await ensureOriginLoaded(URL(string: "https://chatgpt.com/")!, in: wv)
        }

        let js = """
        const sessResp = await fetch('/api/auth/session', {
            credentials: 'include',
            headers: { 'Accept': 'application/json' }
        });
        if (!sessResp.ok) {
            return JSON.stringify({ errorStatus: sessResp.status });
        }
        const sess = await sessResp.json();
        const token = sess && sess.accessToken;
        if (!token) {
            return JSON.stringify({ errorMessage: '尚未登入 ChatGPT 網頁版' });
        }
        const usageResp = await fetch('/backend-api/wham/usage', {
            credentials: 'include',
            headers: {
                'Authorization': 'Bearer ' + token,
                'Accept': 'application/json'
            }
        });
        if (!usageResp.ok) {
            return JSON.stringify({ errorStatus: usageResp.status });
        }
        const usage = await usageResp.json();
        return JSON.stringify(usage);
        """

        let rawJSON = try await evalAsyncJS(js, in: wv, host: "chatgpt.com")
        guard let data = rawJSON.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw FetchError.invalidResponse("無法解析 ChatGPT 網頁版回應")
        }
        if let code = dict["errorStatus"] as? Int {
            throw FetchError.httpError(code, "ChatGPT 網頁查詢失敗 (HTTP \(code))")
        }
        if let msg = dict["errorMessage"] as? String {
            throw FetchError.notAuthenticated(msg)
        }

        return try CLIFetchers.parseChatGPTWhamUsageJSON(data: data, source: .webSession)
    }

    // MARK: - WKNavigationDelegate

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in
            let key = ObjectIdentifier(webView)
            if let cont = self.navigationContinuations.removeValue(forKey: key) {
                cont.resume(returning: ())
            }
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in
            let key = ObjectIdentifier(webView)
            if let cont = self.navigationContinuations.removeValue(forKey: key) {
                cont.resume(throwing: error)
            }
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in
            let key = ObjectIdentifier(webView)
            if let cont = self.navigationContinuations.removeValue(forKey: key) {
                cont.resume(throwing: error)
            }
        }
    }
}
