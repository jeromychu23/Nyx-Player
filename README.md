# Nyx Player

Apple Silicon Mac 上的 Android 多裝置管理器，使用本機 Android SDK 的 Google Play ARM64 系統映像（並支援隔離式 `google_apis` 開發者測試映像）。可同時管理與啟動多台獨立裝置；開機預設進入 Nyx 主頁，可直接開啟已安裝的應用。

![Nyx Player 管理器](Docs/Images/manager.png)

## 開始使用

1. 在 Finder 開啟 `dist/Nyx Player.app`。目前版本為 Apple Silicon、macOS 14 以上的本機開發版。
2. 按管理器右側的 **▶**、點左側縮圖或雙擊裝置名稱即可進入主頁。若裝置已在執行，會保留目前畫面。首次啟動會建立獨立的 `Nyx_Tablet` 並安裝 Nyx 桌面。
3. 要安裝應用程式，按管理器上的 **＋** 或 **⌘P** 開啟 Google Play，並在 Google 的 Sign in 畫面自行登入。輸入密碼等敏感資料時，建議使用工具列的 Android 螢幕鍵盤。
4. 按 **⌘,** 或在「⋮」選「裝置設定」。切換六個分頁時草稿會保留。按「儲存」套用偏好；有循環箭頭的項目要關機再開。按右上角 ⓘ 可查看客體回報的型號與實際渲染器。
5. 關閉平板視窗或選「裝置 → 關機」會停止這台 Android，資料會保留。關機後再開才會套用新的 CPU、記憶體及更新率。

| 快捷鍵 | 動作 |
| --- | --- |
| ⌘P | 開啟 Google Play 商店 |
| ⌘1 | Android 桌面 |
| ⌘F | 搜尋 Google Play |
| ⌘0 | 顯示管理器 |
| ⌘, | 開啟裝置設定 |
| ⌃⌥P | 啟用「全域 → 老闆鍵」後隱藏／還原 Nyx 視窗 |
| ⌘V／⌘C | 貼上 Mac 文字／將 Android 新複製的選取文字帶回 Mac，每次上限 16 KiB |
| ⌥K | 切換鍵盤與手把映射 |
| Esc、滑鼠右鍵 | Android 返回。組字時按 Esc 會先取消組字 |

### 中文輸入與遊戲操控

點 Android 文字欄，關閉鍵盤映射後切換到 Mac 中文輸入法。候選字與未完成的組字留在 Mac。確認後，非 ASCII 文字會先寫入 **Android 剪貼簿** 再貼上，原有內容會被覆寫。拒絕貼上的欄位可改用 Android 螢幕鍵盤。⌘C 只在選取內容令 Android 剪貼簿更新時才寫入 Mac。若內容相同、視窗失焦或 Mac 剪貼簿已變動，會保留 Mac 端原值。

在畫面上用觸控板捏合，或按住 Option 拖曳。往右或往上放大，反方向縮小。縮放時暫停虛擬搖桿，放開後依仍按住的方向恢復。開啟映射後，第一支支援 `GCExtendedGamepad` 的手把會沿用自訂鍵位。多開時只控制目前取得輸入焦點的裝置。左搖桿與方向鍵控制移動，A、B、X、Y、L1、R1、L2、R2 依序對應前八個技能。切換視窗或中斷連線時釋放觸點。

### 快速啟動

在「裝置設定 → 效能」勾選「快速啟動」並儲存。預設關閉。首次啟用後要正常開機並關機一次，下一次才會嘗試從快照恢復。請預留數 GB 空間並等關機完成。快照包含記憶體內的登入狀態等私人資料，請妥善保管裝置目錄。

變更硬體、異常結束或快照不符時會冷開機。若載入失敗，會自動重試一次冷開機。關閉此功能並重新開機後，會清除受管的自動快照並保留 Android 使用者資料。

![Nyx Android 桌面](Docs/Images/home.png)

![Google Play 未登入實測](Docs/Images/play.png)

## 預設值與限制

