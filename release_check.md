# Nyx Player Release Check

審查日期：2026-12-29

## 基準驗證狀態

- `Scripts/test-core.sh`：91 項測試、3,895 個斷言、0 失敗。
- `go -C Bridge vet ./...` 與 `go -C Bridge test -count=1 ./...`：通過。
- `Scripts/preview-settings.sh`：產出 9 張預覽圖。
- `Scripts/verify-release.sh "dist/Nyx Player.app"`：`VERIFY_RELEASE_OK`。
- 本機僅安裝 `google_apis_playstore` 映像，未安裝選用 `google_apis` 開發者映像。

## 1. 執行期缺陷與架構問題

- [ ] **複製裝置缺少磁碟鎖定與錯誤保護** (`Sources/NyxPlayer/PlayerController.swift` `promptClone`)：背景複製時未設定 `target.isManagingDisk` 且未檢查 `registryLoadError`，複製中可觸發開機、刪除或退出。
- [ ] **主螢幕強制解包風險** (`Sources/NyxPlayer/DeviceController.swift` `showDevice`)：使用 `NSScreen.main!.visibleFrame`，無主螢幕時會崩潰。應改為安全回退至 `NSScreen.screens.first?.visibleFrame` 與預設範圍。
- [ ] **儲存失敗後老闆鍵未回復** (`Sources/NyxPlayer/DeviceController.swift` `saveSettings`)：在寫入磁碟前就註冊全域熱鍵，後續步驟失敗時未釋放。
- [ ] **「全域」分頁與多機儲存行為不一致** (`Sources/NyxPlayer/SystemPanels.swift`, `Sources/NyxPlayer/PlayerController.swift`)：`bossKey`、`customCursor`、`preventAppNap`、`exitPolicy` 存在每台裝置各自的設定檔並跨機取聯集，應統一以主設定為單一來源並同步到所有實例。
- [ ] **開發者映像桌面顯示無效 Google Play 圖示** (`Launcher/src/com/nyx/launcher/HomeActivity.java`)：`addPlayStoreTile()` 無條件顯示 Play 商店圖示；未安裝 `com.android.vending` 時應省略。
- [ ] **次要裝置儲存設定重複寫檔且吞掉錯誤** (`Sources/NyxPlayer/PlayerController.swift` `syncAfterSettingsChange`)：應只更新 `devices.json` 中的名稱（不重讀寫設定與鑰匙圈）並回報錯誤。
- [ ] **開發者裝置錯誤訊息寫死 Google Play** (`Sources/NyxPlayer/Runtime.swift` `checkChildren`)：依 `plan.imageKind.displayName` 顯示對應映像名稱。

## 2. 功能取捨：ROOT 與 MuMu 設定檔

| 功能 | 目前現況 | 建議決策 | 理由 |
| --- | --- | --- | --- |
| MuMu 設定檔匯入／匯出 | 無匯入功能，僅有單向匯出 (`exportMuMu` / `muMuProfile`) | 不實作匯入。視決策可移除單向 MuMu 匯出、IMEI 鑰匙圈與假 GPU 標籤，或改為 Nyx 原生匯出 | `Docs/REA.md` 明載未驗證 MuMu 能匯入。IMEI 與 GPU 標籤皆不傳入 Android，僅服務該匯出檔。 |
| ROOT 與可寫系統磁碟 | 僅於獨立 `google_apis` 開發者裝置開放 (`SystemDiskOverlay.swift`, `Runtime.swift`, `DeveloperPanel`) | 保留既有隔離實作並修正桌面與錯誤訊息；發布開發者功能前須安裝真實 `google_apis` 映像完成端到端實測，或決定完全移除 | 本機未安裝 `google_apis` 映像，目前僅有單元測試覆蓋，尚未在真實 VM 驗證 `adb root` 與 `-writable-system` 差異層。 |

## 3. 不必要的註解與死碼

- [ ] 移除零呼叫者廢棄方法：`Runtime.setVideoActive(_:)`、`VideoLink.setActive(_:)`。
- [ ] 清理過渡與冗餘註解：`DeviceController.swift`、`DisplayView.swift`、`DeviceRegistry.swift`、`SystemDiskOverlay.swift`、`Keymap.swift`、`PlayerController.swift`、`Bridge/main.go` 中複述程式碼行為的註解與 `MARK` 分隔線；保留非顯而易見的系統約束註解。
- [ ] 評估並簡化 `PlayerController` 單層轉發包裝與舊版非 MMAP 協定分支（確保所有測試與預覽工具同步更新）。

## 4. 殘留舊命名、文件矛盾與建置腳本

- [ ] 統一殘留 `REA` 命名：
  - `Sources/NyxPlayer/DisplayView.swift` 與 `Tests/Integration/SettingsPreviews.swift`：`reaCursor` 改為 `nyxCursor`。
  - `Tests/Integration/HomeActivity.java` 與 `Tests/Integration/VideoBench.swift`：`REAInput` 改為 `NyxInput`，`繁體中文REA` 改為 `繁體中文Nyx`。
  - `Docs/Verification.md`：修正 `REA_TEST_KEYCHAIN=1` 為 `NYX_TEST_KEYCHAIN=1`，並更新當期段落中的 `REA_` 殘留命名（歷史 1.1.0 存檔表維持原雜湊記錄）。
- [ ] 修正文件矛盾：`README.md` 第 60 行「Root、可寫系統磁碟不開放」與第 55 行衝突，同步修正文字說明。
- [ ] 讓 `Launcher/build.sh` 自動偵測已安裝的最新版 `build-tools` 與 `platforms/android-*`，避免寫死 `36.0.0` 與 `android-37.0`。
- [ ] 建立 Git 版本控制基線並推送至遠端，後續可安全清理本地未追蹤的 `.work/`（3.4 GB）暫存目錄。
