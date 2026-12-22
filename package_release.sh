#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"
chmod +x "$0" 2>/dev/null || true

APP_NAME="AIUsageWatcher"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Info.plist)"
STAGING_DIR="dist/dmg_staging"
APP_BUNDLE="dist/${APP_NAME}.app"
ZIP_OUT="dist/${APP_NAME}-v${VERSION}-macOS.zip"
DMG_OUT="dist/${APP_NAME}-v${VERSION}-macOS.dmg"

echo "🔨 [1/4] 正在編譯 Universal Binary (Apple Silicon + Intel)..."
if swift build -c release --arch arm64 --arch x86_64 >/dev/null 2>&1; then
    BIN_PATH="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/${APP_NAME}"
    echo "   ✅ 成功編譯 Universal Binary (arm64 + x86_64)"
else
    echo "   ℹ️ 本機工具鏈僅啟用單一架構，改用原生架構編譯..."
    swift build -c release
    BIN_PATH="$(swift build -c release --show-bin-path)/${APP_NAME}"
fi

echo "📦 [2/4] 正在封裝 ${APP_BUNDLE}..."
rm -rf "${APP_BUNDLE}" "${STAGING_DIR}" "${ZIP_OUT}" "${DMG_OUT}"
mkdir -p "${APP_BUNDLE}/Contents/MacOS" "${APP_BUNDLE}/Contents/Resources"

cp "${BIN_PATH}" "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"
chmod +x "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"
cp "Info.plist" "${APP_BUNDLE}/Contents/Info.plist"
cp -R "ProviderIcons" "${APP_BUNDLE}/Contents/Resources/"

if [[ -f "dist/AppIcon.icns" ]]; then
    cp "dist/AppIcon.icns" "${APP_BUNDLE}/Contents/Resources/AppIcon.icns"
fi

# Remove Swift debug paths before signing the distribution copy.
EXECUTABLE="${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"
xcrun strip -S "${EXECUTABLE}"
if LC_ALL=C grep -aEq '/Users/|/private/var/folders/|/Volumes/' "${EXECUTABLE}"; then
    echo "Release binary still contains local build paths." >&2
    exit 1
fi

codesign --force --deep --sign - "${APP_BUNDLE}"
codesign --verify --deep --strict "${APP_BUNDLE}"

echo "🗜️ [3/4] 正在產生 ZIP 壓縮包 (${ZIP_OUT})..."
ditto -c -k --norsrc --noextattr --noacl --keepParent "${APP_BUNDLE}" "${ZIP_OUT}"

echo "💿 [4/4] 正在產生 DMG 安裝映像檔 (${DMG_OUT})..."
mkdir -p "${STAGING_DIR}"
cp -R "${APP_BUNDLE}" "${STAGING_DIR}/${APP_NAME}.app"
ln -s /Applications "${STAGING_DIR}/Applications"

cat > "${STAGING_DIR}/首次開啟說明 (必讀).txt" << 'EOF'
AI Usage Watcher 安裝與首次開啟說明
=====================================

1. 將「AIUsageWatcher.app」拖曳到旁邊的「Applications」資料夾。

2. 本版採用 ad hoc 簽署，未經 Apple 公證。請先比對 GitHub Release 上的 SHA-256。
   如有損毀或惡意軟體警告，或雜湊不符，請停止安裝。
   如果 macOS 無法驗證開發者，且你已確認信任下載來源，可在嘗試開啟後，
   到「系統設定」→「隱私權與安全性」選擇「強制打開」。
   Apple 說明 https://support.apple.com/zh-tw/102445

3. 開啟後可在懸浮視窗標題列「按右鍵 → 顯示 / 隱藏 AI 平台」，
   自由勾選你有在使用的 AI（Claude / ChatGPT / Gemini / Antigravity / Grok）！
EOF

hdiutil create \
    -volname "AI Usage Watcher" \
    -srcfolder "${STAGING_DIR}" \
    -ov \
    -format UDZO \
    "${DMG_OUT}" >/dev/null

rm -rf "${STAGING_DIR}"

echo ""
echo "🎉 打包完成！你可以直接把以下任一檔案傳給朋友或放到 GitHub Releases："
echo "   • DMG 安裝檔: $(pwd)/${DMG_OUT}"
echo "   • ZIP 壓縮檔: $(pwd)/${ZIP_OUT}"
