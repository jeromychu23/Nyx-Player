# Nyx Player 驗證紀錄

<a id="molten-apps"></a>

## 《SD 鋼彈 G 世代 永恆》國際版與 Chrome

### 在 Nyx 1.2.3 觀察到的現象

測試環境為 Apple M5、Android Emulator 37.3.10、Android 17 Google Play arm64-v8a、遊戲國際版 2.9.0。以下是同一台機器的分階段實測。需要冷開機時，請先在「效能」取消勾選「快速啟動」，再將 Android 完整關機後啟動。

| 情況 | 操作與觀察 |
| --- | --- |
| 商店搜尋不到遊戲或顯示不相容 | 預設 Metal + MoltenVK 在這台機器回報 ES 3.0，遊戲要求 3.1。到「效能 → 渲染後端」選 ANGLE + KosmicKrisp，儲存後冷開機。在 Android 的應用程式設定只清除 Google Play 商店的快取，重新開啟商店。實測能從商店完整下載，安裝來源為 `com.android.vending`。 |
| 網頁顯示「安裝」 | 可用 **⌘F** 的網址功能，貼上[國際版商品網址](https://play.google.com/store/apps/details?id=com.bandainamcoent.gget_WW)。Nyx 將套件識別碼交給 Android 的 Play 商店。先前用相同的商店連結實測，已安裝時顯示「開始玩」。能開啟頁面仍須符合商店的地區、帳號和裝置條件。 |
| 海面與機體出現大片綠色方塊 | 在 KosmicKrisp 的「強敵來襲 VS 蒙特羅 EXPERT」自動戰鬥中，Android 內部截圖已可見異常。等戰鬥結算後改用 ANGLE + MoltenVK，重啟並再打同一關。從進場至回到選單取樣 169 張，未再偵測到大片綠塊。只有一場對照，不能排除短暫閃爍或重啟本身的影響。 |
| Chrome 159 閃退、商店左右顛倒 | ANGLE + MoltenVK 下，套件管理器回報 `reqGlEsVersion=0x30001`，SurfaceFlinger 的 GLES 行卻顯示 ES 2.0。Chrome 建立 ES 3.0 context 時出現 `EGL_BAD_ATTRIBUTE`，GPU 程序反覆退出。用下述臨時屬性在本機測試，Chrome 能冷啟動並載入網頁，商店用 Skia Vulkan 繪製後方向正常。 |

首次切到 ANGLE + MoltenVK 冷開機時曾有一次模擬器崩潰，重試後成功。完整下載是在 KosmicKrisp 上驗證，切到 MoltenVK 後確認的是已安裝遊戲能啟動、商店能開啟及海戰重測結果。

### Chrome 與 Play 商店啟動相容選項

到「效能」開啟 GPU 快速運算，選 **ANGLE + MoltenVK**，勾選「Chrome 與 Play 商店啟動相容（實驗）」，儲存後冷開機。預設關閉。取消勾選並重新開機即可停用。

- Nyx 在已確認身分的裝置內篩選 Chrome 和 Play 商店的程序啟動事件。偵測到符合條件的冷啟動時，將 `debug.hwui.renderer` 從 `skiagl` 暫改成 `skiavk`。只有 Chrome 額外使用 ANGLE 的 `exposeES32ForTesting` 測試旗標，不能據此推斷硬體完整支援 ES 3.2。
- 這些屬性作用於整台 Android。約 0.6 秒後還原仍由本次操作設定的值。若同時啟動其他 App，可能一併受影響。既有自訂 ANGLE 啟用項目、已預熱的程序或延遲抵達的事件，可能使相容措施無法生效。功能不會清除快取、強制停止 App 或自動下載遊戲。
- 檢查方式為在**空白臨時裝置**冷啟動 Chrome 和 Play 商店，確認兩者的 `dumpsys gfxinfo` 顯示 Skia Vulkan，並比對啟動前後的 `debug.hwui.renderer` 和 `debug.angle.feature_overrides_enabled`。另在臨時設定生效時中止監聽，確認兩項屬性還原且監聽程序退出。
- 在臨時裝置執行 Nyx 的客體腳本，驗證了內建 Chrome 145 首次啟動畫面及 Play 商店未登入頁。該裝置沒有登入帳號、下載遊戲或重跑戰鬥。上表 Chrome 159 和遊戲結果來自先前的本機排查。

## Phase 5（2026-12-29）

使用 Android Emulator 37.3.10、Android 17 Google Play arm64-v8a 與全新臨時目錄驗證多裝置管理器、開發者映像隔離邊界與發布驗證腳本。測試不碰觸正式裝置目錄。

| 驗證 | 觀察結果 |
| --- | --- |
| Swift 核心 | `Scripts/test-core.sh` 通過 90 項、3,889 個斷言、0 失敗。新增涵蓋 `DeviceRegistry`（`devices.json` 建立、複製、加入既有目錄、重命名、刪除、符號連結與版本保護）、`PortLease` 並發埠號隔離、`SystemImageKind` 雙重權限鎖定、`SystemDiskOverlay` 差異層計算與離線一鍵還原，以及 Quick Boot 權限變更失效。 |
| 橋接與預覽 | `go -C Bridge test -race -count=1 ./...`、`go -C Bridge vet ./...` 與 `Scripts/preview-settings.sh` 通過（輸出 9 張預覽，含 `manager-multi` 與 `developer-unlocked`，並驗證多裝置控制器建立／解鎖／鎖定／重命名／刪除）。 |
| 多開冒煙測試 | `Scripts/smoke-play.sh --multi-instance`（`MULTI_INSTANCE_SMOKE_OK`）同時啟動 `#0 (Nyx_Tablet)` 與 `#1 (Nyx_Device_694d3d8f)`，獨立埠號（console `5584`/`5582`、ADB `54020`/`54022`、gRPC `54021`/`54023`）、獨立 `session.lock` 與 MMAP 串流皆驗證通過並乾淨關機。 |
| Play 與 Quick Boot | `Scripts/smoke-play.sh`（`PLAY_SMOKE_OK`，離線壓縮回收 56,557,568 bytes）、`Scripts/smoke-play.sh --quick-boot`（`QUICK_BOOT_SMOKE_OK`，冷開機 16.69s → 快照 5.74s）、`Scripts/bench-video.sh --text-direct --touch-direct`（`DEFAULT_HOME_OK` / `TEXT_DIRECT_OK` / `TOUCH_DIRECT_OK`）全部通過。 |
| 效能基準 | `Scripts/bench-perf.sh --mode host --samples 5`：冷開機 11s、Apple M5 Pro Metal、60.00 Hz、146 條執行緒（0 llvmpipe）、閒置 CPU 28.3%、操作 CPU 30.0%。 |
| 發布與跨機驗證 | `Scripts/release.sh --dry-run` 與 `Scripts/verify-release.sh dist/Nyx-Player-1.2.0-arm64.zip` 通過（`RELEASE_OK` / `VERIFY_RELEASE_OK`），確認無私密檔或 AVD 外洩且 `--notarize`／`--require-notarized` 在缺少憑證時 fail-closed。本機無 Developer ID 憑證且未安裝選用 `google_apis` 映像，這兩項待目標環境備妥後實測。 |

## Phase 4（2026-12-29）

使用 Android Emulator 37.3.10、Android 17 Google Play arm64-v8a 與全新臨時裝置。測試不使用正式 VM。設定狀態表現有 30 項，新增的「快速啟動」預設關閉，舊設定缺少此欄位也會冷開機。

| 驗證 | 觀察結果 |
| --- | --- |
| [Swift 核心](Checks/Phase4-Swift.txt) | 整合多裝置管理器後重跑 `Scripts/test-core.sh`，91 項、3,895 個斷言、0 失敗。涵蓋組字與取消、鍵盤與手把共同按鍵、兩個視窗共用手把及關窗、雙點旋轉、快照失效、已退出子程序的殘留鎖。 |
| 橋接與封裝 | `go -C Bridge test -race -count=1 ./...`、`go -C Bridge vet ./...`、`Scripts/build.sh`、`Scripts/release.sh --dry-run --sign -` 與 `Scripts/verify-release.sh dist/Nyx-Player-1.2.0-arm64.zip` 通過。使用本機 ad-hoc 簽章，未公證。設定預覽六頁及教學均產生，確認快速啟動選項完整可見。 |
| [Android 輸入](Checks/Phase4-Input.txt) | `Scripts/bench-video.sh --text-direct --touch-direct` 通過。設定搜尋欄五輪各連送七筆，繁中、英文、輪次數字及 🌟 逐字相符，末輪完整複製回 Runtime。橫直向各驗證改綁方向與兩個技能、手把模擬輸入、Option 拖曳與捏合模型。Android 收到符合預期的座標、縮放方向及最後放開事件。 |
| [前景 AppKit](Checks/Phase4-AppKit.txt) | `Scripts/bench-video.sh --text-input --game-input` 通過。模擬組字確認、Esc 取消、失焦後丟棄輸入，並將「繁體中文第一二三四五」從 Android 設定搜尋欄複製回測試專用的 Mac 剪貼簿。橫直向均驗證改鍵後三點同按、切窗釋放、Option 拖曳以及合成事件呼叫 `magnify(with:)` 後的放大、縮小及釋放。 |
| [靜音及還原](Checks/Phase4-Play.txt) | `Scripts/smoke-play.sh` 兩輪開機均進入 Google Play。在隔離裝置驗證 `STREAM_MUSIC`，靜音及還原各用 239、274 ms。這是單次狀態切換確認時間，未量測聲音到達揚聲器的延遲。 |
| [Quick Boot](Checks/Phase4-QuickBoot.txt) | `Scripts/smoke-play.sh --quick-boot` 五輪通過。首次 19.41 秒，恢復時 6.24 秒且 Android boot ID 相同。4 核改 2 核、強制終止、破壞快照 metadata 後，分別用 9.42、9.71、8.63 秒冷開機，boot ID 每次更新。首次包含安裝桌面，時間僅供本機參考。 |

測試期間曾觀察到 QEMU 關機時在 MoltenVK 的 `MVKDeviceMemory::~MVKDeviceMemory()` 發生 `EXC_BAD_ACCESS`。Nyx 只在正常退出後認可快照，異常退出時會核對子程序身分與存活狀態後回收殘留鎖。後續五輪通過，SDK 本身的崩潰風險仍在。

### 輸入與音訊的取捨

Android 會非同步讀取剪貼簿。連送「第一二三四五」曾得到「五五五五五五」，加入 75 ms 間隔後仍偶爾得到「一一二三四五」。Bridge 現在寫入後等待 25 ms 才送 Ctrl+V，送出後至少等 200 ms 才允許下一次剪貼簿寫入。單筆貼上不需要等這段間隔。已加入延遲讀取的 Go 回歸測試，Android 測試解析 UIAutomator 的 XML 字元參照後再逐字比對。密集連貼會排隊，高負載的遊戲仍可能來不及讀取。⌘C 僅在一秒內收到變更的選取文字時才回傳，複製相同文字不會覆蓋 Mac 剪貼簿。

檢查本機 CoreAudio 的 `AudioHardware.h`，`kAudioDevicePropertyProcessMute` 作用於呼叫程序，音訊則由 QEMU 輸出。更改輸出裝置的全域靜音會影響其他 App。SDK 的 `emulator_controller.proto` 提供 `streamAudio` 與 `injectAudio`，沒有控制單一模擬器播放靜音的 RPC。保留 `GuestAudioSilencer` 的手動音量優先、限次確認與失敗回復，改在 Android 端過濾 `dumpsys audio`。僅狀態切換時檢查，沒有持續背景輪詢。

### 仍需商店及遊戲實測

隔離裝置的 Google Play 搜尋連結開啟登入頁，未使用帳號。自動測試涵蓋 AppKit 組字介面與模擬手把，以下驗收仍保留在 [Phase 4](../Plan.md)。

1. 在可進入搜尋和聊天的測試裝置關閉映射，使用注音選字、Esc 取消與 ⌘V，逐字比對 Google Play 搜尋框及遊戲聊天草稿。無需送出訊息。
2. 在支援縮放的遊戲場景開啟映射，試捏合、Option 拖曳與改綁方向加雙技能。按住時切窗或中斷實體手把，確認回到前景後沒有移動或技能連發。

## Phase 3 歷史紀錄

Phase 3 · 2026-12-28～29。Apple Silicon Mac、Swift 6.3.3、Go 1.27.5、Android Emulator 37.3.10、Platform-Tools 37.0.3、Android 17／API 37.0 Google Play arm64-v8a revision 7。裝置驗證一律使用臨時目錄，未讀寫正式裝置或取用真實 IMEI。

## 已通過

| 範圍 | 重現方式與證據 | 結果 |
| --- | --- | --- |
| Swift 核心 | `Scripts/test-core.sh` · [完整結果](Checks/Phase3-Swift.txt) | 77 項、3,664 個斷言、0 失敗，使用 Command Line Tools runner。核對[設定狀態表](Settings-Status.md)中的 Phase 3 原有 29 項（不含後續新增項目）：已接上 15、下次開機 10、僅設定檔 2、未開放 2 |
| 設定視窗 | `NYX_TEST_KEYCHAIN=1 Scripts/preview-settings.sh` · [預覽結果](Checks/Phase3-Previews.txt) | 六頁與教學共七張 PNG。驗證草稿、重載、型號、模擬磁碟卸載與重掛、Retina 圖示與熱點、Host FPS 計數／閒置歸零、渲染器與 Guest Hz 顯示及隱藏 |
| IMEI | [核心測試](../Tests/NyxPlayerTests/ConfigurationTests.swift) · 隔離鑰匙圈（已封存） | 1,000／1,000 組通過獨立 Luhn 計算。取消覆蓋不變更原值；一般設定 JSON 和執行計畫不含號碼。用臨時帳戶實測遷移、讀取、更新與刪除；模擬拒寫、舊檔衝突與設定置換失敗。三份 Phase 3 測試輸出均未出現連續 15 位數字 |
| 離線整理 | [異常路徑測試](../Tests/NyxPlayerTests/CapacityTests.swift) | 覆蓋空間邊界、兩種鎖、連結、不安全基底、轉換或比對失敗、無縮減不置換及暫存清理 |
| Android 重開 | `Scripts/smoke-play.sh` · [雙開機結果](Checks/Phase3-Play.txt) | `PLAY_SMOKE_OK`。同一台隔離 64 GiB 裝置先以 Apple GPU（Metal）開機，整理後以 Lavapipe／SwiftShader 開機，兩次皆為 60.00 Hz，Play 商店均能保持前景 |
| 橋接程式 | `go -C Bridge test -race -count=1 ./...`、`go -C Bridge vet ./...` | race 測試和靜態檢查均通過 |
| 本機封裝 | `Scripts/build.sh`、`codesign --verify --deep --strict "dist/Nyx Player.app"` | 建置及本機 ad-hoc 簽章驗證通過 |

以上為 Phase 3 驗收時的紀錄。後續工作區新增輸入圖層與快速啟動選項後，預覽改以顯示文字定位 HUD，不再假設渲染器是最後一個圖層。複測 Swift 核心 85 項、3,792 個斷言、0 失敗，七張預覽與隔離鑰匙圈測試通過。這次複測不含快速啟動的 Android 驗收。

## 整理前後如何驗證

`PlaySmoke`（已封存）編譯當時的 Swift runtime，載入打包版橋接程式與桌面 APK。使用專用 ADB server、console 與 gRPC 埠，先核對 AVD 路徑。測試刻意指定商店，與管理器一般啟動進入 Nyx 主頁不同。

1. 第一次開機核對 4 vCPU、6144 MB、2560 × 1440、360 DPI、60 Hz、MMAP、暫停與背景擷取。驗證 Google 套件的 ANGLE 設定、商店與桌面切換，記錄已安裝桌面 APK 路徑，寫入測試檔與 Android 全域設定。
2. 關機後檢查 SDK 鎖及 discovery 記錄。用 SDK `qemu-img` 轉換、檢查並比對 QCOW2。AVD 的已配置空間由 **2,279,141,376 降至 2,227,367,936 bytes**，減少 **51,773,440 bytes**。回收量取決於磁碟內容，不是每台裝置都能縮小。
3. 重開核對原 APK 路徑、使用者檔案內容和設定值，確認裝置名稱改為 Samsung Galaxy S24 Ultra、出現軟體渲染警告，且 Nyx 管理的 ANGLE 覆寫已移除，最後再次正常關機。

## 修正前發現的問題

1. 測試機上強制 host GPU 模式時，Google 登入 WebView 曾因 EGL 組態失敗。切回 `-gpu auto` 後抵達 [Google 帳號輸入頁](Images/sign-in.png)。這是舊版的軟體渲染結果。目前預設使用 Metal + MoltenVK，未自訂驅動時只為 Play 商店與服務指定 ANGLE。[先前 GPU 矩陣與遊戲紀錄](../Plan.md)區分帳號欄、登入動畫、使用者遊玩回報與未驗收的效能門檻。
2. 重開機時商店可以先取得焦點，約一秒後 Android 完成 HOME 切換，桌面又回到前景。短暫檢查曾誤判為已就緒。新版若已有正確 HOME 就不重設，並要求商店連續在前景至少兩秒。只在已知桌面持續佔據前景時重試一次，對登入與其他視窗不重送指令。本次隔離測試要求商店連續 12 次、桌面連續 3 次保持前景。
3. 設定檔損壞或來自較新版本時，先前預設值可能寫回虛擬硬體。現在啟動和儲存前都會重新驗證，保留原檔並拒絕無效操作。

## 尚未驗證或不提供

- Phase 3 未輸入 Google 帳密、付費、測 Play Integrity 或重測遊戲戰鬥。[管理器](Images/manager.png)、[桌面](Images/home.png)、[商店](Images/play.png)及帳號頁是先前隔離測試的截圖。
- [七張 SwiftUI 預覽](Settings-Status.md)和控制器測試不等於手動點過每個對話框。未在實體磁碟寫入時拔線或斷電，也未驗證跨鑰匙圈與設定檔的斷電一致性。
- 只有明確要求匯出時，MuMu 私人 JSON 才會包含完整 IMEI。未在真實 MuMu 裝置匯入，未做 Apple 公證、乾淨 Mac 安裝或新版 ZIP 驗證。

## 歷史存檔：1.1.0（2026-12-24）

以下雜湊與舊紀錄僅適用於 1.1.0，不代表本次建置。[Swift](Checks/Swift.txt) · [Go](Checks/Bridge.txt) · [設定](Checks/Previews.txt) · [商店一](Checks/Play-1.txt) · [商店二](Checks/Play-2.txt)

| 檔案 | SHA-256 |
| --- | --- |
| REA-Player-1.1.0-arm64.zip | `c32361b45b428427c86b34a8b636b17565b0afc095f45b81a114dd31e1f1c7db` |
| REAPlayer | `61917815a7403f32ca6d76b0c9cf577b961a505a1f717d81cd4943a5d4cc9bec` |
| REA-Bridge | `4102cfc46a9e0d48f2d774f012af3a081be152cff2dcb3d7de0a593aa5d4b51c` |
| REA-Launcher.apk | `ab274ce4a630ffadc82b8c258a20d00d5c6bfc090706a3a19cbac0e0621477ee` |
