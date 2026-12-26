import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Hide from Dock so it behaves as a native macOS menu bar & desktop widget utility
        NSApp.setActivationPolicy(.accessory)

        let forceShowWidget = CommandLine.arguments.contains("--show-widget")

        Task { @MainActor in
            let store = QuotaStore.shared
            if forceShowWidget && !store.isFloatingWidgetVisible {
                store.isFloatingWidgetVisible = true
            }
            FloatingWidgetController.shared.setupBindings(with: store)
            if forceShowWidget {
                FloatingWidgetController.shared.show(store: store)
                if CommandLine.arguments.contains("--vertical") {
                    FloatingWidgetController.shared.setVertical(true)
                }
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        Task { @MainActor in
            let store = QuotaStore.shared
            store.isFloatingWidgetVisible = true
            FloatingWidgetController.shared.show(store: store)
        }
        return true
    }
}

@main
struct AIUsageWatcherApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var store = QuotaStore.shared

    var body: some Scene {
        MenuBarExtra {
            MenuBarPopoverView(store: store)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "gauge.medium")
                if store.showMenuBarText {
                    Text(store.menuBarSummaryText)
                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                }
            }
        }
        .menuBarExtraStyle(.window)
    }
}
