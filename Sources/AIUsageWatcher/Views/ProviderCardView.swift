import AppKit
import SwiftUI

final class CardExpandState: ObservableObject {
    @Published var isExpanded: Bool = false
}

struct ProviderCardView: View {
    @ObservedObject var store: QuotaStore
    let account: AccountID
    private var provider: AIProvider { account.provider }
    var compactCard: Bool = false

    @StateObject private var expandState = CardExpandState()

    private var config: ProviderConfig { store.config(for: account) }
    private var state: ProviderQuotaState { store.state(for: account) }
    private var isProviderRefreshing: Bool { store.refreshingProviders.contains(account) }

    var body: some View {
        VStack(alignment: .leading, spacing: compactCard ? 6 : 8) {
            // Header Row
            HStack(spacing: 8) {
                QuotaIcon(provider: provider, shared: account == .antigravity && store.sharesGeminiQuota,
                          size: compactCard ? 17 : 20)

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Text(store.quotaTitle(for: account))
                            .lineLimit(1).layoutPriority(1)
                            .font(.system(size: compactCard ? 12 : 13, weight: .semibold))

                        Text(account == .antigravity && store.sharesGeminiQuota ? "共用額度" : config.planLabel)
                            .lineLimit(1)
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundColor(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.primary.opacity(0.06))
                            .clipShape(Capsule())
                    }
                }

                Spacer(minLength: 4)

                // Source Badge or Connect Button
                if store.needsLogin(account) && (provider.supportsWebSessionSync || !account.isPrimary) {
                    Button {
                        store.login(account)
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "link.badge.plus")
                                .font(.system(size: 9))
                            Text("點此串接帳號")
                                .font(.system(size: 9.5, weight: .semibold))
                        }
                        .foregroundColor(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(provider.brandColor)
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                } else {
                    HStack(spacing: 3) {
                        Image(systemName: state.source.badgeIcon)
                            .font(.system(size: 8.5))
                        Text(state.lastError == nil ? state.source.rawValue : state.historicalLabel)
                            .font(.system(size: 9.5, weight: .medium))
                    }
                    .foregroundColor(state.lastError == nil ? .secondary : .orange)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.05))
                    .clipShape(Capsule())
                }

                // Quick manual usage button (only shown when user disables auto-sync for pure manual counting)
                if !config.preferAutoSync {
                    Button {
                        store.incrementManualUsage(for: account, delta: 1)
                    } label: {
                        Text("記1次")
                            .font(.system(size: 9.5, weight: .bold, design: .rounded))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(provider.brandColor.opacity(0.16))
                            .foregroundColor(provider.brandColor)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("手動記一次對話使用（扣減 1 次額度並開始倒數）")
                }

                // Expand / Collapse Drawer Button
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        expandState.isExpanded.toggle()
                    }
                } label: {
                    Image(systemName: expandState.isExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(.secondary)
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)
            }

            // Primary Quota Bar
            if state.quotaUnavailable || (store.needsLogin(account) && (provider.supportsWebSessionSync || !account.isPrimary)) {
                HStack {
                    Text(state.lastError ?? "尚未登入，請點上方按鈕連線")
                        .font(.system(size: 10.5))
                        .foregroundColor(state.quotaWarningColor)
                    Spacer()
                }
            } else {
                QuotaProgressBarRow(
                    bucket: state.primaryBucket,
                    accentColor: provider.brandColor,
                    now: store.now,
                    isPrimary: true
                )
            }

            // Secondary Quota Bar (e.g. 7d Weekly or Grok Reasoning)
            if let secondary = state.secondaryBucket {
                QuotaProgressBarRow(
                    bucket: secondary,
                    accentColor: provider.brandColor.opacity(0.8),
                    now: store.now,
                    isPrimary: false
                )
            }

            // Extra Model Group Buckets (when expanded)
            if expandState.isExpanded && !state.extraBuckets.isEmpty {
                ForEach(state.extraBuckets) { extra in
                    QuotaProgressBarRow(
                        bucket: extra,
                        accentColor: provider.brandColor.opacity(0.65),
                        now: store.now,
                        isPrimary: false
                    )
                }
            }

            // Expandable Quick Controls Drawer
            if expandState.isExpanded {
                Divider().opacity(0.5)

                VStack(alignment: .leading, spacing: 8) {
                    // Quick percentage slider
                    HStack(spacing: 8) {
                        Text("快速調整")
                            .font(.system(size: 10.5))
                            .foregroundColor(.secondary)

                        Slider(
                            value: Binding(
                                get: { state.primaryBucket.clampedRemainingPercent },
                                set: { newVal in
                                    store.setManualRemainingPercent(for: account, remainingPercent: newVal)
                                }
                            ),
                            in: 0...100,
                            step: 5
                        )
                        .controlSize(.small)

                        Text("\(Int(round(state.primaryBucket.clampedRemainingPercent)))%")
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .frame(width: 34, alignment: .trailing)
                    }

                    // Action Buttons Row
                    HStack(spacing: 6) {
                        Button {
                            store.incrementManualUsage(for: account, delta: -1)
                        } label: {
                            Label("-1", systemImage: "minus.circle")
                                .font(.system(size: 10.5))
                        }
                        .controlSize(.small)

                        Button {
                            store.setManualRemainingPercent(for: account, remainingPercent: 0)
                        } label: {
                            Label("設為已滿", systemImage: "hourglass.bottomhalf.filled")
                                .font(.system(size: 10.5))
                        }
                        .controlSize(.small)
                        .help("額度用盡時點此，立即設為 0% 並啟動重置倒數計時")

                        Button {
                            store.resetManualQuota(for: account)
                        } label: {
                            Label("重置 100%", systemImage: "arrow.counterclockwise")
                                .font(.system(size: 10.5))
                        }
                        .controlSize(.small)

                        Spacer()

                        if provider.supportsWebSessionSync || !account.isPrimary {
                            Button {
                                store.login(account)
                            } label: {
                                Label("網頁登入", systemImage: "person.badge.key")
                                    .font(.system(size: 10.5))
                            }
                            .controlSize(.small)
                        }

                        Button {
                            Task { await store.refresh(provider: account) }
                        } label: {
                            if isProviderRefreshing {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 10.5))
                            }
                        }
                        .controlSize(.small)
                        .help("立即重新同步 \(provider.displayName)")

                        Button {
                            NSWorkspace.shared.open(provider.usageDashboardURL)
                        } label: {
                            Image(systemName: "arrow.up.right.square")
                                .font(.system(size: 10.5))
                        }
                        .controlSize(.small)
                        .help("在瀏覽器開啟 \(provider.displayName) 用量頁面")
                    }

                    if state.lastError == nil, let note = state.statusNote, !note.isEmpty {
                        Text(note)
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)
                            .lineLimit(2)
                    }
                    if let err = state.lastError, !err.isEmpty {
                        Text("自動同步提示：\(err)")
                            .font(.system(size: 9.5))
                            .foregroundColor(.orange)
                            .lineLimit(2)
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(compactCard ? 9 : 11)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color.primary.opacity(0.045))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.8)
        )
    }
}

