# AI Usage Watcher

在 Mac 選單列查看哪個 AI 的額度最吃緊，或把剩餘比例與重置倒數釘在桌面上。支援 **Claude、ChatGPT、Gemini、Antigravity 和 Grok**。

A native macOS menu bar app and floating widget for tracking AI usage quotas and reset times.

**macOS 13+** · Apple Silicon 與 Intel 通用版 · [下載最新版本](https://github.com/Kamiyu94/AI-usage-watcher/releases/latest) · [查看所有版本](https://github.com/Kamiyu94/AI-usage-watcher/releases)

**下載 v1.2.1**　[DMG 安裝檔](https://github.com/Kamiyu94/AI-usage-watcher/releases/download/v1.2.1/AIUsageWatcher-v1.2.1-macOS.dmg) · [ZIP 壓縮檔](https://github.com/Kamiyu94/AI-usage-watcher/releases/download/v1.2.1/AIUsageWatcher-v1.2.1-macOS.zip) · [SHA-256 校驗碼](https://github.com/Kamiyu94/AI-usage-watcher/releases/download/v1.2.1/SHA256SUMS.txt)

## 縱向圓環與懸停詳情

把浮窗放在螢幕邊緣，點圖釘旁的 **→←** 就能收成 56 pt 寬的直列。每個圓環顯示一個帳號的剩餘比例。滑鼠移到圖示上，旁邊會顯示該帳號的額度與重置倒數，移開即收起。

| 縱向圓環 | 懸停在 Claude 上時 |
| :---: | :--- |
| <img src="docs/images/vertical.png" width="56" alt="四個平台的縱向額度圓環"> | <img src="docs/images/hover.png" width="312" alt="Claude 工作帳號的短期及每週額度與重置倒數"><br><br>拖曳頂部短線移動浮窗。<br>點頂部 **↻** 立即同步所有額度。<br>點底部 **↔** 回到原來的詳細卡片或橫向圓環。<br>按右鍵可同步、置頂或開啟設定。 |

## 同一個平台，追蹤多個帳號

同一個平台可以同時顯示多個帳號。每張卡片分別記錄額度、重置時間、登入狀態和同步錯誤。點選平台標題可收合群組，選單列仍會計算收合群組內的帳號。開啟「同平台剩餘額度由高到低」可優先看到比較充裕的帳號。

| 詳細卡片 | 精簡圓環 |
| :---: | :---: |
| <img src="docs/images/claude-accounts.png" width="320" alt="三個 Claude 帳號的短期和每週額度"> | <img src="docs/images/claude-compact.png" width="320" alt="三個帳號各有自己的額度圓環與名稱"> |

以上畫面使用模擬資料。App 僅供查看額度，不會代替你切換工作中的帳號。

### 設定三個 Claude 帳號

1. 開啟設定 →「帳號與額度」。在左側選擇 Claude 的預設帳號，改名為「工作」。原本的 Claude Code 或網頁登入可以繼續使用。
2. 按左下角「新增帳號」→ Claude，命名為「開發」。按「登入帳號」，在獨立視窗登入第二個帳號，核對身份後點「已完成登入，立即同步」。
3. 再新增一次，將第三個帳號命名為「個人」。請確認三張卡片各自的帳號和重置倒數。名稱由你自訂，App 不會驗證三次登入是否選了不同的帳號。
4. 可各自調整「啟用顯示」與「優先嘗試自動同步」。隱藏的帳號不參加定時更新。移除額外帳號會清除其本機資料，預設帳號可隱藏。

### 額外帳號的登入方式

| 平台 | 新增帳號如何同步 |
| --- | --- |
| Claude、ChatGPT、Grok | 每個帳號使用獨立的 [WebKit 網站資料儲存區](https://developer.apple.com/documentation/webkit/wkwebsitedatastore)。macOS 14 以上會保留登入環境，macOS 13 重開 App 後需重新登入。額外帳號不會回退到本機預設 CLI。 |
| Gemini | 選「Google 登入」，透過該帳號獨立的 [Antigravity CLI](https://antigravity.google/docs/cli/commands/usage/) 讀取 Gemini 群組。沒有該群組時會提示，仍可手動追蹤。這項數值不代表所有 Gemini 網頁版方案。 |
| Antigravity | 選「Google 登入」，使用已安裝且支援 `agy login --status` 和 `agy usage --json` 的 CLI。每個額外帳號都有獨立工作目錄，請在瀏覽器確認選擇的帳號。 |

若提供者拒絕內嵌登入或授權已過期，請重新登入或使用手動模式。同步失敗時會保留上次數值並顯示警告，失敗的卡片不參與最低額度摘要。

## 日常使用

- **選單列摘要**會顯示已啟用平台中剩餘比例最低的主要額度。例如 `CL 18%` 代表 Claude 還剩 18%。點開就能比較其他平台，不占用 Dock。
- **毛玻璃懸浮窗**可拖曳、自由縮放、置頂釘選，並跨桌面顯示。固定使用深色毛玻璃，深色底層不透明度可調至 45%～100%，文字、圖示與額度指示不受滑桿影響。手動拉大後，可在標題列按右鍵選「讓視窗符合內容高度」，保留寬度並收起多餘空間。
- **三種顯示模式**可隨時切換。展開後用上下箭頭切換詳細卡片與橫向圓環，用向內的左右箭頭收合為縱向圓環。
- **自訂平台**只需在懸浮窗標題列按右鍵，選「顯示 / 隱藏 AI 平台與帳號」，保留至少一個平台。
- **開機自動啟動**可在安裝至 `/Applications` 後，前往「外觀與視窗」勾選「登入 Mac 時自動啟動」。

## 安裝

### 從 GitHub Releases 下載

若已安裝舊版，先從選單列點「結束」，再用新版覆蓋「應用程式」中的 App。原有的本機設定會保留。

1. 開啟 [Releases](https://github.com/Kamiyu94/AI-usage-watcher/releases/latest)，在 **Assets** 下載檔名以 `-macOS.dmg` 結尾的安裝映像檔。
2. 打開 DMG，把 `AIUsageWatcher.app` 拖進旁邊的「Applications」。若下載 ZIP，請先解壓縮，再將 App 移到 `/Applications`。
3. 從「應用程式」打開 App，點選單列的儀表圖示。首次啟動會嘗試同步，可能出現 Claude Code 鑰匙圈授權提示。

#### 首次開啟與 Gatekeeper

本版使用本機臨時簽署（ad hoc），未經 Apple 公證。若 macOS 無法驗證開發者，請先核對下載來源與該版本發行說明中的 SHA-256。確認信任後，可依 [Apple 的首次開啟說明](https://support.apple.com/zh-tw/102445) 到「系統設定」→「隱私權與安全性」選擇「強制打開」。

若檔案雜湊不符、系統提示已損毀或含有惡意軟體，請停止安裝。

### 從原始碼編譯

先安裝含 Swift 5.9 以上版本的 Xcode 或 Command Line Tools。專案使用 Swift Package Manager，無第三方套件依賴。

```bash
git clone https://github.com/Kamiyu94/AI-usage-watcher.git
cd AI-usage-watcher
bash build_and_run.sh --install
```

腳本會編譯 Release 版本，結束執行中的舊版，安裝後開啟懸浮窗。若無法寫入 `/Applications`，會改裝到 `~/Applications`。只想試跑可執行 `bash build_and_run.sh`，直接從 `dist/` 啟動。

可用 `bash Tests/run.sh --webkit` 在暫存目錄跑離線測試。測試使用模擬回應與記憶體鑰匙圈，不會修改日常帳號或要求登入。

## 預設帳號如何更新

預設在啟動時同步，之後每 10 分鐘更新一次。可在「外觀與視窗」調整為每 5、10、15、30 或 60 分鐘，或隨時按重新整理。倒數會在本機持續更新。

| 平台 | 自動同步來源 | 可用的替代方式 |
| --- | --- | --- |
| Claude | Claude Code 的 `~/.claude/.credentials.json`，也可允許讀取 macOS 鑰匙圈 | 內建 WebKit 登入或 Cookie |
| ChatGPT | Codex 的 `~/.codex/auth.json` | 內建 WebKit 登入或 Cookie |
| Gemini | 預設讀取 Antigravity 的 Gemini 額度群組 | 關閉連動時才使用舊版 Gemini CLI 的 OAuth 憑證 |
| Antigravity | 執行 `agy usage --json`，讀取短期、每週與模型群組額度 | 手動計數 |
| Grok | Grok CLI 的 `~/.grok/auth.json`，查詢 CLI 額度 | 內建 WebKit 登入或 Cookie，查詢網頁模型限制 |

### Gemini 和 Antigravity 何時會合併？

僅預設帳號參與跨平台合併。不同帳號的群組編號或百分比相同也會分開顯示。

| 顯示方式 | 代表的資料來源 |
| --- | --- |
| **Gemini + AGY** | 兩個平台都開啟自動同步，Gemini 連動到 Antigravity（AGY）的同一組主要與次要額度。展開選單列卡片仍能查看 AGY 的其他模型群組。 |
| **Gemini · AGY** | Gemini 的資料來自 AGY，但沒有合併顯示。例如已隱藏 AGY，或 AGY 的主要額度屬於另一個群組。 |
| **Gemini** 和 **Antigravity** 各自顯示 | 使用獨立 Gemini CLI 或手動追蹤時，即使剩餘百分比剛好相同，仍會分開顯示。 |

主帳號查詢 Antigravity 時，每次額度指令最多等 20 秒。遇到逾時或程序異常會等 3 秒、10 秒各重試一次。若仍失敗，橘色數字代表上次成功的額度，移到圖示上可查看時間與原因。沒有可用紀錄時顯示驚嘆號，確認登入失效時顯示紅色驚嘆號。

可在「帳號與額度」切換「使用 Antigravity 的 Gemini 額度（關閉則使用 Gemini CLI）」。

### 同步與手動追蹤

**同步失敗時**，先到「自動同步與診斷」查看登入狀態。不同方案、CLI 與網頁版可能使用各自的額度，平台介面變更也可能暫時中斷同步。請以平台官方顯示為準。

**手動追蹤**適用於五個平台。在「帳號與額度」關閉該平台的「優先嘗試自動同步」，設定上限與重置週期，再按 `+1` 記次或用滑桿校正。倒數結束後，手動額度會恢復到 100%。

## 登入資料與隱私

- 啟用自動同步後，App 會使用本機登入狀態向對應服務查詢額度。Claude Code 鑰匙圈查詢預設開啟，可在「外觀與視窗」調整。Grok CLI 登入逾期時，App 可能更新原本的登入檔。
- 首次升級將 `~/Library/Application Support/AIUsageWatcher/quota_state_v1.json` 的設定及額度帶入 `quota_state_v2.json`。原檔保留供回復，兩份檔案此後各自更新。讀取失敗會停止儲存，避免覆蓋原本的資料。
- 原本手動輸入的 Cookie 會移入本機鑰匙圈，新版 JSON 不保存 Cookie。**舊版檔案仍可能有明文資料**，請勿分享。瀏覽器登入由 WebKit 保存，Google 額外帳號使用各自的 CLI 登入目錄。
- 回報問題時，請勿附上設定檔、登入檔、Cookie、Token 或含登入資訊的截圖。

## 圖示來源

平台圖示取自 [Lobe Icons](https://github.com/lobehub/lobe-icons) 的 `@lobehub/icons-static-png@2.13.0`（[MIT 授權](ProviderIcons/LICENSE.txt)），隨 App 提供。各品牌商標屬於其各自所有人。
