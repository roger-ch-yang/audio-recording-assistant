# Audio Recording Assistant

**專案目標**：插著耳機開線上會議、看線上課程時，把「某個 App 的聲音＋我的麥克風」錄成一個檔留存。免費公開給大家下載使用，不收費。

**成熟度**：MVP（核心功能要穩；提供 zip 下載包，沒有 Apple 公證，不做自動更新）

## 規格

| 項目 | 內容 |
|---|---|
| 形式 | 選單列小圖示＋小面板，開機自動開啟（可關） |
| 來源 | 正在跑的 App 擇一，或「全部系統聲音」 |
| 麥克風 | 每次可開關、記住上次選擇；可挑裝置，預設 MacBook 內建麥克風（避免 AirPods 切成通話音質） |
| 輸出 | 兩路 1:1 混成一個 `.m4a`（AAC 96 kbps）→ `~/Documents/Recordings/`，檔名 `2026-11-11 14-30 Teams.m4a` |
| 靜音 | 錄音中可分別把來源、麥克風靜音（只是不錄進檔案，耳機和 Teams 對方聽到的不變）；音量條照跳但變灰；每次錄音都從沒靜音開始；兩邊都靜音時繼續寫空白 |
| 錄音上限 | 30 分鐘～8 小時，每格 30 分鐘，預設 2 小時；剩 5 分鐘通知，到上限自動存檔 |
| 出狀況 | 邊錄邊寫暫存檔，當機後下次開啟自動補存成「（復原）」檔；被錄的 App 關掉就自動停止存檔；錄音中超過 3 秒沒收到聲音（保險機制，例如裝置切換時卡住）就自動重新連接，中斷的空白補靜音、接著寫同一個檔 |
| 不做 | 暫停、自動轉逐字稿、鍵盤快捷鍵、音量比例調整 |

## 開發

- 編譯並安裝到 `/Applications`：`./scripts/build.sh`（只要 Command Line Tools，不需要 Xcode）
- 做下載包：`./scripts/package.sh`，產出 `dist/` 裡的 zip 與 SHA-256。版本號改 `Resources/Info.plist`
- 簽章：`scripts/setup-signing.sh` 會在專用鑰匙圈 `audio-recording-assistant-signing.keychain-db` 建自簽憑證，build 時自動呼叫。鑰匙圈密碼隨機產生，只存在本機的 `~/Library/Application Support/Audio Recording Assistant/signing-password`，不進 repo。發布版要一直用同一張憑證，否則使用者更新後要重新允許權限
- 除錯紀錄：`~/Library/Logs/Audio Recording Assistant.log`
- 自動測試（不用點介面）：
  - 錄 N 秒後存檔並結束：`open -a "/Applications/Audio Recording Assistant.app" --args --selftest 8 --source <bundleID|system> [--mic|--no-mic]`，結果看 log。會改到記住的設定，測完要 `defaults delete local.audio-recording-assistant` 對應的 key
  - 測靜音：加 `--mute app:2-4 --mute mic:3-5`（第 2～4 秒來源靜音、第 3～5 秒麥克風靜音）
  - 模擬錄音卡住：加 `--debug-stall-after 3`（每次連線 3 秒後不再收聲音），測自動重新連接
  - 除錯紀錄會寫下每次預設輸出／輸入、裝置清單的變化，錄音出問題先看這裡
  - 面板截圖：`"/Applications/Audio Recording Assistant.app/Contents/MacOS/AudioRecordingAssistant" --render-panel <資料夾>`（只有淺色可信，深色離屏畫不出背景）；加 `--render-muted` 看兩路靜音的樣子
- 暫存檔：`~/Library/Application Support/Audio Recording Assistant/in-progress/`

## 程式結構

| 檔案 | 負責 |
|---|---|
| `CaptureEngine.swift` | process tap＋私有組合裝置、混音、追蹤新的小幫手程序 |
| `CoreAudioHelpers.swift` | Core Audio 屬性存取、列出 App 來源與麥克風 |
| `RecordingFile.swift` | 暫存檔寫入、轉 m4a、當機復原 |
| `Recorder.swift` | 狀態與設定、開始／停止、上限計時 |
| `PanelView.swift`、`AppDelegate.swift` | 面板與選單列圖示 |
| `IconArt.swift` | 選單列圖示與 App 圖示的共用畫法 |
