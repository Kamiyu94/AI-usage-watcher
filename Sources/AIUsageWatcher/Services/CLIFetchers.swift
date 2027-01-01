import Foundation

enum FetchError: LocalizedError {
    case binaryNotFound(String)
    case credentialNotFound(String)
    case commandFailed(String)
    case invalidResponse(String)
    case httpError(Int, String)
    case notAuthenticated(String)

    var errorDescription: String? {
        switch self {
        case .binaryNotFound(let msg): return msg
        case .credentialNotFound(let msg): return msg
        case .commandFailed(let msg): return msg
        case .invalidResponse(let msg): return msg
        case .httpError(let code, let msg): return "HTTP \(code): \(msg)"
        case .notAuthenticated(let msg): return msg
        }
    }
}

struct AntigravityCombinedResult {
    var antigravitySnapshot: ProviderFetchSnapshot
    var geminiGroupSnapshot: ProviderFetchSnapshot?
}

enum CLIFetchers {

    // MARK: - Subprocess Helper

    private final class PipeReader: @unchecked Sendable {
        private let group = DispatchGroup()
        private var data = Data()

        func start(_ handle: FileHandle) {
            group.enter()
            DispatchQueue.global(qos: .utility).async {
                self.data = handle.readDataToEndOfFile()
                self.group.leave()
            }
        }

        func result() -> Data {
            group.wait()
            return data
        }
    }

    static func runCommand(
        executableURL: URL,
        arguments: [String],
        timeoutSeconds: TimeInterval = 8.0, profileHome: URL? = nil, checkAgy: Bool = false
    ) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = executableURL
                process.arguments = arguments

                let home = FileManager.default.homeDirectoryForCurrentUser.path
                var env = ProcessInfo.processInfo.environment
                let extraPaths = [
                    "/opt/homebrew/bin",
                    "/usr/local/bin",
                    "\(home)/.local/bin",
                    "\(home)/.antigravity/bin",
                    "\(home)/.gemini/antigravity/bin",
                    "/usr/bin",
                    "/bin",
                    "/usr/sbin",
                    "/sbin"
                ]
                let existingPath = env["PATH"] ?? ""
                env["PATH"] = (extraPaths + [existingPath]).filter { !$0.isEmpty }.joined(separator: ":")
                if let profileHome {
                    // An added Google account never inherits ambient API keys or the default CLI home.
                    env = ["PATH": env["PATH"]!, "HOME": profileHome.path,
                           "AGY_CLI_HOME": profileHome.appendingPathComponent(".gemini/antigravity-cli").path,
                           "LANG": "en_US.UTF-8"]
                    process.currentDirectoryURL = profileHome
                    process.standardInput = FileHandle.nullDevice
                }
                process.environment = env

                let stdoutPipe = Pipe()
                let stderrPipe = Pipe()
                process.standardOutput = stdoutPipe
                let captureError = profileHome == nil || checkAgy
                process.standardError = captureError ? stderrPipe : FileHandle.nullDevice

                let lock = NSLock()
                var didResume = false
                func resumeOnce(_ result: Result<String, Error>) {
                    lock.lock()
                    defer { lock.unlock() }
                    guard !didResume else { return }
                    didResume = true
                    continuation.resume(with: result)
                }

                do {
                    try process.run()
                } catch {
                    resumeOnce(.failure(error))
                    return
                }

                let timeoutWorkItem = DispatchWorkItem {
                    if process.isRunning {
                        process.terminate()
                    }
                    resumeOnce(.failure(FetchError.commandFailed("執行逾時 (\(Int(timeoutSeconds))s)")))
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeoutSeconds, execute: timeoutWorkItem)

