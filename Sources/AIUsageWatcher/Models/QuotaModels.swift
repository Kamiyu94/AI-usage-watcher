import Foundation
import SwiftUI

// MARK: - AI Provider Definition

enum AIProvider: String, CaseIterable, Codable, Identifiable {
    case claude = "claude"
    case chatgpt = "chatgpt"
    case gemini = "gemini"
    case antigravity = "antigravity"
    case grok = "grok"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .claude: return "Claude"
        case .chatgpt: return "ChatGPT"
        case .gemini: return "Gemini"
        case .antigravity: return "Antigravity"
        case .grok: return "Grok"
        }
    }

    var shortCode: String {
        switch self {
        case .claude: return "CL"
        case .chatgpt: return "GPT"
        case .gemini: return "GEM"
        case .antigravity: return "AGY"
        case .grok: return "GRK"
        }
    }

    var defaultPlanName: String {
        switch self {
        case .claude: return "Pro / Max"
        case .chatgpt: return "Plus / Pro"
        case .gemini: return "AI Pro"
        case .antigravity: return "AGY Plan"
        case .grok: return "SuperGrok"
        }
    }

    var symbolName: String {
        switch self {
        case .claude: return "sparkles"
        case .chatgpt: return "bubble.left.and.bubble.right.fill"
        case .gemini: return "diamond.fill"
        case .antigravity: return "bolt.horizontal.circle.fill"
        case .grok: return "flame.fill"
        }
    }

    var brandColor: Color {
        switch self {
        case .claude:
            return Color(red: 0.85, green: 0.47, blue: 0.34) // Terracotta
        case .chatgpt:
            return Color(red: 0.06, green: 0.64, blue: 0.50) // Emerald
        case .gemini:
            return Color(red: 0.29, green: 0.53, blue: 0.96) // Google Blue
        case .antigravity:
            return Color(red: 0.56, green: 0.38, blue: 0.98) // Violet-Indigo
        case .grok:
            return Color(red: 0.92, green: 0.64, blue: 0.23) // Amber-Gold
        }
    }

    var usageDashboardURL: URL {
        switch self {
        case .claude:
            return URL(string: "https://claude.ai/settings/usage")!
        case .chatgpt:
            return URL(string: "https://chatgpt.com/")!
        case .gemini:
            return URL(string: "https://gemini.google.com/")!
        case .antigravity:
            return URL(string: "https://antigravity.google/docs/plans")!
        case .grok:
            return URL(string: "https://grok.com/")!
        }
    }

    var webLoginURL: URL {
        switch self {
        case .claude:
            return URL(string: "https://claude.ai/login")!
        case .chatgpt:
            return URL(string: "https://chatgpt.com/")!
        case .gemini:
            return URL(string: "https://gemini.google.com/")!
        case .antigravity:
            return URL(string: "https://antigravity.google/")!
        case .grok:
            return URL(string: "https://grok.com/")!
        }
    }

    var supportsWebSessionSync: Bool {
        switch self {
        case .claude, .chatgpt, .grok:
            return true
        case .gemini, .antigravity:
            return false
        }
    }

    var defaultManualLimit: Int {
        switch self {
        case .claude: return 45       // ~45 messages / 5h on Pro
        case .chatgpt: return 80      // 80 messages / 3h on Plus
        case .gemini: return 100      // 100 prompts / window (or 500 RPD)
        case .antigravity: return 100 // 100% bucket
        case .grok: return 50         // 50 queries / 2h window
        }
    }

    var defaultWindowHours: Double {
        switch self {
        case .claude: return 5.0
        case .chatgpt: return 3.0
        case .gemini: return 24.0
        case .antigravity: return 5.0
        case .grok: return 2.0
        }
    }
}

// MARK: - Sync Source & Quota Window Models

enum QuotaSyncSource: String, Codable {
    case autoCLI = "自動 CLI"
    case webSession = "網頁同步"
    case linkedAGY = "連動 AGY"
    case manual = "手動追蹤"

    var badgeIcon: String {
        switch self {
        case .autoCLI: return "terminal"
        case .webSession: return "globe"
        case .linkedAGY: return "link"
        case .manual: return "hand.tap"
        }
    }
}

struct QuotaBucket: Codable, Identifiable, Equatable {
    var id: String
    var label: String                 // e.g. "5h 視窗", "週額度", "預設對話", "Reasoning"
    var remainingPercent: Double      // 0.0 ... 100.0
    var remainingCount: Int?          // Optional exact count (e.g. Grok 42 / 50 or Manual 35 / 45)
    var maxCount: Int?                // Optional ceiling count
    var resetAt: Date?                // Next quota reset timestamp

    var clampedRemainingPercent: Double {
        min(100.0, max(0.0, remainingPercent))
    }

    var usedPercent: Double {
        100.0 - clampedRemainingPercent
    }

    var formattedRemainingText: String {
        if let rem = remainingCount, let max = maxCount, max > 0 {
            return "\(rem)/\(max) (\(Int(round(clampedRemainingPercent)))%)"
        } else if let rem = remainingCount {
            return "剩餘 \(rem) 次"
        } else {
            return "\(Int(round(clampedRemainingPercent)))%"
        }
    }
}

// MARK: - Per-Provider Configuration & State

struct ProviderConfig: Codable, Equatable {
    var isEnabled: Bool
    var planLabel: String
    var preferAutoSync: Bool
    var manualMaxCount: Int
    var manualWindowHours: Double
    var grokModelName: String
    var linkGeminiFromAntigravity: Bool
    var customCookieHeader: String?

