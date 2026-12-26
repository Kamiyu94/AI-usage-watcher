import Foundation

/// Built-in accounts retain their v1 keys. Additional profiles never derive identity from a label.
struct AccountID: Hashable, Codable, Identifiable {
    let provider: AIProvider
    let profile: UUID?
    var id: String { profile.map { "\(provider.rawValue):\($0.uuidString)" } ?? provider.rawValue }
    var isPrimary: Bool { profile == nil }

    init(_ provider: AIProvider, profile: UUID? = nil) {
        self.provider = provider
        self.profile = profile
    }

    static let claude = AccountID(.claude)
    static let gemini = AccountID(.gemini)
    static let antigravity = AccountID(.antigravity)
    static let grok = AccountID(.grok)
    static let defaults = AIProvider.allCases.map { AccountID($0) }
}

struct AccountRecord: Codable {
    var key: AccountID
    var name: String
    var config: ProviderConfig
    var state: ProviderQuotaState
    var webOnly = false
    var hasStoredSecret = false

    init(_ key: AccountID, name: String = "") {
        self.key = key
        self.name = name
        config = .defaultConfig(for: key.provider)
        state = .initial(for: key.provider, config: config)
        webOnly = !key.isPrimary && key.provider.supportsWebSessionSync
    }
}

struct AccountArchive: Codable {
    let version: Int
    var records: [AccountRecord]
    let collapsed: Set<AIProvider>
    let sortByRemaining: Bool
    let isFloatingWidgetVisible: Bool
    let isFloatingPinned: Bool
    let isFloatingCompact: Bool
    let floatingOpacity: Double
    let showMenuBarText: Bool
    let refreshIntervalMinutes: Int
    let allowClaudeKeychainLookup: Bool

    func validate() throws {
        let keys = records.map(\.key)
        let profiles = keys.compactMap(\.profile)
        guard version == 2, Set(keys).count == keys.count,
              Set(profiles).count == profiles.count, !profiles.contains(UUID(uuidString: "00000000-0000-0000-0000-000000000000")!),
              Set(AccountID.defaults).isSubset(of: Set(keys)),
              records.allSatisfy({ $0.key.provider == $0.state.provider && $0.config.customCookieHeader == nil }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
    }
}