                // A crash dump can fill stderr while the caller is waiting for stdout to close.
                let errors = PipeReader()
                if captureError { errors.start(stderrPipe.fileHandleForReading) }
                let outData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                let errData = errors.result()
                process.waitUntilExit()
                timeoutWorkItem.cancel()
                let outStr = String(decoding: outData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                let errStr = String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                if checkAgy && process.terminationStatus != 0 {
                    resumeOnce(.failure(agyFailure(status: process.terminationStatus,
                        signalled: process.terminationReason == .uncaughtSignal, output: errStr + " " + outStr)))
                } else if process.terminationStatus == 0 || (profileHome == nil && !outStr.isEmpty) {
                    resumeOnce(.success(outStr))
                } else {
                    resumeOnce(.failure(FetchError.commandFailed(errStr.isEmpty ? "Exit code \(process.terminationStatus)" : errStr)))
                }
            }
        }
    }

    // MARK: - 1. Antigravity (`agy usage --json`)

    static func findAgyExecutable() -> URL? {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        let candidates = [
            "/opt/homebrew/bin/agy",
            "/usr/local/bin/agy",
            "\(home)/.local/bin/agy",
            "\(home)/.antigravity/bin/agy",
            "\(home)/.gemini/antigravity/bin/agy",
            "/Applications/Antigravity.app/Contents/Resources/app/bin/agy",
            "/Applications/Google Antigravity.app/Contents/Resources/app/bin/agy",
            "/Applications/Antigravity.app/Contents/MacOS/agy"
        ]
        for path in candidates where fm.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return nil
    }

    static func loginGoogleProfile(_ home: URL) async throws {
        guard let exe = findAgyExecutable() else { throw FetchError.binaryNotFound("請先安裝 agy") }
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        _ = try await runCommand(executableURL: exe, arguments: ["login"], timeoutSeconds: 180, profileHome: home)
    }

    static func agyFailure(status: Int32, signalled: Bool, output: String) -> FetchError {
        let text = output.lowercased()
        if signalled || text.contains("sigabrt") || text.contains("panic:") {
            return .commandFailed("Antigravity CLI 異常中止（代碼 \(status)）")
        }
        if ["not logged in", "please run agy login", "unauthenticated", "invalid_grant",
            "login required", "not signed in"].contains(where: text.contains) {
            return .notAuthenticated("Antigravity 尚未登入或授權已過期，請重新登入")
        }
        if text.contains("deadline exceeded") || text.contains("timed out") {
            return .commandFailed("Antigravity 連線逾時")
        }
        return .commandFailed("Antigravity CLI 執行失敗（代碼 \(status)）")
    }

    static func retryAgy<T>(
        sleep: (UInt64) async throws -> Void = { try await Task.sleep(nanoseconds: $0) },
        request: () async throws -> T
    ) async throws -> T {
        let delays: [UInt64] = [3, 10]
        var attempt = 0
        while true {
            try Task.checkCancellation()
            do { return try await request() }
            catch FetchError.commandFailed(let reason) {
                guard attempt < delays.count else {
                    throw FetchError.commandFailed(reason + "（已重試 2 次）")
                }
                try await sleep(delays[attempt] * 1_000_000_000)
                attempt += 1
            }
        }
    }

    static func fetchAntigravityUsage(profileHome: URL? = nil) async throws -> AntigravityCombinedResult {
        guard let exe = findAgyExecutable() else {
            throw FetchError.binaryNotFound("找不到 Antigravity CLI（agy）")
        }
        if let profileHome, !FileManager.default.fileExists(atPath: profileHome.path) {
            throw FetchError.notAuthenticated("請使用此帳號的 Google 登入")
        }
        return try await retryAgy {
            if profileHome != nil {
                _ = try await runCommand(executableURL: exe, arguments: ["login", "--status"],
                    timeoutSeconds: 20, profileHome: profileHome, checkAgy: true)
            }
            let output = try await runCommand(executableURL: exe, arguments: ["usage", "--json"],
                timeoutSeconds: 20, profileHome: profileHome, checkAgy: true)
            return try parseAgyUsage(output, isolated: profileHome != nil)
        }
    }

    static func parseAgyUsage(_ rawOutput: String, isolated: Bool) throws -> AntigravityCombinedResult {
        guard let jsonStart = rawOutput.firstIndex(of: "{"),
              let jsonEnd = rawOutput.lastIndex(of: "}") else {
            throw FetchError.invalidResponse("agy usage --json 未回傳有效 JSON")
        }
        let jsonSlice = String(rawOutput[jsonStart...jsonEnd])
        guard let data = jsonSlice.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw FetchError.invalidResponse("無法解析 agy usage JSON")
        }

        if root["error"] != nil && !(root["error"] is NSNull) ||
            ["error", "failed", "failure"].contains((root["status"] as? String)?.lowercased() ?? "") {
            throw agyFailure(status: 0, signalled: false, output: rawOutput)
        }

        // Navigate command.data.groups or data.groups or groups
        let groups: [[String: Any]]
        if let cmd = root["command"] as? [String: Any],
           let cmdData = cmd["data"] as? [String: Any],
           let g = cmdData["groups"] as? [[String: Any]] {
            groups = g
        } else if let cmdData = root["data"] as? [String: Any],
                  let g = cmdData["groups"] as? [[String: Any]] {
            groups = g
        } else if let g = root["groups"] as? [[String: Any]] {
            groups = g
        } else {
            if isolated { throw FetchError.invalidResponse("此帳號未回傳額度群組") }
            // Workspace Team / PAYG accounts sometimes return informational summary text
            let summary = (root["summary"] as? String)
                ?? ((root["command"] as? [String: Any])?["message"] as? String)
                ?? "已連線 Antigravity (共享或 PAYG 額度)"
            let snap = ProviderFetchSnapshot(
                provider: .antigravity,
                source: .autoCLI,
                detectedPlanLabel: "Workspace / PAYG",
                primaryBucket: QuotaBucket(id: "agy-shared", label: "共享額度池", remainingPercent: 100.0, remainingCount: nil, maxCount: nil, resetAt: nil),
                secondaryBucket: nil,
                extraBuckets: [],
                statusNote: summary
            )
            return AntigravityCombinedResult(antigravitySnapshot: snap, geminiGroupSnapshot: nil)
        }

        var parsedGroupBuckets: [(groupId: String, groupName: String, shortBucket: QuotaBucket?, longBucket: QuotaBucket?)] = []

        for group in groups {
            let groupId = (group["id"] as? String) ?? "group"
            let groupName = (group["description"] as? String)
                ?? (group["displayName"] as? String)
                ?? groupId
            let rawBuckets = (group["buckets"] as? [[String: Any]]) ?? []

            var shortB: QuotaBucket?
            var longB: QuotaBucket?

            for b in rawBuckets {
                let bId = (b["id"] as? String) ?? (b["bucketId"] as? String) ?? (b["window"] as? String) ?? "bucket"
                let limitType = (b["limit_type"] as? String) ?? ""
                let resetStr = (b["reset_time"] as? String) ?? (b["resetTime"] as? String)
                let resetDate = QuotaFormatters.parseISO8601(resetStr)

                let fraction: Double
                if let f = b["remaining_fraction"] as? Double {
                    fraction = f
                } else if let f = b["remainingFraction"] as? Double {
                    fraction = f
                } else if let fNum = b["remaining_fraction"] as? NSNumber {
                    fraction = fNum.doubleValue
                } else if let fNum = b["remainingFraction"] as? NSNumber {
                    fraction = fNum.doubleValue
                } else {
                    // Proto3 omits 0.0 when exhausted; if resetDate is active in the future, treat omitted as 0.0
                    fraction = (resetDate != nil) ? 0.0 : 1.0
                }

                let remCount = b["remaining_count"] as? Int
                let isShort = bId.localizedCaseInsensitiveContains("5")
                    || bId.localizedCaseInsensitiveContains("hour")
                    || limitType == "SHORT_TERM"
                let label = isShort ? "5h 額度" : "週額度"

                let bucket = QuotaBucket(
                    id: "\(groupId)-\(bId)",
                    label: label,
                    remainingPercent: fraction * 100.0,
                    remainingCount: remCount,
                    maxCount: nil,
                    resetAt: resetDate
                )

                if isShort {
                    shortB = bucket
                } else {
                    longB = bucket
                }
            }

            parsedGroupBuckets.append((groupId, groupName, shortB, longB))
        }

        guard let first = parsedGroupBuckets.first else {
            throw FetchError.invalidResponse("agy usage 未包含額度群組資料")
        }

        if isolated && first.shortBucket == nil && first.longBucket == nil {
            throw FetchError.invalidResponse("此帳號未回傳可用的額度")
        }
        let primary = first.shortBucket ?? first.longBucket ?? QuotaBucket(
            id: "agy-primary",
            label: "目前額度",
            remainingPercent: 100,
            remainingCount: nil,
            maxCount: nil,
            resetAt: nil
        )
        let secondary = (first.shortBucket != nil) ? first.longBucket : nil

        var extras: [QuotaBucket] = []
        var notes: [String] = []
        for item in parsedGroupBuckets.dropFirst() {
            if let b = item.shortBucket ?? item.longBucket {
                var extra = b
                extra.label = "\(item.groupName) (\(b.label))"
                extras.append(extra)
                notes.append("\(item.groupName): \(Int(round(b.clampedRemainingPercent)))%")
            }
        }

        let agySnapshot = ProviderFetchSnapshot(
            provider: .antigravity,
            source: .autoCLI,
            detectedPlanLabel: first.groupName,
            primaryBucket: primary,
            secondaryBucket: secondary,
            extraBuckets: extras,
            statusNote: notes.isEmpty ? "透過 agy usage --json 即時同步" : notes.joined(separator: " · ")
        )

        // Check if there's a Gemini model group we can mirror for Gemini if needed
        var geminiSnap: ProviderFetchSnapshot?
        if let gemGroup = parsedGroupBuckets.first(where: {
            $0.groupId.localizedCaseInsensitiveContains("gemini") || $0.groupName.localizedCaseInsensitiveContains("gemini")
        }) {
            if let gp = gemGroup.shortBucket ?? gemGroup.longBucket {
                geminiSnap = ProviderFetchSnapshot(
                    provider: .gemini,
                    source: .linkedAGY,
                    detectedPlanLabel: "Google AI (AGY)",
                    primaryBucket: gp,
                    secondaryBucket: (gemGroup.shortBucket != nil) ? gemGroup.longBucket : nil,
                    extraBuckets: [],
                    statusNote: "連動 Antigravity Gemini 額度池"
                )
            }
        }

        return AntigravityCombinedResult(antigravitySnapshot: agySnapshot, geminiGroupSnapshot: geminiSnap)
    }

    // MARK: - 2. Claude (`~/.claude/.credentials.json` or Keychain -> OAuth Usage API)

    static func fetchClaudeOAuthUsage(allowKeychain: Bool) async throws -> ProviderFetchSnapshot {
        guard let token = try await readClaudeAccessToken(allowKeychain: allowKeychain) else {
            throw FetchError.credentialNotFound("未偵測到本機 Claude Code 憑證")
        }

        var request = URLRequest(url: URL(string: "https://api.anthropic.com/api/oauth/usage")!)
        request.httpMethod = "GET"
        request.timeoutInterval = 10
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("claude-code/1.0", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            if http.statusCode == 401 { throw ClaudeSyncFailure.Authorization.classify(data) }
            throw FetchError.httpError(http.statusCode, "Claude OAuth 查詢失敗")
        }

        return try parseClaudeUsageJSON(data: data, source: .autoCLI)
    }

    static func parseClaudeUsageJSON(data: Data, source: QuotaSyncSource) throws -> ProviderFetchSnapshot {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw FetchError.invalidResponse("Claude 回傳格式無法解析")
        }

        func parseWindow(_ dictOpt: [String: Any]?, key: String, label: String) -> QuotaBucket? {
            guard let dict = dictOpt else { return nil }
            let util: Double
            if let u = dict["utilization"] as? Double {
                util = u
            } else if let uNum = dict["utilization"] as? NSNumber {
                util = uNum.doubleValue
            } else if let p = dict["percent"] as? Double {
                util = p
            } else if let pNum = dict["percent"] as? NSNumber {
                util = pNum.doubleValue
            } else {
                return nil
            }
            // Note: unifiedWindows uses 0..1 fraction, while /api/oauth/usage & /usage use 0..100
            let usedPct = (util > 0.0 && util < 1.0 && dict["resetsAt"] != nil) ? (util * 100.0) : util
            let remPct = max(0.0, min(100.0, 100.0 - usedPct))
            var resetAt = QuotaFormatters.parseISO8601(dict["resets_at"] as? String)
            if resetAt == nil, let ts = dict["resetsAt"] as? TimeInterval {
                resetAt = Date(timeIntervalSince1970: ts)
            }
            return QuotaBucket(
                id: "claude-\(key)",
                label: label,
                remainingPercent: remPct,
                remainingCount: nil,
                maxCount: nil,
                resetAt: resetAt
            )
        }

        var fiveHour = parseWindow(json["five_hour"] as? [String: Any], key: "five_hour", label: "5h 視窗")
        var sevenDay = parseWindow(json["seven_day"] as? [String: Any], key: "seven_day", label: "7d 週額度")
        let sonnet = parseWindow(json["seven_day_sonnet"] as? [String: Any], key: "seven_day_sonnet", label: "Sonnet 週額度")
        let opus = parseWindow(json["seven_day_opus"] as? [String: Any], key: "seven_day_opus", label: "Opus 週額度")

        // Fallback: parse `limits` array if present on claude.ai web response
        if fiveHour == nil && sevenDay == nil, let limits = json["limits"] as? [[String: Any]] {
            for item in limits {
                let kind = (item["kind"] as? String) ?? (item["group"] as? String) ?? ""
                if kind.localizedCaseInsensitiveContains("session") || kind.localizedCaseInsensitiveContains("five") {
                    fiveHour = parseWindow(item, key: "session", label: "5h 視窗")
                } else if kind.localizedCaseInsensitiveContains("week") {
                    sevenDay = parseWindow(item, key: "weekly", label: "7d 週額度")
                }
            }
        }

        guard let primary = fiveHour ?? sevenDay else {
            throw FetchError.invalidResponse("Claude Usage JSON 未包含 five_hour / seven_day 欄位")
        }

        let secondary = (fiveHour != nil) ? sevenDay : nil
        let extras = [sonnet, opus].compactMap { $0 }

        return ProviderFetchSnapshot(
            provider: .claude,
            source: source,
            detectedPlanLabel: nil,
            primaryBucket: primary,
            secondaryBucket: secondary,
            extraBuckets: extras,
            statusNote: source == .autoCLI ? "透過 Claude Code OAuth 同步" : "透過 Claude 網頁 Session 同步"
        )
    }

    // MARK: - Cookie / cURL Smart Extractor & Direct HTTP Fetchers

    static func normalizeCookieHeader(from rawInput: String, for provider: AIProvider) -> String {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        // 1. If user pasted a `Copy as cURL` command from Chrome / Safari DevTools:
        //    Look for `-b '...'` / `--cookie '...'` or `-H 'cookie: ...'` / `-H "Cookie: ..."`
        if trimmed.hasPrefix("curl ") || trimmed.contains(" -H ") || trimmed.contains(" -b ") {
            let patterns = [
                #"(?i)-H\s+['"]cookie:\s*([^'"]+)['"]"#,
                #"--cookie\s+['"]([^'"]+)['"]"#,
                #"\s-b\s+['"]([^'"]+)['"]"#
            ]
            for pattern in patterns {
                if let regex = try? NSRegularExpression(pattern: pattern),
                   let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
                   match.numberOfRanges > 1,
                   let range = Range(match.range(at: 1), in: trimmed) {
                    return String(trimmed[range]).trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        }

        // 2. Strip leading "Cookie:" if pasted from DevTools header line
        if trimmed.lowercased().hasPrefix("cookie:") {
            return String(trimmed.dropFirst("cookie:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // 3. If user pasted only the raw token value without `key=`
        if !trimmed.contains("=") {
            switch provider {
            case .claude:
                return "sessionKey=\(trimmed)"
            case .grok:
                return "sso=\(trimmed); sso-rw=\(trimmed)"
            default:
                return trimmed
            }
        }

        return trimmed
    }

    static func parseGrokRateLimitsJSON(data: Data, modelName: String) throws -> ProviderFetchSnapshot {
        guard let defDict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw FetchError.invalidResponse("無法解析 Grok rate-limits JSON")
        }

        func makeBucket(from dict: [String: Any], id: String, label: String) -> QuotaBucket? {
            let remQueries = (dict["remainingQueries"] as? Int)
                ?? (dict["remainingQueries"] as? NSNumber)?.intValue
                ?? (dict["remaining"] as? Int)
                ?? (dict["remaining"] as? NSNumber)?.intValue
                ?? (dict["remainingTokens"] as? Int)
            let totalQueries = (dict["totalQueries"] as? Int)
                ?? (dict["totalQueries"] as? NSNumber)?.intValue
                ?? (dict["total"] as? Int)
                ?? (dict["total"] as? NSNumber)?.intValue
                ?? (dict["maxQueries"] as? Int)
                ?? (dict["totalTokens"] as? Int)
            let waitSec = (dict["waitTimeSeconds"] as? Int)
                ?? (dict["waitTimeSeconds"] as? NSNumber)?.intValue
                ?? 0
            let windowSec = (dict["windowSizeSeconds"] as? Int)
                ?? (dict["windowSizeSeconds"] as? NSNumber)?.intValue
                ?? (dict["windowSeconds"] as? Int)

            guard let rem = remQueries else { return nil }
            let pct: Double
            if let total = totalQueries, total > 0 {
                pct = Double(rem) / Double(total) * 100.0
            } else {
                pct = rem > 0 ? 100.0 : 0.0
            }

            var resetAt: Date? = nil
            if waitSec > 0 {
                resetAt = Date().addingTimeInterval(TimeInterval(waitSec))
            } else if let win = windowSec, let total = totalQueries, rem < total {
                resetAt = Date().addingTimeInterval(TimeInterval(win))
            }

            return QuotaBucket(
                id: id,
                label: label,
                remainingPercent: pct,
                remainingCount: rem,
                maxCount: totalQueries,
                resetAt: resetAt
            )
        }

        let highBucket = ((defDict["highEffortRateLimits"] as? [String: Any]) ?? (defDict["EXPERT"] as? [String: Any])).flatMap {
            makeBucket(from: $0, id: "grok-high", label: "\(modelName) 進階/思考")
        }
        let lowBucket = ((defDict["lowEffortRateLimits"] as? [String: Any]) ?? (defDict["FAST"] as? [String: Any]) ?? (defDict["DEFAULT"] as? [String: Any])).flatMap {
            makeBucket(from: $0, id: "grok-low", label: "一般快速對話")
        }
        let rootBucket = makeBucket(from: defDict, id: "grok-root", label: "\(modelName) 額度")

        let primary: QuotaBucket
        let secondary: QuotaBucket?

        if let low = lowBucket, let high = highBucket {
            primary = high
            secondary = low
        } else if let r = rootBucket {
            primary = r
            secondary = highBucket ?? lowBucket
        } else if let h = highBucket ?? lowBucket {
            primary = h
            secondary = nil
        } else {
            let keys = Array(defDict.keys).sorted().joined(separator: ",")
            throw FetchError.invalidResponse("Grok 未回傳有效額度欄位 (keys: \(keys))")
        }

        return ProviderFetchSnapshot(
            provider: .grok,
            source: .webSession,
            detectedPlanLabel: nil,
            primaryBucket: primary,
            secondaryBucket: secondary,
            extraBuckets: [],
            statusNote: "透過 grok.com/rest/rate-limits 即時同步"
        )
    }

    static func fetchGrokDirectHTTP(cookieHeader: String, modelName: String) async throws -> ProviderFetchSnapshot {
        let modelsToTry = modelName == "grok-4" ? ["grok-4", "grok-3"] : [modelName, "grok-4"]
        var lastErr: Error?

        for model in modelsToTry {
            var req = URLRequest(url: URL(string: "https://grok.com/rest/rate-limits")!)
            req.httpMethod = "POST"
            req.timeoutInterval = 10
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            req.setValue("https://grok.com", forHTTPHeaderField: "Origin")
            req.setValue("https://grok.com/", forHTTPHeaderField: "Referer")
            req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15", forHTTPHeaderField: "User-Agent")
            req.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
            let body: [String: Any] = ["requestKind": "DEFAULT", "modelName": model]
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)

            do {
                let (data, resp) = try await URLSession.shared.data(for: req)
                if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    throw FetchError.httpError(http.statusCode, "Grok Cookie 驗證失敗或受 Cloudflare 保護，將切換 WebKit 同步")
                }
                return try parseGrokRateLimitsJSON(data: data, modelName: model)
            } catch {
                lastErr = error
            }
        }
        throw lastErr ?? FetchError.invalidResponse("Grok 查詢失敗")
    }

    static func fetchClaudeDirectHTTP(cookieHeader: String) async throws -> ProviderFetchSnapshot {
        let ua = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
        var orgReq = URLRequest(url: URL(string: "https://claude.ai/api/organizations")!)
        orgReq.httpMethod = "GET"
        orgReq.timeoutInterval = 10
        orgReq.setValue("application/json", forHTTPHeaderField: "Accept")
        orgReq.setValue("https://claude.ai/settings/usage", forHTTPHeaderField: "Referer")
        orgReq.setValue(ua, forHTTPHeaderField: "User-Agent")
        orgReq.setValue(cookieHeader, forHTTPHeaderField: "Cookie")

        let (orgData, orgResp) = try await URLSession.shared.data(for: orgReq)
        if let http = orgResp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw FetchError.httpError(http.statusCode, "Claude Cookie 查詢受阻 (HTTP \(http.statusCode))")
        }
        guard let orgs = try? JSONSerialization.jsonObject(with: orgData) as? [[String: Any]],
              let orgUUID = orgs.first?["uuid"] as? String else {
            throw FetchError.invalidResponse("找不到 Claude Organization UUID")
        }

        var usageReq = URLRequest(url: URL(string: "https://claude.ai/api/organizations/\(orgUUID)/usage")!)
        usageReq.httpMethod = "GET"
        usageReq.timeoutInterval = 10
        usageReq.setValue("application/json", forHTTPHeaderField: "Accept")
        usageReq.setValue("https://claude.ai/settings/usage", forHTTPHeaderField: "Referer")
        usageReq.setValue(ua, forHTTPHeaderField: "User-Agent")
        usageReq.setValue(cookieHeader, forHTTPHeaderField: "Cookie")

        let (usageData, usageResp) = try await URLSession.shared.data(for: usageReq)
        if let http = usageResp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw FetchError.httpError(http.statusCode, "Claude Usage 查詢失敗 (HTTP \(http.statusCode))")
        }

        return try parseClaudeUsageJSON(data: usageData, source: .webSession)
    }

    private static func readClaudeAccessToken(allowKeychain: Bool) async throws -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let credFile = home.appendingPathComponent(".claude/.credentials.json")
        if let data = try? Data(contentsOf: credFile),
           let token = extractClaudeToken(from: data) {
            return token
        }

        guard allowKeychain else { return nil }
        let secURL = URL(fileURLWithPath: "/usr/bin/security")
        if let raw = try? await runCommand(
            executableURL: secURL,
            arguments: ["find-generic-password", "-s", "Claude Code-credentials", "-w"],
            timeoutSeconds: 5.0
        ), let data = raw.data(using: .utf8),
           let token = extractClaudeToken(from: data) {
            return token
        }
        return nil
    }

    private static func extractClaudeToken(from data: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        if let oauth = root["claudeAiOauth"] as? [String: Any],
           let token = oauth["accessToken"] as? String, !token.isEmpty {
            return token
        }
        if let token = root["accessToken"] as? String, !token.isEmpty {
            return token
        }
        return nil
    }

    // MARK: - 3. ChatGPT / Codex (`~/.codex/auth.json` -> `wham/usage`)

    static func fetchChatGPTCodexUsage() async throws -> ProviderFetchSnapshot {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let authFile = home.appendingPathComponent(".codex/auth.json")
        guard let fileData = try? Data(contentsOf: authFile),
              let authJSON = try? JSONSerialization.jsonObject(with: fileData) as? [String: Any] else {
            throw FetchError.credentialNotFound("未偵測到 ~/.codex/auth.json")
        }

        let tokensDict = (authJSON["tokens"] as? [String: Any]) ?? authJSON
        guard let accessToken = tokensDict["access_token"] as? String, !accessToken.isEmpty else {
            throw FetchError.credentialNotFound("~/.codex/auth.json 缺少 access_token")
        }
        let accountId = tokensDict["account_id"] as? String

        var request = URLRequest(url: URL(string: "https://chatgpt.com/backend-api/wham/usage")!)
        request.httpMethod = "GET"
        request.timeoutInterval = 10
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let accountId = accountId, !accountId.isEmpty {
            request.setValue(accountId, forHTTPHeaderField: "ChatGPT-Account-Id")
        }

        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw FetchError.httpError(http.statusCode, "ChatGPT wham/usage 查詢失敗")
        }

        return try parseChatGPTWhamUsageJSON(data: data, source: .autoCLI)
    }

    static func parseChatGPTWhamUsageJSON(data: Data, source: QuotaSyncSource) throws -> ProviderFetchSnapshot {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw FetchError.invalidResponse("ChatGPT usage JSON 無法解析")
        }

        let planType = (json["plan_type"] as? String)?.uppercased()
        guard let rateLimit = json["rate_limit"] as? [String: Any] else {
            throw FetchError.invalidResponse("ChatGPT 回應缺少 rate_limit 欄位")
        }

        func decodeWindow(_ dict: [String: Any]?, fallbackId: String) -> (seconds: Int, bucket: QuotaBucket)? {
            guard let dict = dict else { return nil }
            let used: Double
            if let u = dict["used_percent"] as? Double {
                used = u
            } else if let uNum = dict["used_percent"] as? NSNumber {
                used = uNum.doubleValue
            } else {
                return nil
            }
            let winSec = (dict["limit_window_seconds"] as? Int) ?? 18000
            let resetDate: Date?
            if let resetAt = dict["reset_at"] as? TimeInterval {
                resetDate = Date(timeIntervalSince1970: resetAt)
            } else if let resetAtInt = dict["reset_at"] as? Int {
                resetDate = Date(timeIntervalSince1970: TimeInterval(resetAtInt))
            } else if let afterSec = dict["reset_after_seconds"] as? Int {
                resetDate = Date().addingTimeInterval(TimeInterval(afterSec))
            } else {
                resetDate = nil
            }

            let label: String
            if winSec <= 21600 {
                let hrs = max(1, Int(round(Double(winSec) / 3600.0)))
                label = "\(hrs)h 視窗"
            } else if winSec <= 86400 {
                label = "每日額度"
            } else {
                label = "7d 週額度"
            }

            let bucket = QuotaBucket(
                id: "chatgpt-\(fallbackId)",
                label: label,
                remainingPercent: max(0.0, min(100.0, 100.0 - used)),
                remainingCount: nil,
                maxCount: nil,
                resetAt: resetDate
            )
            return (winSec, bucket)
        }

        let w1 = decodeWindow(rateLimit["primary_window"] as? [String: Any], fallbackId: "w1")
        let w2 = decodeWindow(rateLimit["secondary_window"] as? [String: Any], fallbackId: "w2")
        let windows = [w1, w2].compactMap { $0 }.sorted { $0.seconds < $1.seconds }

        guard let shortest = windows.first else {
            throw FetchError.invalidResponse("ChatGPT rate_limit 無可用視窗資料")
        }
        let second = windows.count > 1 ? windows[1].bucket : nil

        return ProviderFetchSnapshot(
            provider: .chatgpt,
            source: source,
            detectedPlanLabel: planType,
            primaryBucket: shortest.bucket,
            secondaryBucket: second,
            extraBuckets: [],
            statusNote: source == .autoCLI ? "透過 Codex auth.json 同步" : "透過 ChatGPT 網頁登入同步"
        )
    }

    // MARK: - 4. Gemini CLI (`~/.gemini/oauth_creds.json` -> `retrieveUserQuotaSummary`)

    static func fetchGeminiCLIUsage() async throws -> ProviderFetchSnapshot {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let credsURL = home.appendingPathComponent(".gemini/oauth_creds.json")
        guard let credsData = try? Data(contentsOf: credsURL),
              let creds = try? JSONSerialization.jsonObject(with: credsData) as? [String: Any],
              let accessToken = creds["access_token"] as? String, !accessToken.isEmpty else {
            throw FetchError.credentialNotFound("未偵測到 ~/.gemini/oauth_creds.json")
        }

        // Check token expiry if expiry_date (ms) exists
        if let expiryMs = creds["expiry_date"] as? Double {
            let expiryDate = Date(timeIntervalSince1970: expiryMs / 1000.0)
            if expiryDate < Date() {
                throw FetchError.notAuthenticated("Gemini CLI OAuth token 已過期，請在終端機執行 gemini 重新整理或改用 AGY 連動")
            }
        }

        var request = URLRequest(url: URL(string: "https://cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 10
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("{}".utf8)

        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw FetchError.httpError(http.statusCode, "Gemini Quota API 回應錯誤")
        }

        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let groups = root["groups"] as? [[String: Any]],
              let firstGroup = groups.first,
              let buckets = firstGroup["buckets"] as? [[String: Any]], !buckets.isEmpty else {
            throw FetchError.invalidResponse("Gemini Quota API 未回傳 buckets")
        }

        var shortBucket: QuotaBucket?
        var weeklyBucket: QuotaBucket?

        for b in buckets {
            let window = (b["window"] as? String) ?? (b["bucketId"] as? String) ?? ""
            let resetDate = QuotaFormatters.parseISO8601(b["resetTime"] as? String)
            let frac = (b["remainingFraction"] as? Double)
                ?? (b["remainingFraction"] as? NSNumber)?.doubleValue
                ?? ((resetDate != nil) ? 0.0 : 1.0)
            let isShort = window.localizedCaseInsensitiveContains("5h") || window.localizedCaseInsensitiveContains("hour")
            let qb = QuotaBucket(
                id: "gemini-\(window)",
                label: isShort ? "5h 額度" : "週額度",
                remainingPercent: frac * 100.0,
                remainingCount: nil,
                maxCount: nil,
                resetAt: resetDate
            )
            if isShort {
                shortBucket = qb
            } else {
                weeklyBucket = qb
            }
        }

        guard let primary = shortBucket ?? weeklyBucket else {
            throw FetchError.invalidResponse("Gemini buckets 為空")
        }

        return ProviderFetchSnapshot(
            provider: .gemini,
            source: .autoCLI,
            detectedPlanLabel: (firstGroup["displayName"] as? String) ?? "Gemini CLI",
            primaryBucket: primary,
            secondaryBucket: (shortBucket != nil) ? weeklyBucket : nil,
            extraBuckets: [],
            statusNote: "透過 Gemini CLI OAuth 同步"
        )
    }

    // MARK: - 5. Grok CLI (`~/.grok/auth.json` -> `cli-chat-proxy.grok.com/v1/billing?format=credits`)

    struct GrokOAuthRecord {
        var recordKey: String?
        var clientId: String
        var accessToken: String
        var refreshToken: String?
        var isDeveloperAPIKey: Bool
        var authFileURL: URL
    }

    static func findGrokAuthCandidateURLs() -> [URL] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        var urls: [URL] = []
        if let grokHome = ProcessInfo.processInfo.environment["GROK_HOME"], !grokHome.isEmpty {
            urls.append(URL(fileURLWithPath: grokHome).appendingPathComponent("auth.json"))
            urls.append(URL(fileURLWithPath: grokHome).appendingPathComponent("credentials.json"))
        }
        urls.append(contentsOf: [
            home.appendingPathComponent(".grok/auth.json"),
            home.appendingPathComponent(".grok/credentials.json"),
            home.appendingPathComponent(".grok/session.json"),
            home.appendingPathComponent(".grok/user-settings.json"),
            home.appendingPathComponent(".config/grok/auth.json"),
            home.appendingPathComponent(".config/grok/credentials.json")
        ])
        let existing = urls.filter { fm.fileExists(atPath: $0.path) }
        return existing.isEmpty ? [home.appendingPathComponent(".grok/auth.json")] : existing
    }

    static func findGrokAuthFileURL() -> URL {
        findGrokAuthCandidateURLs().first!
    }

    static func findGrokExecutable() -> URL? {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        let candidates = [
            "/opt/homebrew/bin/grok",
            "/usr/local/bin/grok",
            "\(home)/.grok/bin/grok",
            "\(home)/.local/bin/grok",
            "\(home)/.bun/bin/grok",
            "\(home)/.cargo/bin/grok",
            "\(home)/.npm-global/bin/grok"
        ]
        for path in candidates where fm.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return nil
    }

    /// Returns only key names (never secret values) to help diagnose unexpected JSON schemas safely.
    private static func describeJSONKeyShape(_ obj: Any, depth: Int = 0) -> String {
        if depth > 3 { return "..." }
        if let dict = obj as? [String: Any] {
            if dict.isEmpty { return "{}" }
            let parts = dict.keys.sorted().map { k -> String in
                let child = dict[k]!
                if child is [String: Any] || child is [Any] {
                    return "\(k):\(describeJSONKeyShape(child, depth: depth + 1))"
                }
                return k
            }
            return "{\(parts.joined(separator: ", "))}"
        } else if let arr = obj as? [Any] {
            guard let first = arr.first else { return "[]" }
            return "[\(describeJSONKeyShape(first, depth: depth + 1))]"
        }
        return "scalar"
    }

    static func readGrokOAuthRecord() throws -> GrokOAuthRecord {
        let candidateURLs = findGrokAuthCandidateURLs()
        let fm = FileManager.default
        let defaultClientId = "b1a00492-073a-47ea-816f-4c329264a828"

        let tokenKeys = [
            "access_token", "accessToken", "bearer_token", "bearerToken",
            "session_token", "sessionToken", "oauth_token", "oauthToken",
            "token", "jwt", "id_token", "idToken"
        ]
        let refreshKeys = ["refresh_token", "refreshToken"]
        let apiKeyFields = ["api_key", "apiKey", "XAI_API_KEY", "GROK_API_KEY", "key"]

        var foundAPIKeyRecord: GrokOAuthRecord? = nil
        var inspectedShapes: [String] = []

        for authURL in candidateURLs {
            guard fm.fileExists(atPath: authURL.path),
                  let data = try? Data(contentsOf: authURL),
                  let jsonObj = try? JSONSerialization.jsonObject(with: data) else {
                continue
            }

            inspectedShapes.append("\(authURL.lastPathComponent)=\(describeJSONKeyShape(jsonObj))")

            // Recursive search through arbitrary dict/array nesting
            func searchNode(_ node: Any, parentKey: String?, inheritedClientId: String) -> GrokOAuthRecord? {
                if let dict = node as? [String: Any] {
                    var cid = (dict["client_id"] as? String) ?? (dict["clientId"] as? String) ?? inheritedClientId
                    if let pk = parentKey, let range = pk.range(of: "::") {
                        let suffix = String(pk[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                        if !suffix.isEmpty { cid = suffix }
                    }

                    var refreshVal: String? = nil
                    for rk in refreshKeys {
                        if let r = dict[rk] as? String, !r.isEmpty {
                            refreshVal = r
                            break
                        }
                    }

                    // 1. Check OAuth / Bearer token keys
                    for tk in tokenKeys {
                        if let tok = dict[tk] as? String, !tok.isEmpty {
                            let isDevKey = tok.hasPrefix("xai-")
                            let rec = GrokOAuthRecord(
                                recordKey: parentKey,
                                clientId: cid,
                                accessToken: tok,
                                refreshToken: refreshVal,
                                isDeveloperAPIKey: isDevKey,
                                authFileURL: authURL
                            )
                            if isDevKey {
                                if foundAPIKeyRecord == nil { foundAPIKeyRecord = rec }
                            } else {
                                return rec
                            }
                        }
                    }

                    // 2. Check API Key fields (`xai-...`)
                    for ak in apiKeyFields {
                        if let apiKey = dict[ak] as? String, !apiKey.isEmpty {
                            let rec = GrokOAuthRecord(
                                recordKey: parentKey,
                                clientId: cid,
                                accessToken: apiKey,
                                refreshToken: refreshVal,
                                isDeveloperAPIKey: apiKey.hasPrefix("xai-") || refreshVal == nil,
                                authFileURL: authURL
                            )
                            if !rec.isDeveloperAPIKey {
                                return rec
                            } else if foundAPIKeyRecord == nil {
                                foundAPIKeyRecord = rec
                            }
                        }
                    }

                    // 3. Recurse into child dictionaries / arrays
                    for (k, v) in dict {
                        if v is [String: Any] || v is [Any] {
                            if let hit = searchNode(v, parentKey: k, inheritedClientId: cid) {
                                return hit
                            }
                        }
                    }
                } else if let arr = node as? [Any] {
                    for item in arr {
                        if let hit = searchNode(item, parentKey: parentKey, inheritedClientId: inheritedClientId) {
                            return hit
                        }
                    }
                }
                return nil
            }

            if let oauthHit = searchNode(jsonObj, parentKey: nil, inheritedClientId: defaultClientId) {
                return oauthHit
            }
        }

        if let apiRec = foundAPIKeyRecord {
            return apiRec
        }

        if inspectedShapes.isEmpty {
            throw FetchError.credentialNotFound("找不到 ~/.grok/auth.json（請點「終端機執行 grok login」登入）")
        } else {
            throw FetchError.credentialNotFound("~/.grok 內未找到 OAuth Token（偵測到檔案結構: \(inspectedShapes.joined(separator: "; "))）。請點「終端機執行 grok login」或切到右上角「🌐 內建瀏覽器登入」。")
        }
    }

    private static func refreshGrokAccessToken(record: GrokOAuthRecord) async throws -> String {
        guard let refreshToken = record.refreshToken, !refreshToken.isEmpty else {
            throw FetchError.notAuthenticated("Grok CLI Token 已過期且無 refresh_token，請執行 grok login")
        }

        var req = URLRequest(url: URL(string: "https://auth.x.ai/oauth2/token")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 10
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")

        var comps = URLComponents()
        comps.queryItems = [
            URLQueryItem(name: "grant_type", value: "refresh_token"),
            URLQueryItem(name: "client_id", value: record.clientId),
            URLQueryItem(name: "refresh_token", value: refreshToken)
        ]
        req.httpBody = comps.percentEncodedQuery?.data(using: .utf8)

        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw FetchError.httpError(http.statusCode, "Grok OAuth 自動續期失敗，請執行 grok login")
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let newAccess = json["access_token"] as? String, !newAccess.isEmpty else {
            throw FetchError.invalidResponse("Grok OAuth 續期回應缺少 access_token")
        }

        // Persist refreshed token back into ~/.grok/auth.json while preserving existing keys & 0600 permissions
        if let oldData = try? Data(contentsOf: record.authFileURL),
           var root = try? JSONSerialization.jsonObject(with: oldData) as? [String: Any] {
            let newRefresh = (json["refresh_token"] as? String) ?? refreshToken
            if let key = record.recordKey, var sub = root[key] as? [String: Any] {
                sub["access_token"] = newAccess
                sub["refresh_token"] = newRefresh
                if let exp = json["expires_in"] { sub["expires_in"] = exp }
                root[key] = sub
            } else {
                root["access_token"] = newAccess
                root["refresh_token"] = newRefresh
            }
            if let updatedData = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys]) {
                try? updatedData.write(to: record.authFileURL, options: .atomic)
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: record.authFileURL.path)
            }
        }

        return newAccess
    }

    private static func detectGrokCLIVersion() async -> String? {
        let exe: URL
        let args: [String]
        if let found = findGrokExecutable() {
            exe = found
            args = ["--version"]
        } else {
            exe = URL(fileURLWithPath: "/usr/bin/env")
            args = ["grok", "--version"]
        }
        guard let out = try? await runCommand(executableURL: exe, arguments: args, timeoutSeconds: 3.0) else {
            return nil
        }
        if let regex = try? NSRegularExpression(pattern: #"\d+\.\d+\.\d+"#),
           let match = regex.firstMatch(in: out, range: NSRange(out.startIndex..., in: out)),
           let range = Range(match.range, in: out) {
            return String(out[range])
        }
        return nil
    }

    static func fetchGrokCLIUsage() async throws -> ProviderFetchSnapshot {
        let record = try readGrokOAuthRecord()
        let cliVersion = (await detectGrokCLIVersion()) ?? "0.99.0"

        func requestCredits(token: String, versionHeader: String) async throws -> (Data, Int) {
            var req = URLRequest(url: URL(string: "https://cli-chat-proxy.grok.com/v1/billing?format=credits")!)
            req.httpMethod = "GET"
            req.timeoutInterval = 10
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            req.setValue("xai-grok-cli", forHTTPHeaderField: "X-XAI-Token-Auth")
            req.setValue("grok-shell", forHTTPHeaderField: "x-grok-client-identifier")
            req.setValue(versionHeader, forHTTPHeaderField: "x-grok-client-version")
            req.setValue("xai-grok-cli", forHTTPHeaderField: "User-Agent")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            let (data, resp) = try await URLSession.shared.data(for: req)
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 200
            return (data, status)
        }

        var activeToken = record.accessToken
        var (data, status) = try await requestCredits(token: activeToken, versionHeader: cliVersion)

        // Auto-refresh token if expired (401)
        if status == 401 {
            activeToken = try await refreshGrokAccessToken(record: record)
            (data, status) = try await requestCredits(token: activeToken, versionHeader: cliVersion)
        }

        // Handle 426 Upgrade Required by retrying with a newer semantic version floor
        if status == 426 {
            (data, status) = try await requestCredits(token: activeToken, versionHeader: "9.99.0")
        }

        guard (200...299).contains(status) else {
            let bodyPreview = String(data: data, encoding: .utf8)?.prefix(120) ?? ""
            throw FetchError.httpError(status, "Grok CLI 額度查詢失敗 \(bodyPreview)")
        }

        return try parseGrokCLIBillingJSON(data: data)
    }

    static func parseGrokCLIBillingJSON(data: Data) throws -> ProviderFetchSnapshot {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw FetchError.invalidResponse("無法解析 Grok CLI billing JSON")
        }

        let cfg = (root["config"] as? [String: Any]) ?? root

        // Proto3 omits creditUsagePercent when usage is 0.0%
        let usedPct: Double
        if let u = cfg["creditUsagePercent"] as? Double {
            usedPct = u
        } else if let uNum = cfg["creditUsagePercent"] as? NSNumber {
            usedPct = uNum.doubleValue
        } else if let u = cfg["credit_usage_percent"] as? Double {
            usedPct = u
        } else if cfg["currentPeriod"] != nil || cfg["billingPeriodEnd"] != nil || cfg["isUnifiedBillingUser"] != nil {
            usedPct = 0.0
        } else {
            throw FetchError.invalidResponse("Grok CLI 回應未包含 creditUsagePercent 欄位")
        }

        let remPct = max(0.0, min(100.0, 100.0 - usedPct))

        let periodDict = cfg["currentPeriod"] as? [String: Any]
        let periodType = (periodDict?["type"] as? String) ?? ""
        let periodEndStr = (periodDict?["end"] as? String)
            ?? (cfg["billingPeriodEnd"] as? String)
            ?? (cfg["billing_period_end"] as? String)
        let resetDate = QuotaFormatters.parseISO8601(periodEndStr)

        let label: String
        if periodType.localizedCaseInsensitiveContains("WEEKLY") {
            label = "週額度池"
        } else if periodType.localizedCaseInsensitiveContains("MONTHLY") {
            label = "月額度池"
        } else if periodType.localizedCaseInsensitiveContains("DAILY") {
            label = "日額度池"
        } else {
            label = "訂閱額度池"
        }

        let primary = QuotaBucket(
            id: "grok-cli-credits",
            label: label,
            remainingPercent: remPct,
            remainingCount: nil,
            maxCount: nil,
            resetAt: resetDate
        )

        var breakdownNotes: [String] = []
        var extraBuckets: [QuotaBucket] = []
        if let products = cfg["productUsage"] as? [[String: Any]] {
            for item in products {
                let prodName = (item["product"] as? String) ?? "Grok"
                let prodUsed = (item["usagePercent"] as? Double)
                    ?? (item["usagePercent"] as? NSNumber)?.doubleValue
                    ?? 0.0
                if prodUsed > 0.01 {
                    breakdownNotes.append("\(prodName) 已用 \(String(format: "%.1f", prodUsed))%")
                    extraBuckets.append(
                        QuotaBucket(
                            id: "grok-prod-\(prodName)",
                            label: "\(prodName) 佔比",
                            remainingPercent: max(0.0, 100.0 - prodUsed),
                            remainingCount: nil,
                            maxCount: nil,
                            resetAt: resetDate
                        )
                    )
                }
            }
        }

        let note = breakdownNotes.isEmpty
            ? "透過本機 Grok CLI (~/.grok/auth.json) 自動同步"
            : "Grok CLI 同步 · " + breakdownNotes.joined(separator: " / ")

        return ProviderFetchSnapshot(
            provider: .grok,
            source: .autoCLI,
            detectedPlanLabel: nil,
            primaryBucket: primary,
            secondaryBucket: nil,
            extraBuckets: extraBuckets,
            statusNote: note
        )
    }
}
