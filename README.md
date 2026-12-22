# AI Usage Watcher

在 Mac 選單列查看哪個 AI 的額度最吃緊，或把剩餘比例與重置倒數釘在桌面上。支援 **Claude、ChatGPT、Gemini、Antigravity 和 Grok**。

A native macOS menu bar app and floating widget for tracking AI usage quotas and reset times.

**macOS 13+** · Apple Silicon 與 Intel 通用版 · [下載最新版本](https://github.com/Kamiyu94/AI-usage-watcher/releases/latest) · [查看所有版本](https://github.com/Kamiyu94/AI-usage-watcher/releases)

## v1.0.1 更新

五個平台改用隨 App 安裝的品牌圖示。懸浮窗會配合卡片內容調整高度，減少最後一張卡片下方的空白。Gemini 和 Antigravity 共用同一組額度時只顯示一次。隱藏 Antigravity 後，連動的 Gemini 仍會在每次同步時重新查詢。

[下載 DMG](https://github.com/Kamiyu94/AI-usage-watcher/releases/download/v1.0.1/AIUsageWatcher-v1.0.1-macOS.dmg) · [下載 ZIP](https://github.com/Kamiyu94/AI-usage-watcher/releases/download/v1.0.1/AIUsageWatcher-v1.0.1-macOS.zip) · [發行說明與 SHA-256](https://github.com/Kamiyu94/AI-usage-watcher/releases/tag/v1.0.1)

| 詳細卡片 · 共用額度 | 精簡圓環 · 獨立額度 |
| :---: | :---: |
| <img src="docs/images/shared.png" width="296" alt="詳細模式將 Gemini 和 Antigravity 合併為一張卡片"> | <img src="docs/images/compact.png" width="296" alt="獨立來源的五個平台各自顯示一個額度圓環"> |

兩張預覽使用不同的模擬資料情境。是否合併取決於額度來源，切換顯示模式不會改變計算方式。

## 日常使用

- **選單列摘要**會顯示已啟用平台中剩餘比例最低的主要額度。例如 `CL 18%` 代表 Claude 還剩 18%。點開就能比較其他平台，不占用 Dock。
- **毛玻璃懸浮窗**可拖曳、自由縮放、置頂釘選，並跨桌面顯示。透明度可調至 45%～100%。手動拉大後，可在標題列按右鍵選「讓視窗符合內容高度」，保留寬度並收起多餘空間。
- **兩種顯示模式**可隨時切換。用精簡圓環快速掃過各平台，展開詳細卡片查看額度與重置倒數。
- **自訂平台**只需在懸浮窗標題列按右鍵，選「顯示 / 隱藏 AI 平台」，保留至少一個平台。
- **開機自動啟動**可在安裝至 `/Applications` 後，前往「外觀與視窗」勾選「登入 Mac 時自動啟動」。

## 安裝

### 從 GitHub Releases 下載

若已安裝舊版，先從選單列點「結束」，再用新版覆蓋「應用程式」中的 App。原有的本機設定會保留。

1. 開啟 [Releases](https://github.com/Kamiyu94/AI-usage-watcher/releases/latest)，在 **Assets** 下載檔名以 `-macOS.dmg` 結尾的安裝映像檔。
2. 打開 DMG，把 `AIUsageWatcher.app` 拖進旁邊的「Applications」。若下載 ZIP，請先解壓縮，再將 App 移到 `/Applications`。
3. 從「應用程式」打開 App，點選單列的儀表圖示。首次啟動會嘗試同步，可能出現 Claude Code 鑰匙圈授權提示。

#### 首次開啟與 Gatekeeper

本版使用本機臨時簽署（ad hoc），未經 Apple 公證。若 macOS 無法驗證開發者，請先核對下載來源與該版本發行說明中的 SHA-256。確認信任後，可依 [Apple 的首次開啟說明](https://support.apple.com/zh-tw/102445) 到「系統設定」→「隱私權與安全性」選擇「強制打開」。

如需透過終端機移除下載隔離標籤，請先確認 App 已放入 `/Applications`。下列指令會遞迴清除該 App 的所有延伸屬性，然後啟動 App。

```bash
xattr -cr /Applications/AIUsageWatcher.app && open /Applications/AIUsageWatcher.app
```

若檔案雜湊不符、系統提示已損毀或含有惡意軟體，請停止安裝。

### 從原始碼編譯

先安裝含 Swift 5.9 以上版本的 Xcode 或 Command Line Tools。專案使用 Swift Package Manager，無第三方套件依賴。

```bash
git clone https://github.com/Kamiyu94/AI-usage-watcher.git
cd AI-usage-watcher
bash build_and_run.sh --install
```

腳本會編譯 Release 版本，結束執行中的舊版，安裝後開啟懸浮窗。若無法寫入 `/Applications`，會改裝到 `~/Applications`。只想試跑可執行 `bash build_and_run.sh`，直接從 `dist/` 啟動。

## 額度如何更新

預設在啟動時同步，之後每 10 分鐘更新一次。可在「外觀與視窗」調整為每 5、10、15、30 或 60 分鐘，或隨時按重新整理。倒數會在本機持續更新。

| 平台 | 自動同步來源 | 可用的替代方式 |
| --- | --- | --- |
| Claude | Claude Code 的 `~/.claude/.credentials.json`，也可允許讀取 macOS 鑰匙圈 | 內建 WebKit 登入或 Cookie |
| ChatGPT | Codex 的 `~/.codex/auth.json` | 內建 WebKit 登入或 Cookie |
| Gemini | Gemini CLI 的 `~/.gemini/oauth_creds.json` | 可連動 Antigravity 回傳的 Gemini 額度群組 |
| Antigravity | 執行 `agy usage --json`，讀取短期、每週與模型群組額度 | 手動計數 |
| Grok | Grok CLI 的 `~/.grok/auth.json`，查詢 CLI 額度 | 內建 WebKit 登入或 Cookie，查詢網頁模型限制 |

### Gemini 和 Antigravity 何時會合併？

| 顯示方式 | 代表的資料來源 |
| --- | --- |
| **Gemini + AGY** | 兩個平台都開啟自動同步，Gemini 連動到 Antigravity（AGY）的同一組主要與次要額度。展開選單列卡片仍能查看 AGY 的其他模型群組。 |
| **Gemini · AGY** | Gemini 的資料來自 AGY，但沒有合併顯示。例如已隱藏 AGY，或 AGY 的主要額度屬於另一個群組。 |
| **Gemini** 和 **Antigravity** 各自顯示 | 使用獨立 Gemini CLI 或手動追蹤時，即使剩餘百分比剛好相同，仍會分開顯示。 |

可在「各 AI 額度設定」切換「Gemini CLI 無法同步時，使用 Antigravity 的 Gemini 額度」。

### 同步與手動追蹤

**同步失敗時**，先到「自動同步與診斷」查看登入狀態。不同方案、CLI 與網頁版可能使用各自的額度，平台介面變更也可能暫時中斷同步。請以平台官方顯示為準。

**手動追蹤**適用於五個平台。在「各 AI 額度設定」關閉該平台的「優先嘗試自動同步」，設定上限與重置週期，再按 `+1` 記次或用滑桿校正。倒數結束後，手動額度會恢復到 100%。

## 登入資料與隱私

- 啟用自動同步後，App 會使用本機登入狀態向對應服務查詢額度。Claude Code 鑰匙圈查詢預設開啟，可在「外觀與視窗」調整。Grok CLI 登入逾期時，App 可能更新原本的登入檔。
- 建議優先使用 CLI 或內建 WebKit 登入。**手動貼上的 Cookie 會以明文保存在本機設定檔** `~/Library/Application Support/AIUsageWatcher/quota_state_v1.json`。可在連線視窗選擇「清除已儲存 Cookie」。
- 回報問題時，請勿附上設定檔、登入檔、Cookie、Token 或含登入資訊的截圖。

## 圖示來源

平台圖示取自 [Lobe Icons](https://github.com/lobehub/lobe-icons) 的 `@lobehub/icons-static-png@2.13.0`（[MIT 授權](ProviderIcons/LICENSE.txt)），隨 App 提供。各品牌商標屬於其各自所有人。
