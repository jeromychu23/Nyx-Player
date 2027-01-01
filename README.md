# Nyx Player

Apple Silicon Mac 上的輕量級 Android 多裝置管理器，以原生 SwiftUI、Metal 零拷貝串流與 Go Bridge 驅動本機 Android SDK Google Play ARM64 映像。

![Nyx Player 管理器](Docs/Images/manager.png)

## 重點特色

- **原生硬體加速與低耗電**：Metal + MoltenVK 渲染、MMAP 零拷貝畫面傳輸；背景自動降幀至 5 FPS，最小化暫停串流（0 FPS）。
- **多裝置與平板／手機切換**：可同時建立、複製與啟動多台獨立 64 GiB Google Play 裝置，在「裝置設定」切換平板與手機模式並保留原資料；切換規格時自動重設殘留的 Android 螢幕與 DPI 覆寫。
- **遊戲操控與中文輸入**：支援鍵盤與 `GCExtendedGamepad` 手把映射、觸控板捏合／Option 拖曳縮放、Mac 中文輸入法組字貼上與 ⌘C 同步。
- **快速啟動、空間管理與 App 內更新**：支援 Quick Boot 快照恢復、離線 QCOW2 磁碟壓縮整理，以及 Sparkle 2 EdDSA 簽署的 App 內下載、安裝與重新啟動。

## 安裝方式

### 從現有版本更新

v1.3.0 與更早版本需再用 DMG 安裝一次 v1.3.1 或更新版。之後，在「Nyx Player → 檢查更新…」選擇「立即更新」，依照 Sparkle 視窗提示安裝並重新啟動。請先儲存遊戲進度。更新會關閉執行中的 Android 裝置，保留裝置資料。若正在整理磁碟，請等作業結束再更新。

