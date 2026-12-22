import AppKit
import SwiftUI

/// Local Lobe Icons assets (see ProviderIcons/LICENSE.txt).
struct ProviderIcon: View {
    let provider: AIProvider
    let size: CGFloat

    private static let images: [AIProvider: NSImage] = {
        let names: [AIProvider: String] = [
            .claude: "claude-color", .chatgpt: "openai", .gemini: "gemini-color",
            .antigravity: "antigravity-color", .grok: "grok"
        ]
        let directory = Bundle.main.bundleURL.pathExtension == "app"
            ? Bundle.main.resourceURL
            : URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        return names.compactMapValues { name in
            guard let url = directory?.appendingPathComponent("ProviderIcons/\(name).png") else { return nil }
            return NSImage(contentsOf: url)
        }
    }()

    var body: some View {
        Group {
            if let image = Self.images[provider] {
                Image(nsImage: image)
                    .renderingMode(provider == .chatgpt || provider == .grok ? .template : .original)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .foregroundColor(.primary)
            } else {
                Image(systemName: provider.symbolName).foregroundColor(provider.brandColor)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct QuotaIcon: View {
    let provider: AIProvider
    let shared: Bool
    let size: CGFloat

    var body: some View {
        HStack(spacing: 2) {
            if shared { ProviderIcon(provider: .gemini, size: size) }
            ProviderIcon(provider: provider, size: size)
        }
    }
}