    static func defaultConfig(for provider: AIProvider) -> ProviderConfig {
        ProviderConfig(
            isEnabled: true,
            planLabel: provider.defaultPlanName,
            preferAutoSync: true,
            manualMaxCount: provider.defaultManualLimit,
            manualWindowHours: provider.defaultWindowHours,
            grokModelName: "grok-4",
            linkGeminiFromAntigravity: true,
            customCookieHeader: nil
        )
    }
}

struct ProviderQuotaState: Codable, Identifiable, Equatable {
    var provider: AIProvider
    var source: QuotaSyncSource
    var primaryBucket: QuotaBucket
    var secondaryBucket: QuotaBucket?
    var extraBuckets: [QuotaBucket]
    var manualUsedCount: Int
    var manualResetAt: Date?
    var statusNote: String?
    var lastUpdatedAt: Date?
    var lastError: String?
    var loginExpired: Bool?

    var isGoogleQuota: Bool { provider == .gemini || provider == .antigravity }

    var showCachedQuota: Bool {
        isGoogleQuota && lastError != nil && lastUpdatedAt != nil && source != .manual && loginExpired != true
    }

    var quotaUnavailable: Bool { isGoogleQuota && lastError != nil && !showCachedQuota }

    func ringLabel(offline: Bool, compact: Bool) -> String {
        if quotaUnavailable { return "!" }
        if offline { return compact ? "?" : "未連線" }
        if lastError != nil && !showCachedQuota { return "!" }
        return String(Int(primaryBucket.clampedRemainingPercent.rounded())) + (compact ? "" : "%")
    }

    var quotaWarningColor: Color { loginExpired == true && lastError != nil ? .red : .orange }

    var id: String { provider.rawValue }

    var historicalLabel: String {
        guard let date = lastUpdatedAt else { return "尚無成功紀錄" }
        let fmt = DateFormatter()
        fmt.dateFormat = Calendar.current.isDateInToday(date) ? "HH:mm" : "M/d HH:mm"
        return "舊值 " + fmt.string(from: date)
    }

    /// True when the provider has never synced automatically and the user hasn't manually logged usage yet.
    var isUnconnectedDefault: Bool {
        source == .manual && lastUpdatedAt == nil && manualUsedCount == 0
    }

    static func initial(for provider: AIProvider, config: ProviderConfig) -> ProviderQuotaState {
        let maxCount = max(1, config.manualMaxCount)
        return ProviderQuotaState(
            provider: provider,
            source: .manual,
            primaryBucket: QuotaBucket(
                id: "primary",
                label: windowLabel(hours: config.manualWindowHours),
                remainingPercent: 100.0,
                remainingCount: maxCount,
                maxCount: maxCount,
                resetAt: nil
            ),
            secondaryBucket: nil,
            extraBuckets: [],
            manualUsedCount: 0,
            manualResetAt: nil,
            statusNote: "尚未自動同步，可使用 +1 或滑桿手動紀錄",
            lastUpdatedAt: nil,
            lastError: nil
        )
    }

    static func windowLabel(hours: Double) -> String {
        if hours >= 168 {
            return "週額度"
        } else if hours >= 24 {
            let days = Int(round(hours / 24.0))
            return days == 1 ? "每日額度" : "\(days)天額度"
        } else if floor(hours) == hours {
            return "\(Int(hours))h 額度"
        } else {
            return String(format: "%.1fh 額度", hours)
        }
    }
}

// MARK: - Fetch Result

struct ProviderFetchSnapshot {
    var provider: AIProvider
    var source: QuotaSyncSource
    var detectedPlanLabel: String?
    var primaryBucket: QuotaBucket
    var secondaryBucket: QuotaBucket?
    var extraBuckets: [QuotaBucket] = []
    var statusNote: String?
}

// MARK: - Time & Color Formatting Helpers

enum QuotaFormatters {
    static func countdownString(to resetDate: Date?, now: Date = Date()) -> String? {
        guard let resetDate = resetDate else { return nil }
        let diff = resetDate.timeIntervalSince(now)
        if diff <= 0 {
            return "即將重置"
        }
        let totalMinutes = Int(ceil(diff / 60.0))
        let days = totalMinutes / (60 * 24)
        let hours = (totalMinutes % (60 * 24)) / 60
        let minutes = totalMinutes % 60

        if days > 0 {
            return "\(days)d \(hours)h 後重置"
        } else if hours > 0 {
            return "\(hours)h \(minutes)m 後重置"
        } else {
            return "\(max(1, minutes))m 後重置"
        }
    }

    static func shortTimeAgo(from date: Date?, now: Date = Date()) -> String {
        guard let date = date else { return "尚未同步" }
        let sec = Int(now.timeIntervalSince(date))
        if sec < 15 { return "剛剛更新" }
        if sec < 60 { return "\(sec) 秒前" }
        let min = sec / 60
        if min < 60 { return "\(min) 分鐘前" }
        let hr = min / 60
        return "\(hr) 小時前"
    }

    static func statusColor(forRemainingPercent percent: Double) -> Color {
        if percent <= 15 {
            return Color(red: 0.94, green: 0.27, blue: 0.27) // Red
        } else if percent <= 40 {
            return Color(red: 0.96, green: 0.62, blue: 0.04) // Amber
        } else {
            return Color(red: 0.16, green: 0.78, blue: 0.44) // Green
        }
    }

    static func parseISO8601(_ raw: String?) -> Date? {
        guard let raw = raw, !raw.isEmpty else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: raw), isReasonableResetDate(date) {
            return date
        }
        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        if let date = standard.date(from: raw), isReasonableResetDate(date) {
            return date
        }
        return nil
    }

    private static func isReasonableResetDate(_ date: Date) -> Bool {
        // Ignore placeholder epoch timestamps such as 1970-01-01T00:00:00Z
        return date.timeIntervalSince1970 > 946_684_800 // Year 2000+
    }
}