struct QuotaProgressBarRow: View {
    let bucket: QuotaBucket
    let accentColor: Color
    let now: Date
    let isPrimary: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(bucket.label)
                    .font(.system(size: isPrimary ? 10.5 : 9.5, weight: isPrimary ? .medium : .regular))
                    .foregroundColor(.secondary)

                if let countdown = QuotaFormatters.countdownString(to: bucket.resetAt, now: now) {
                    Text("· \(countdown)")
                        .font(.system(size: isPrimary ? 10 : 9.5))
                        .foregroundColor(.secondary.opacity(0.85))
                }

                Spacer()

                Text(bucket.formattedRemainingText)
                    .font(.system(size: isPrimary ? 11 : 10, weight: .semibold, design: .monospaced))
                    .foregroundColor(QuotaFormatters.statusColor(forRemainingPercent: bucket.clampedRemainingPercent))
            }

            GeometryReader { geo in
                let width = max(0, geo.size.width)
                let fillWidth = width * CGFloat(bucket.clampedRemainingPercent / 100.0)
                let barColor = QuotaFormatters.statusColor(forRemainingPercent: bucket.clampedRemainingPercent)

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.09))

                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [accentColor.opacity(0.85), barColor],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: max(fillWidth > 0 ? 4 : 0, fillWidth))
                }
            }
            .frame(height: isPrimary ? 6.5 : 4.5)
        }
    }
}