請從「應用程式」開啟 Nyx Player。若更新驗證失敗，請保留現有版本，改由 [GitHub Releases](https://github.com/jeromychu23/Nyx-Player/releases) 查閱發行狀態。

### 1. 下載 DMG（推薦）

前往 [GitHub Releases](https://github.com/jeromychu23/Nyx-Player/releases) 下載最新版 `Nyx-Player-<version>-arm64.dmg`，打開後將 `Nyx Player.app` 拖進 `Applications` 資料夾。

> **首次開啟提示（macOS 安全性與隱私）**：本 App 目前採用本機 ad-hoc 簽章（尚未通過 Apple 公證）。首次開啟若出現「無法驗證開發者」或「已損毀」提示，請至 **「系統設定 → 隱私權與安全性」** 最下方點選 **「強制打開」／「仍要打開」**，或在終端機執行：
> ```sh
> xattr -cr "/Applications/Nyx Player.app"
> ```

### 2. 安裝 Android SDK 環境（首次啟動引導）

Nyx Player 不內含 Google 系統映像。若本機尚未安裝 Android SDK，首次開啟 App 或點擊啟動裝置時會自動彈出 **Android SDK 安裝引導視窗**，即時檢查缺漏元件並提供一鍵複製指令、開啟終端機與重新檢查。也可手動執行以下 CLI 安裝（需 Apple Silicon arm64、macOS 14 以上）：

```sh
# 方式 A：使用 Homebrew 安裝 command-line tools（或直接用 Android Studio SDK Manager）
brew install --cask android-commandlinetools

export ANDROID_HOME="$HOME/Library/Android/sdk"
mkdir -p "$ANDROID_HOME"

# 安裝 Emulator、Platform-Tools 與 Google Play ARM64 系統映像
sdkmanager --sdk_root="$ANDROID_HOME" \
  "platform-tools" \
  "emulator" \
  "system-images;android-37.0;google_apis_playstore;arm64-v8a"
```

### 3. 從原始碼建置 CLI

需要 Swift 5.10+、Go 1.24+、JDK 17+（預設使用 Android Studio JBR，或透過 `JAVA_HOME` 指定本機 JDK）與已安裝的 Android SDK Build Tools / Platform：

```sh
git clone https://github.com/jeromychu23/Nyx-Player.git
cd Nyx-Player

# 建置本機 App（輸出至 dist/Nyx Player.app）
Scripts/build.sh

# 本機試打包到 dist/dry-run，不會覆蓋正式更新檔
Scripts/release.sh --dry-run

# 以臨時測試 App 驗證簽章、安裝與重新啟動
Scripts/test-sparkle.sh

# 執行核心測試與 Bridge 測試
Scripts/test-core.sh
go -C Bridge test -race -count=1 ./...
```

### 發布 App 內更新

1. 在 `Scripts/Info.plist` 遞增 `CFBundleVersion`，並同步更新 `CFBundleShortVersionString`。後者要與 GitHub 的 `v<版本>` 標籤一致。
2. 在持有 Nyx 更新簽章私鑰的 Mac 執行 `Scripts/release.sh`。發行腳本會比對 Keychain 帳戶 `local.nyx.player` 與 App 的 `SUPublicEDKey`，產生並驗證已簽署的 ZIP 和 `appcast.xml`。請妥善備份金鑰，勿將私鑰加入 Git 或發行檔。更換建置機時需先移轉同一把金鑰。
3. 在 GitHub 建立草稿 Release，將同次建置的 `dist/appcast.xml`、`Nyx-Player-<版本>-arm64.zip`、`.dmg`、`.sha256` 全部上傳，再發布為最新正式版。請勿重新壓縮 ZIP 或修改已簽署的 XML。DMG 供首次安裝和舊版使用。
4. 確認 [最新更新清單](https://github.com/jeromychu23/Nyx-Player/releases/latest/download/appcast.xml) 可下載，並從前一版執行更新。Sparkle 更新簽章與 Apple Developer ID 簽章及公證分開處理。

## 簡易 Demo

1. 開啟 **Nyx Player.app**，點選右側 **▶** 或雙擊裝置啟動（首次啟動會自動建立 `Nyx_Tablet` 與 Nyx 桌面，桌面固定顯示 Google Play、Chrome 與 Android 設定）。
2. 按 **⌘P** 開啟 Google Play。按 **⌘F** 可搜尋名稱，或貼上 Google Play 商品網址，直接在這台 Android 的商店開啟指定版本。
3. 按 **⌘N** 或右上角 **＋** 新增多台獨立裝置；按 **⌘,** 在裝置設定切換平板／手機模式，或調整解析度、幀率、快速啟動與整理磁碟。

### 平板與手機模式、Android 設定

在「裝置設定 → 裝置」可切換 **平板**（預設橫向 2560 × 1440，一般模式對齊 1600 × 900、225 DPI）與 **手機**（預設直向 1440 × 2560，一般模式對齊 900 × 1600、300 DPI），與「顯示」的螢幕尺寸預設同步。變更後儲存並重新開機即可套用，原裝置的 App 與資料會保留，重開視窗也會自動調整為新的比例。

每次變更平板／手機模式、解析度或開關「高畫質適配」（以及既有裝置升級後首次開機）時，Nyx 會自動清除 Android 內殘留的 `wm size` 與 `wm density` 覆寫，避免舊 DPI 覆寫把平板壓成擁擠的手機版面；若螢幕規格未變更，在 Android 系統內手動調整的顯示大小仍會保留。

Android 系統設定（Settings）已固定於模擬器桌面，與 Google Play、Chrome 並列，可直接點選開啟。

### 選擇 Android 版本

新增手機或平板時，在「系統版本」選擇已安裝的 Google Play ARM64 映像。自動模式沿用原本的映像選擇方式。指定 Android 15（API 35）會使用 ANGLE + MoltenVK，指定 Android 17（API 37.0）會使用 ANGLE + KosmicKrisp。兩種指定版本都預設關閉快速啟動。切換版本請建立另一台裝置，原機資料會保留。

既有 Android 17 裝置若在 Play 商店看不到《SD 鋼彈 G 世代 永恆》，可在「效能」選擇 ANGLE + KosmicKrisp，取消快速啟動後關機重開。若戰鬥出現綠色貼圖，可試 ANGLE + MoltenVK。按 ⌘F 可搜尋名稱或貼上 Google Play 商品連結，商店仍會檢查帳號地區與裝置資格。

![Google Play 畫面](Docs/Images/play.png)

| 快捷鍵 | 動作 |
| --- | --- |
| `⌘N` | 新增裝置 |
| `⌘P` / `⌘F` | 開啟 / 搜尋 Google Play |
| `⌘1` / `⌘0` | Android 桌面 / 顯示管理器 |
| `⌘,` | 裝置設定 |
| `⌥K` | 切換鍵盤與手把映射 |
| `⌃⌥P` | 老闆鍵（需於「全域」啟用） |
| `Esc` / 右鍵 | Android 返回 |

## 進階文件

遇到需要 OpenGL ES 3.1 的遊戲、戰鬥綠色色塊或 Chrome 啟動閃退，可參考[《SD 鋼彈 G 世代 永恆》國際版實測與設定](Docs/Verification.md#molten-apps)。

完整設定說明、驗證紀錄與架構文件見 [Docs/SUMMARY.md](Docs/SUMMARY.md)。
