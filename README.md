# Audio Recording Assistant

Mac 選單列上的錄音小工具：把**某個 App 的聲音**和**你的麥克風**錄成同一個檔案。適合留存線上會議、線上課程。

*A free macOS menu bar app that records an app's audio and your microphone into one file. The interface is in Traditional Chinese.*

<img src="docs/screenshot-1.0.png" width="416" alt="Audio Recording Assistant 的錄音面板">

## 功能

- 只錄一個 App，或錄全部系統聲音
- 可選擇要不要一起錄麥克風，錄音中兩邊可以分別靜音
- 戴耳機也錄得到對方的聲音，不用另外安裝虛擬音效卡
- 存成 `.m4a`，一小時約 43 MB，放在「文件」裡的 `Recordings` 資料夾
- 可設錄音上限（30 分鐘～8 小時），時間到自動存檔
- 錄音中 App 意外關閉，下次打開會自動補存
- 不連網、不上傳，錄音只留在你的 Mac 上

## 系統需求

- macOS 26 以上
- Apple 晶片（M1 之後）的 Mac，不支援 Intel

## 安裝

1. 到 [Releases](../../releases/latest) 下載 `AudioRecordingAssistant-版本號.zip`，點兩下解壓縮。
2. 把 **Audio Recording Assistant** 拖進「應用程式」資料夾。
3. 點兩下打開。macOS 會擋下來，先把警告關掉（**不要**選「丟到垃圾桶」）。
4. 打開「系統設定 › 隱私權與安全性」，往下捲，在這個 App 的訊息旁按「強制打開」，再輸入密碼確認。

第 3、4 步只有第一次需要。

**為什麼會被擋？** 這是免費分享的工具，我沒有付費加入 Apple 開發者計畫，所以 App 沒有經過 Apple 公證。如果你不放心，可以看這裡的原始碼、自己編譯，或不要安裝。

## 使用

1. 點選單列上的圖示，選擇錄製來源和麥克風。
2. 按「開始錄音」。第一次會詢問錄製系統聲音和麥克風的權限，請選允許。
3. 錄完按「停止並存檔」。

- App 預設會在開機時自動開啟，可以在面板裡關掉。
- 錄音中的暫存檔約 690 MB／小時，存檔後會自動刪除，錄長時間前請確認硬碟空間。
- 第一次使用，建議先試錄一小段，確認兩邊的聲音都有錄到，再用在重要的場合。

## 錄音前請先取得同意

各地法律對錄下他人談話的規定不同。錄會議或通話前，請先告知並取得在場所有人的同意，課程內容也請遵守平台和講師的規定。使用者需自行負責。

## 自己編譯

需要 macOS 26 以上和 Command Line Tools（`xcode-select --install`），不需要 Xcode。

```bash
./scripts/build.sh      # 編譯並安裝到「應用程式」
./scripts/package.sh    # 只做出 zip 下載包，放在 dist/
```

第一次編譯會在你的電腦上建立一張自簽憑證，讓重新編譯後不必再次允許權限。

設計上的取捨寫在 [`memory/adr.md`](memory/adr.md)，程式結構寫在 [`CLAUDE.md`](CLAUDE.md)。

## 維護

這是我做給自己用、順手分享的工具，不保證持續更新或回覆問題。歡迎自由修改。

## 授權

[MIT](LICENSE)
