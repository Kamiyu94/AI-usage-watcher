import Foundation

/// Keep only a fixed diagnostic vocabulary. Never store raw response bodies or request metadata.
struct ClaudeSyncFailure: LocalizedError {
    let causes: [String]
    var errorDescription: String? { causes.joined(separator: "；") }

    enum Authorization: String, LocalizedError {
        case expired = "HTTP 401 登入授權已過期"
        case revoked = "HTTP 401 登入授權已撤銷"
        case invalid = "HTTP 401 登入授權無效"
        case rejected = "HTTP 401 授權遭拒"
        var errorDescription: String? { rawValue }

        static func classify(_ data: Data) -> Self {
            guard let root = try? JSONSerialization.jsonObject(with: data) as? [String:Any] else { return .rejected }
            let details = root["error"] as? [String:Any] ?? root
            let text = ["message","code","error_description","type"].compactMap { details[$0] as? String }.joined(separator:" ").lowercased()
            if text.contains("revoked") { return .revoked }
            if text.contains("expired") && !text.contains("not expired") { return .expired }
            if text.contains("invalid") { return .invalid }
            return .rejected
        }
    }

    static func reason(_ error: Error) -> String {
        if let startup = error as? ClaudeClientStartup.Failure { return startup.rawValue }
        if let aggregate = error as? ClaudeSyncFailure { return aggregate.causes.joined(separator: "；") }
        if let auth = error as? Authorization { return auth.rawValue }
        if let known = error as? FetchError {
            switch known {
            case let .httpError(code, _):
                let hint = [401: "授權遭拒", 403: "無存取權", 429: "查詢過於頻繁"][code]
                return "HTTP \(code)" + (hint.map { " " + $0 } ?? "")
            case .credentialNotFound: return "讀不到登入授權"
            case .notAuthenticated: return "未登入或登入失效"
            case .invalidResponse: return "無法解析額度回應"
            case .binaryNotFound: return "找不到工具"
            case .commandFailed: return "指令執行失敗"
            }
        }
        let e = error as NSError
        if e.domain == NSURLErrorDomain {
            return e.code == NSURLErrorTimedOut ? "連線逾時" : "網路錯誤 \(e.code)"
        }
        return "查詢失敗 (\(e.code))"
    }
}

@MainActor
enum ClaudeSync {
    typealias Attempt = (name: String, fetch: @MainActor () async throws -> ProviderFetchSnapshot)
    static func run(_ attempts: [Attempt]) async throws -> ProviderFetchSnapshot {
        var failures: [String] = []
        for (name, fetch) in attempts {
            try Task.checkCancellation()
            do {
                var result = try await fetch()
                guard result.provider == .claude else { throw FetchError.invalidResponse("來源不符") }
                if !failures.isEmpty {
                    result.statusNote = "\(name) 同步成功。先前查詢未成功：" + failures.joined(separator:"；")
                }
                return result
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                failures.append(name + " " + ClaudeSyncFailure.reason(error))
            }
        }
        throw ClaudeSyncFailure(causes: failures)
    }
}

/// Let the official client manage its own sign-in lifecycle. Only initialize the
/// CLI: no user turn, tools, MCP, custom hooks, interactive login or persistence.
enum ClaudeClientStartup {
    enum Failure: String, LocalizedError {
        case missing = "找不到 Claude Code"
        case startup = "Claude Code 初始化失敗，請檢查版本與登入狀態"
        case timeout = "Claude Code 初始化逾時"
        case paused = "暫停重試，請確認 Claude Code 登入狀態"
        var errorDescription: String? { rawValue }
    }

    static func executable() -> URL? {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        let nvm = home + "/.nvm/versions/node"
        let nodes = ((try? fm.contentsOfDirectory(atPath: nvm)) ?? [])
            .filter { $0.hasPrefix("v") }
            .sorted { $0.localizedStandardCompare($1) == .orderedDescending }
            .map { nvm + "/" + $0 + "/bin" }
        let dirs = [home + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin",
                    home + "/.volta/bin", home + "/.npm-global/bin", home + "/.bun/bin"] + nodes
        return dirs.map { URL(fileURLWithPath: $0 + "/claude") }.first {
            fm.isExecutableFile(atPath: $0.path)
        }
    }

    static func initialize() async throws {
        try await withCheckedThrowingContinuation { (resume: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .utility).async {
                resume.resume(with: Result { try runClient() })
            }
        }
    }

    private static func runClient() throws {
        guard let exe = executable() else { throw Failure.missing }
        let process = Process()
        let input = Pipe()
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("AIUsageWatcher-" + UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: dir) }
        process.executableURL = exe
        process.currentDirectoryURL = dir
        process.arguments = ["--safe-mode", "--strict-mcp-config", "--tools", "",
            "--no-session-persistence", "-p", "--input-format", "stream-json",
            "--output-format", "stream-json", "--verbose"]
        var env = ProcessInfo.processInfo.environment.filter {
            ["HOME","USER","LOGNAME","LANG","TMPDIR","LC_ALL","HTTPS_PROXY","HTTP_PROXY","NO_PROXY",
             "NODE_EXTRA_CA_CERTS","SSL_CERT_FILE"].contains($0.key)
        }
        env["PATH"] = exe.deletingLastPathComponent().path + ":/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        process.environment = env
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        // The entire input fits in an empty pipe, even before launching.
        let message = #"{"type":"control_request","request_id":"init","request":{"subtype":"initialize"}}"#
        try input.fileHandleForWriting.write(contentsOf: Data((message + "\n").utf8))
        try input.fileHandleForWriting.close()
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        do { try process.run() } catch { throw Failure.startup }
        if done.wait(timeout: .now() + 18) == .timedOut {
            if process.isRunning { process.terminate() }
            if done.wait(timeout: .now() + 2) == .timedOut && process.isRunning {
                kill(process.processIdentifier, SIGKILL)
            }
            throw Failure.timeout
        }
        guard process.terminationStatus == 0 else { throw Failure.startup }
    }
}

@MainActor
final class ClaudeRecovery {
    private var nextAttempt = Date.distantPast
    private var inProgress = false

    func fetch(allowed: Bool,
               initialize: () async throws -> Void = ClaudeClientStartup.initialize,
               request: () async throws -> ProviderFetchSnapshot) async throws -> ProviderFetchSnapshot {
        do {
            return try await request()
        } catch ClaudeSyncFailure.Authorization.expired where allowed {
            try Task.checkCancellation()
            let expired = ClaudeSyncFailure.Authorization.expired.rawValue
            guard !inProgress && Date() >= nextAttempt else {
                throw ClaudeSyncFailure(causes: [expired, ClaudeClientStartup.Failure.paused.rawValue])
            }
            inProgress = true
            nextAttempt = Date().addingTimeInterval(600)
            defer { inProgress = false }
            do {
                try await initialize()
                try Task.checkCancellation()
                var data = try await request()
                data.statusNote = "登入授權過期，Claude Code 初始化後重試成功"
                return data
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw ClaudeSyncFailure(causes: [expired, "恢復失敗：" + ClaudeSyncFailure.reason(error)])
            }
        }
    }
}
