<p align="center">
  <img src="Assets/AppIcon.png" alt="Nyx Player" width="120" />
</p>

<h1 align="center">Nyx Player</h1>

<p align="center">
  Apple Silicon Mac 上的輕量級 Android 多裝置模擬器<br />
  原生 SwiftUI · Metal 零拷貝串流 · 本機 Google Play ARM64
</p>

<p align="center">
  <a href="https://github.com/jeromychu23/Nyx-Player/releases/latest">下載最新版</a> ·
  <a href="#安裝方式">安裝方式</a> ·
  <a href="#快速上手">快速上手</a> ·
  <a href="Docs/SUMMARY.md">進階文件</a>
</p>

<p align="center">
  <img src="Docs/Images/manager.png" alt="Nyx Player 管理器" width="680" />
</p>

## 特色

- **硬體加速與低耗電**：Metal 渲染與 MMAP 零拷貝串流，背景自動降幀至 5 FPS，最小化暫停串流並休眠客體。
- **平板／手機與多開管理**：支援同時建立、複製與啟動多台獨立 64 GiB 裝置，並在「裝置設定」隨時切換平板與手機模式。
- **遊戲操控與中文輸入**：內建鍵盤與手把映射、觸控板捏合／Option 拖曳縮放、Mac 中文組字輸入與 ⌘C 剪貼簿同步。
- **頁面捲動**：用觸控板兩指或滑鼠滾輪直接捲動，無須按住按鍵。
- **快速啟動與 App 內更新**：支援 Quick Boot 快照恢復、離線磁碟空間整理，以及 App 內簽署自動更新。

## 安裝方式

需要 **Apple Silicon（arm64）** 與 **macOS 14.0 以上**。

### 1. 下載安裝

前往 [GitHub Releases](https://github.com/jeromychu23/Nyx-Player/releases/latest) 下載 `Nyx-Player-<version>-arm64.dmg`，將 **Nyx Player.app** 拖入「應用程式」資料夾。之後可直接在選單列「Nyx Player → 檢查更新…」完成 App 內更新。

> **首次開啟提示**：本 App 採本機 ad-hoc 簽章，未經 Apple 公證。若系統阻擋開啟，請至「系統設定 → 隱私權與安全性」點選「仍要打開」，或在終端機執行：
> ```sh
> xattr -cr "/Applications/Nyx Player.app"
> ```

### 2. 安裝 Android SDK

Nyx Player 使用本機官方 Google Play ARM64 系統映像。首次啟動時會彈出引導視窗協助檢查與安裝，也可直接用終端機安裝：

```sh
brew install --cask android-commandlinetools

export ANDROID_HOME="$HOME/Library/Android/sdk"
mkdir -p "$ANDROID_HOME"

sdkmanager --sdk_root="$ANDROID_HOME" \
  "platform-tools" \
  "emulator" \
  "system-images;android-37.0;google_apis_playstore;arm64-v8a"
```

## 快速上手

1. 開啟 **Nyx Player**，點選右側 **▶** 或雙擊裝置啟動。桌面固定顯示 **Google Play**、**Chrome** 與 **Android 設定（Settings）**。
2. 按 **⌘P** 開啟 Google Play，或按 **⌘F** 搜尋名稱／直接貼上 Google Play 商品網址。
3. 按 **⌘,** 開啟裝置設定，可切換 **平板／手機模式**、調整解析度與渲染後端、開啟快速啟動或整理磁碟空間。
4. 按 **⌘N** 新增多台獨立裝置，建立時可選擇 **Android 15** 或 **Android 17** 映像（需先安裝對應 SDK 映像）。

<p align="center">
  <img src="Docs/Images/play.png" alt="Google Play 畫面" width="760" />
</p>

### 常用快捷鍵

| 快捷鍵 | 功能 |
| --- | --- |
| `⌘N` | 新增裝置 |
| `⌘,` | 裝置設定（平板／手機、解析度、效能） |
| `⌘P` / `⌘F` | 開啟 / 搜尋 Google Play |
| `⌘1` / `⌘0` | Android 桌面 / 顯示管理器 |
| `⌥K` | 切換鍵盤與手把映射 |
| `⌃⌥P` | 老闆鍵（於「全域」啟用） |
| `Esc` / 右鍵 | Android 返回 |

## 遊戲相容性與進階文件

- 若特定遊戲在商店顯示需要 OpenGL ES 3.1，可在「裝置設定 → 效能」切換為 **ANGLE + KosmicKrisp**；若戰鬥出現綠色貼圖，可改試 **ANGLE + MoltenVK**。詳見[遊戲實測與設定說明](Docs/Verification.md#molten-apps)。
- 完整設定與架構文件見 [Docs/SUMMARY.md](Docs/SUMMARY.md)。

<details>
<summary>從原始碼建置與測試（開發者）</summary>

需要 Swift 5.10+、Go 1.24+、JDK 17+（預設 Android Studio JBR，或以 `JAVA_HOME` 指定）與 Android SDK Build Tools / Platform：

```sh
git clone https://github.com/jeromychu23/Nyx-Player.git
cd Nyx-Player

Scripts/build.sh                           # 建置 dist/Nyx Player.app
Scripts/release.sh --dry-run               # 本機試打包到 dist/dry-run
Scripts/test-core.sh                       # Swift 核心測試
go -C Bridge test -race -count=1 ./...     # Go Bridge 測試
Scripts/test-sparkle.sh                    # Sparkle 更新簽章與重啟測試
```

發布正式更新時，在 `Scripts/Info.plist` 遞增 `CFBundleVersion` 與 `CFBundleShortVersionString`，以持有 `local.nyx.player` 金鑰的 Mac 執行 `Scripts/release.sh`，並將同次產出的 `appcast.xml`、`.zip`、`.dmg` 與 `.sha256` 上傳至對應 GitHub Release。

</details>