| 設定 | 本版行為 |
| --- | --- |
| 處理器／記憶體 | 4 vCPU、6144 MB。Android 會保留部分記憶體供系統使用 |
| 顯示 | 預設 2560 × 1440、360 DPI、60 Hz。一般模式擷取最長邊 1600 px、最高 60 FPS；90／120 需開啟高畫質並調整幀率上限 |
| 幀率顯示 | Host FPS 是 Mac 端處理影格的速率，Guest Hz 是開機時的 Android 更新率參考，另列渲染器。兩者都不是遊戲 FPS |
| 裝置 | 管理器預設「我的安卓」。手機型號預設 OnePlus Ace 3（PJE110），有四組預設或自訂；影響 AVD 與 Android 裝置名稱，不改 Play 系統型號 |
| GPU | 新裝置預設 Metal + MoltenVK，未自訂驅動時為 Google Play 商店與服務選用 ANGLE。關閉快速運算改用 SDK 自動選擇，本機實測為軟體備援。Adreno (TM) 640 僅為匯出標籤 |
| IMEI／電話 | ⟳ 產生 15 位 Luhn 測試號碼，覆蓋前先確認。IMEI 預設遮蔽，存入 macOS 鑰匙圈，不傳給 Android。手動匯出的私人 JSON 會包含完整 IMEI。選填電話則會傳給模擬器，不匯出 |
| Google Play | 隔離測試已開啟商店和 [Google 帳號輸入畫面](Docs/Images/sign-in.png)。登入異常請看「顯示 → 點此看教學和適配遊戲」。個別遊戲的測試結果不代表所有遊戲、付費或 Play Integrity 均相容 |
| 系統磁碟 | Google Play 映像嚴格維持唯讀及非 Root（Android 使用者資料可寫）；僅於管理器新建的獨立「開發者（`google_apis`）」裝置解鎖 ADB Root 與可寫系統盤（附差異層一鍵還原） |
| 交付 | 預設本機 ad-hoc 簽章；提供 `Scripts/release.sh`（支援 Developer ID 簽章、Hardened Runtime 與 Apple Notarization）與 `Scripts/verify-release.sh` 跨機驗證腳本。Android SDK、系統映像和私人裝置不在 App 內 |

- [文件索引](Docs/SUMMARY.md)
- [六頁設定與教學預覽](Docs/Settings-Status.md)：逐項列出立即生效及下次開機的設定。IMEI、GPU 標籤僅供設定檔使用；Google Play 裝置不開放 Root 與可寫系統磁碟，獨立「開發者（`google_apis`）」裝置可於開發者分頁解鎖。
- [MuMuPlayer 六張圖的欄位對照](Docs/Settings-Reference.md)
- [REA 觀察紀錄與官方資料](Docs/REA.md)
- [測試範圍與結果](Docs/Verification.md)

## 系統需求

