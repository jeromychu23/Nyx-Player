# Nyx Player Release Check

審查日期：2026-12-29

## 基準驗證狀態

- `Scripts/test-core.sh`：91 項測試、3,897 個斷言、0 失敗。
- `go -C Bridge vet ./...` 與 `go -C Bridge test -race -count=1 ./...`：通過。
- `Scripts/preview-settings.sh`：產出 9 張預覽圖，含多機全域偏好同步與重載驗證。
- `Scripts/build.sh` 與 `Scripts/verify-release.sh "dist/Nyx Player.app"`：通過。
- 本機僅安裝 `google_apis_playstore` 映像，未安裝選用 `google_apis` 開發者映像。

## 1. 執行期缺陷與架構問題

- [x] **複製裝置缺少磁碟鎖定與錯誤保護** (`Sources/NyxPlayer/PlayerController.swift` `promptClone`)：改由 `target.manageDisk("複製裝置中")` 執行並檢查 `registryLoadError`，複製期間鎖定裝置與退出。
- [x] **主螢幕強制解包風險** (`Sources/NyxPlayer/DeviceController.swift` `showDevice`)：移除 `NSScreen.main!`，安全回退至 `NSScreen.screens.first?.visibleFrame` 與預設視窗範圍。
- [x] **儲存失敗後老闆鍵未回復** (`Sources/NyxPlayer/DeviceController.swift` `saveSettings` / `PlayerController.swift` `validateBossKey`)：`validateBossKey` 僅驗證熱鍵可用性不提前持有，成功寫入後才由 `syncBossKey()` 啟用。
- [x] **「全域」分頁與多機儲存行為不一致** (`Sources/NyxPlayer/PlayerController.swift`, `Sources/NyxPlayer/DeviceController.swift`)：以主裝置設定檔作為 `bossKey`、`customCursor`、`preventAppNap`、`exitPolicy` 的單一來源，啟動與任一裝置儲存時同步所有實例。
- [x] **開發者映像桌面顯示無效 Google Play 圖示** (`Launcher/src/com/nyx/launcher/HomeActivity.java`)：未安裝 `com.android.vending` 時省略 Google Play 圖示。
- [x] **次要裝置儲存設定重複寫檔且吞掉錯誤** (`Sources/NyxPlayer/DeviceRegistry.swift` `syncRecord` / `Sources/NyxPlayer/PlayerController.swift` `syncAfterSettingsChange`)：只更新 `devices.json` 並正常傳遞寫入錯誤，不再二次寫入設定與鑰匙圈。
- [x] **開發者裝置錯誤訊息寫死 Google Play** (`Sources/NyxPlayer/Runtime.swift` `checkChildren`)：依 `plan.imageKind.displayName` 顯示對應映像名稱。

## 2. 功能取捨：ROOT 與 MuMu 設定檔（待確認方向）

| 功能 | 目前現況 | 建議決策 | 理由 |
| --- | --- | --- | --- |
| MuMu 設定檔匯入／匯出 | 無匯入功能，僅保留既有單向匯出 (`exportMuMu` / `muMuProfile`) | 不實作匯入。確認後可移除單向 MuMu 匯出、IMEI 鑰匙圈與假 GPU 標籤，或改為 Nyx 原生匯出 | `Docs/REA.md` 明載未驗證 MuMu 能匯入。IMEI 與 GPU 標籤皆不傳入 Android，僅服務該匯出檔。 |
| ROOT 與可寫系統磁碟 | 僅於獨立 `google_apis` 開發者裝置開放 (`SystemDiskOverlay.swift`, `Runtime.swift`, `DeveloperPanel`)，已修正桌面與錯誤訊息 | 確認是否保留開發者模式。若保留，發布前須安裝真實 `google_apis` 映像完成端到端實測；若只玩遊戲可整組移除 | 本機未安裝 `google_apis` 映像，目前僅有單元測試覆蓋，尚未在真實 VM 驗證 `adb root` 與 `-writable-system` 差異層。 |

## 3. 不必要的註解與死碼

- [x] 移除零呼叫者廢棄方法：`Runtime.setVideoActive(_:)`、`VideoLink.setActive(_:)`。
- [x] 清理過渡與冗餘註解：`DeviceController.swift`、`DisplayView.swift`、`DeviceRegistry.swift`、`SystemDiskOverlay.swift`、`Keymap.swift`、`PlayerController.swift`、`Bridge/main.go` 中複述程式碼行為的註解與 `MARK` 分隔線；保留非顯而易見的系統約束註解。
- [ ] 待後續決定是否移除舊版非 MMAP 協定分支與 `PlayerController` 單層轉發包裝（目前仍供 `Tests/NyxPlayerTests/VideoAndCommandTests.swift` 與整合測試使用）。

## 4. 殘留舊命名、文件矛盾與建置腳本

- [x] 統一殘留 `REA` 命名：
  - `Sources/NyxPlayer/DisplayView.swift` 與 `Tests/Integration/SettingsPreviews.swift`：`reaCursor` 改為 `nyxCursor`。
  - `Tests/Integration/HomeActivity.java` 與 `Tests/Integration/VideoBench.swift`：`REAInput` 改為 `NyxInput`，`繁體中文REA` 改為 `繁體中文Nyx`。
  - `Docs/Verification.md`：修正 `REA_TEST_KEYCHAIN=1` 為 `NYX_TEST_KEYCHAIN=1`，並更新當期段落中的 `REA_` 殘留命名（歷史 1.1.0 存檔表維持原雜湊記錄）。
- [x] 修正文件矛盾：`README.md` 第 58 行改為正確說明 Google Play 與開發者（`google_apis`）的差異。
- [x] 讓 `Launcher/build.sh` 自動偵測已安裝的最新版 `build-tools` 與 `platforms/android-*`，並保留環境變數覆寫。
- [x] 建立 Git 版本控制基線並推送至遠端 `origin/main`；本地未追蹤的 `.work/`（3.4 GB）暫存目錄待確認後可自行刪除。
