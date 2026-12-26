import SwiftUI

struct AccountStack<Row: View>: View {
    @ObservedObject var store: QuotaStore
    @ViewBuilder let row: (AccountID) -> Row

    var body: some View {
        ForEach(store.visibleGroups) { platform in
            let keys = store.group(platform)
            let folded = keys.count > 1 && store.collapsed.contains(platform)
            if keys.count > 1 {
                Button {
                    store.toggleCollapse(platform)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: folded ? "chevron.right" : "chevron.down")
                            .font(.system(size: 9, weight: .bold)).frame(width: 10)
                        Text(platform.displayName)
                        Text("\(keys.count) 個帳號").foregroundStyle(.secondary)
                        Spacer()
                        if folded {
                            let values = keys.compactMap { key -> Int? in
                                let state = store.state(for: key)
                                guard !store.needsLogin(key), state.lastError == nil else { return nil }
                                return Int(state.primaryBucket.clampedRemainingPercent.rounded())
                            }
                            if let low = values.min(), let high = values.max() {
                                Text("剩餘 \(low)–\(high)%").monospacedDigit()
                            }
                        }
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .padding(.horizontal, 5).padding(.vertical, 3)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if !folded { ForEach(keys) { key in row(key) } }
        }
    }
}
