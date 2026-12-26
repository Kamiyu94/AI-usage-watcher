import AppKit
import SwiftUI

struct MenuBarPopoverView: View {
    @ObservedObject var store: QuotaStore

    var body: some View {
        VStack(spacing: 0) {
            // Top Header
            HStack(spacing: 10) {
                Image(systemName: "gauge.medium")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(.accentColor)

                VStack(alignment: .leading, spacing: 1) {
                    Text("AI 額度監控")
                        .font(.system(size: 13.5, weight: .bold))
                    Text(latestUpdateSubtitle)
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                }

                Spacer()

                // Toggle Desktop Floating Widget
                Button {
                    FloatingWidgetController.shared.toggle(store: store)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: store.isFloatingWidgetVisible ? "macwindow.badge.plus" : "macwindow")
                            .font(.system(size: 11))
                        Text(store.isFloatingWidgetVisible ? "隱藏懸浮窗" : "桌面懸浮窗")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(store.isFloatingWidgetVisible ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.06))
                    .foregroundColor(store.isFloatingWidgetVisible ? .accentColor : .primary)
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("顯示或隱藏桌面常駐懸浮小視窗")

                // Refresh All
                Button {
                    Task { await store.refreshAll() }
                } label: {
                    if store.isRefreshing {
                        ProgressView()
                            .controlSize(.small)
                            .frame(width: 22, height: 22)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 12, weight: .semibold))
                            .frame(width: 24, height: 24)
                            .background(Color.primary.opacity(0.06))
                            .clipShape(Circle())
                    }
                }
                .buttonStyle(.plain)
                .help("立即同步所有 AI 額度")

                // Settings
                Button {
                    SettingsWindowController.shared.show(store: store)
                } label: {
                    Image(systemName: "gearshape.fill")
                        .font(.system(size: 12))
                        .frame(width: 24, height: 24)
                        .background(Color.primary.opacity(0.06))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .help("開啟偏好設定與網頁登入同步")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)

            Divider()

            if let error = store.storageError {
                Text(error).font(.caption).foregroundColor(.orange).padding(8)
            }

            // Provider Cards ScrollView
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 9) {
                    AccountStack(store: store) { account in
                        ProviderCardView(store: store, account: account, compactCard: false)
                    }
                }
                .padding(12)
            }
            .frame(maxHeight: 470)

            Divider()

            // Footer
            HStack(spacing: 12) {
                Text("提示：點卡片 ▼ 可串接或調整")
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)

                Spacer()

                Button("重啟") {
                    store.restartApplication()
                }
                .buttonStyle(.plain)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundColor(.accentColor)

                Button("結束") {
                    NSApplication.shared.terminate(nil)
                }
                .buttonStyle(.plain)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundColor(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
        .frame(width: 375)
    }

    private var latestUpdateSubtitle: String {
        let dates = store.displayedProviders.compactMap { store.state(for: $0).lastUpdatedAt }
        guard let latest = dates.max() else {
            return "支援自動 CLI · 網頁同步 · 手動倒數"
        }
        return QuotaFormatters.shortTimeAgo(from: latest, now: store.now)
    }
}
