// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "AIUsageWatcher",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "AIUsageWatcher", targets: ["AIUsageWatcher"])
    ],
    targets: [
        .executableTarget(
            name: "AIUsageWatcher",
            path: "Sources/AIUsageWatcher"
        )
    ]
)