本機測試使用 Android Emulator 37.3.10、Platform-Tools 37.0.3 和 `system-images;android-37.0;google_apis_playstore;arm64-v8a` revision 7。換到另一台 Mac 時，需先用 Android Studio 的 SDK Manager 備妥這些元件。請選帶 Google Play 標誌的映像，[Google 官方 AVD 說明](https://developer.android.com/studio/run/managing-avds) 列出商店、服務和 Root 的限制。

執行時先查找 `~/Library/Android/sdk`，再查 `ANDROID_HOME` 與 `ANDROID_SDK_ROOT`。首次啟動會記住系統映像版本，後續若找不到相同版本會提示，保留原有資料。App 不會自動下載 Google 元件、接受 SDK 授權或修改 MuMu 安裝。

## 儲存與排錯

- **回收 Mac 空間**：先關閉 Android 視窗，等管理器顯示「未開機」，至「數據 → Mac 磁碟用量 → 整理」確認。整理立即執行，需在同一磁碟預留原檔大小加 2 GiB。請保持供電及磁碟連線。新檔通過檢查、內容比對且縮小才會取代原檔；不會增加 Android 容量。
- **增加 Android 容量**：既有 16 GiB 裝置不自動擴容。關機後可在「數據」建立 64 GiB 新裝置，原機會保留。也能在「全域 → 裝置儲存目錄」選擇既有裝置、建立或複製。複製保留容量、帳號與 ADB 授權，請只用私人磁碟。
- **外接磁碟中斷**：重新連接原磁碟，或關機後在「全域」選「還原」並儲存，切回預設裝置。不要刪除鎖檔或在執行時拔除磁碟。

預設裝置及偏好的根目錄是 `~/Library/Application Support/Nyx Player/`（0700）。切換裝置只改變虛擬機的儲存位置。偏好檔使用 0600 權限，並未另外加密。勿上傳裝置目錄或私人匯出檔。

| 路徑 | 用途 |
| --- | --- |
| `devices.json` | 多裝置清單（`DeviceRegistry`，0600）。記錄各裝置獨立 AVD 名稱、儲存目錄與映像類型；新增裝置置於相鄰的 `Nyx Player Devices/` 目錄，與主裝置目錄完全隔離 |
| `settings-v1.private.json` | 六頁設定與本機偏好。首次儲存才會建立 |
| `imei.private` | 僅供遷移。啟動或讀取設定時將舊號碼寫入鑰匙圈並讀回核對，成功才移除舊檔。衝突或無法存取時保留原檔 |
| `.android/avd/Nyx_Tablet.avd` | 此裝置的系統設定與持久化 userdata |
| `system-image` | 已使用的 Android 映像版本 |
| `profile.json` | 早期三頁版效能設定。沒有新版檔案時才讀取 |

- 如見鑰匙圈提示，請解鎖並允許 Nyx 存取。舊版未通過 Luhn 的 15 位數仍會保留，請修正、重新產生或清空再儲存。
- 如見「請檢查設定」，先保留原檔並還原相容版本。程式拒絕將無法讀取的設定覆蓋成預設值。
- 如見「已有另一個 Nyx Player」，先讓同一裝置結束關機。請保留 SDK 的鎖檔，不需終止其他 ADB 或其他模擬器。
- 一般開機停在主頁。工具列的 Google Play、⌘P 和 `--play` 仍可直接開啟商店。實際渲染器與 Google 服務狀態可到「設定 → ⓘ」查看。
- 商店或登入頁的相容性改變時，先記錄 Android 映像版本、渲染器和顯示模式。不要附上 IMEI、帳號、ADB 憑證或私人目錄。

## 開發與驗證

使用 Swift 5.10 以上的 macOS 工具鏈、Go 1.24 以上、Android Studio JBR、Build Tools 36.0.0 和 Android SDK Platform 37.0。實際路徑與覆寫參數見 [Launcher 建置說明](Launcher/README.md)。首次建置需要取得 Go module，並在專案外建立本機 Android 桌面簽章金鑰。保留該金鑰才能更新既有桌面。

```sh
Scripts/build.sh
Scripts/test-core.sh
go -C Bridge test -race -count=1 ./...
go -C Bridge vet ./...
Scripts/preview-settings.sh
Scripts/smoke-play.sh
Scripts/smoke-play.sh --multi-instance
Scripts/smoke-play.sh --quick-boot
Scripts/bench-video.sh --text-direct --touch-direct
Scripts/release.sh --dry-run
Scripts/verify-release.sh dist/Nyx-Player-1.2.0-arm64.zip
```

`build.sh` 產生本機 App 並驗證簽章。`test-core.sh` 優先使用 SwiftPM／XCTest，只有 Command Line Tools 時改用獨立 runner，也會逐項比對設定狀態表與程式碼。

`preview-settings.sh` 將六頁 SwiftUI 和高畫質教學寫至 `.build/previews`。可用 `NYX_TEST_KEYCHAIN=1 Scripts/preview-settings.sh` 加測 macOS 鑰匙圈，使用臨時帳戶並在測試後清除。

`smoke-play.sh` 用打包好的橋接程式和桌面 APK，另編譯目前的 Swift runtime。臨時裝置以硬體模式開機，離線整理後以軟體備援重開，核對空間縮減、已安裝 APK、使用者檔案、設定與選定機型。測試不操作正式裝置。

`Scripts/bench-video.sh` 會從管理器預設入口啟動隔離裝置，確認 Nyx 主頁在前景，再測試 Metal 呈現、CPU 與最小化還原。測試時保持 Mac 解鎖並讓測試視窗留在前景。

`--quick-boot` 在臨時 VM 比較 Android boot ID 和啟動時間，再測試規格變更、強制終止及損壞的快照。`--text-direct --touch-direct` 會從 Runtime 驗證 Android 搜尋欄與觸控事件。若要測試 AppKit 路徑，解鎖 Mac 後執行 `Scripts/bench-video.sh --text-input --game-input`，也可單獨使用其中一個參數。這些測試不會登入 Google Play 或進入實際遊戲。

[Bridge 協定與限制](Bridge/README.md) 說明影像與輸入路徑。`Contents/Resources/ThirdPartyNotices.txt` 收錄橋接元件使用的開源模組與授權文字。本版預設幻夜幽境背景附 [背景圖](Assets/MoonlitSanctuary.png) 與 [完整提示詞](Assets/MoonlitSanctuary.prompt.txt)，應用程式圖示來源為 [AppIcon.png](Assets/AppIcon.png) 並由 [Artwork.swift](Scripts/Artwork.swift) 輸出圖示集。
