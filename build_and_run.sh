#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"
chmod +x "$0" "Build & Run.command" 2>/dev/null || true

APP_NAME="AIUsageWatcher"
APP_BUNDLE="dist/${APP_NAME}.app"
CONTENTS_DIR="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"

echo "🔨 [1/3] 正在編譯 ${APP_NAME} (Release)..."
swift build -c release

BIN_PATH="$(swift build -c release --show-bin-path)/${APP_NAME}"
if [[ ! -f "${BIN_PATH}" ]]; then
    echo "❌ 找不到編譯後的執行檔: ${BIN_PATH}"
    exit 1
fi

echo "📦 [2/3] 正在封裝 macOS 應用程式 ${APP_BUNDLE}..."
rm -rf "${APP_BUNDLE}"
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"

cp "${BIN_PATH}" "${MACOS_DIR}/${APP_NAME}"
chmod +x "${MACOS_DIR}/${APP_NAME}"
cp "Info.plist" "${CONTENTS_DIR}/Info.plist"
cp -R "ProviderIcons" "${APP_BUNDLE}/Contents/Resources/"

# Generate native macOS AppIcon.icns using AppKit + iconutil if not cached yet
ICON_CACHE="dist/AppIcon.icns"
if [[ ! -f "${ICON_CACHE}" ]]; then
    ICONSET_DIR="$(mktemp -d)/AppIcon.iconset"
    mkdir -p "${ICONSET_DIR}"
    swift - "${ICONSET_DIR}" << 'SWIFT_ICON' >/dev/null 2>&1 || true
import AppKit
let outDir = CommandLine.arguments[1]
let sizes: [(Int, String)] = [
    (16, "icon_16x16.png"), (32, "icon_16x16@2x.png"),
    (32, "icon_32x32.png"), (64, "icon_32x32@2x.png"),
    (128, "icon_128x128.png"), (256, "icon_128x128@2x.png"),
    (256, "icon_256x256.png"), (512, "icon_256x256@2x.png"),
    (512, "icon_512x512.png"), (1024, "icon_512x512@2x.png")
]
for (px, name) in sizes {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let pad = s * 0.08
    let rect = NSRect(x: pad, y: pad, width: s - pad * 2, height: s - pad * 2)
    let path = NSBezierPath(roundedRect: rect, xRadius: s * 0.22, yRadius: s * 0.22)
    let grad = NSGradient(colors: [
        NSColor(calibratedRed: 0.13, green: 0.15, blue: 0.26, alpha: 1.0),
        NSColor(calibratedRed: 0.24, green: 0.18, blue: 0.45, alpha: 1.0)
    ])!
    grad.draw(in: path, angle: -45)
    if let sym = NSImage(systemSymbolName: "gauge.medium", accessibilityDescription: nil) {
        let cfg = NSImage.SymbolConfiguration(pointSize: s * 0.46, weight: .bold)
            .applying(.init(paletteColors: [NSColor(calibratedRed: 0.35, green: 0.88, blue: 0.68, alpha: 1.0)]))
        if let tinted = sym.withSymbolConfiguration(cfg) {
            let imgSize = tinted.size
            let drawRect = NSRect(
                x: (s - imgSize.width) / 2,
                y: (s - imgSize.height) / 2,
                width: imgSize.width,
                height: imgSize.height
            )
            tinted.draw(in: drawRect)
        }
    }
    NSGraphicsContext.restoreGraphicsState()
    if let png = rep.representation(using: .png, properties: [:]) {
        try? png.write(to: URL(fileURLWithPath: "\(outDir)/\(name)"))
    }
}
SWIFT_ICON
    iconutil -c icns "${ICONSET_DIR}" -o "${ICON_CACHE}" >/dev/null 2>&1 || true
fi

if [[ -f "${ICON_CACHE}" ]]; then
    cp "${ICON_CACHE}" "${RESOURCES_DIR}/AppIcon.icns"
fi

# Ad-hoc codesign so macOS runs the local bundle cleanly
codesign --force --deep --sign - "${APP_BUNDLE}" >/dev/null 2>&1 || true

LAUNCH_TARGET="${APP_BUNDLE}"

# Stop any running instance before replacing or launching
pkill -x "${APP_NAME}" 2>/dev/null || true
sleep 0.3
pkill -9 -x "${APP_NAME}" 2>/dev/null || true
sleep 0.2

# Pass --install to copy into /Applications (or fallback ~/Applications if permission denied)
if [[ "${1:-}" == "--install" ]]; then
    DEST_DIR="/Applications"
    if [[ ! -w "/Applications" ]]; then
        DEST_DIR="${HOME}/Applications"
        mkdir -p "${DEST_DIR}"
    fi
    DEST_APP="${DEST_DIR}/${APP_NAME}.app"
    echo "📲 正在安裝到 ${DEST_APP}..."
    rm -rf "${DEST_APP}"
    cp -R "${APP_BUNDLE}" "${DEST_APP}"
    codesign --force --deep --sign - "${DEST_APP}" >/dev/null 2>&1 || true
    LAUNCH_TARGET="${DEST_APP}"
    echo "✅ 已成功安裝至 ${DEST_APP}（可用 Spotlight 搜尋 AIUsageWatcher 啟動！）"
fi

echo "🚀 [3/3] 正在啟動 ${LAUNCH_TARGET}..."
open "${LAUNCH_TARGET}" --args --show-widget

echo ""
echo "✨ 啟動完成！"
echo "   • 頂部選單列已新增 AI 額度圖示"
echo "   • 桌面已開啟可自由拖曳、縮放的懸浮小視窗"
