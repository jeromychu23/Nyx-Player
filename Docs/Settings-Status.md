# 六頁設定的可用範圍與後續工作

Nyx Player 1.2.0　·　2026-12-29

按 **⌘,** 或選「⋮ → 裝置設定」。換頁保留草稿，「儲存」套用偏好，「取消」捨棄草稿。**整理磁碟與手動匯出是獨立操作**，確認後立即執行，不會隨草稿取消。右上角 ⓘ 顯示 Android 回報的型號、更新率、渲染器、儲存、ADB 埠與警告。

[SettingsFeature](../Sources/NyxPlayer/SettingsModel.swift) 共 30 項，**已接上 15、下次開機 11、僅設定檔 2、未開放 2**。「已接上」含可直接執行的動作和儲存即生效的主機設定。循環箭頭表示要關機再開。僅設定檔的值不傳入 Android。灰色也可能表示當前條件不允許操作。

以下為隔離測試資料渲染的預覽。原始需求見[設定介面參考](Settings-Reference.md)，實測範圍見[驗證紀錄](Verification.md)。

## 裝置

![裝置設定](Images/device.png)

| 代號 | 狀態 | 使用方式與限制 |
| --- | --- | --- |
| `name` | 已接上 | 裝置名稱預設「我的安卓」，用在管理器和視窗，限 1–32 字。 |
| `model` | 下次開機 | 選預設型號或自訂品牌、型號、入網型號。寫入 AVD 的廠牌與型號，並更新 Android 的裝置名稱；不改寫 Play 映像的 `ro.product.*`。 |
| `imei` | 僅設定檔 | 選填，預設遮蔽。儲存在 macOS 鑰匙圈，不傳給 Android。僅手動匯出 MuMu 私人 JSON 時包含完整值。 |
| `generateIMEI` | 已接上 | 按 ⟳ 產生以 00 開頭、通過 Luhn 的 15 位測試號碼。已有值先問是否覆蓋；取消確認保留原草稿，取消設定不會寫入。 |
| `phone` | 下次開機 | 只填測試號碼。允許開頭的 +、空格、括號與連字號；移除格式後須為 1–15 位 ASCII 數字。由模擬器 console 套用，不匯出，不能收真實簡訊。 |
| `gpu` | 僅設定檔 | 中配 Adreno (TM) 640 或自訂文字只供匯出。實際渲染器請看 ⓘ。 |

預設配對：OnePlus Ace 3（PJE110）、OnePlus 12（PJD110）、Samsung Galaxy S24（SM-S9210）、Samsung Galaxy S24 Ultra（SM-S9280）。自訂欄位若使用清單中的廠牌與型號或入網型號，必須相互對應；其他組合只驗證輸入格式。

IMEI 可留空儲存；填寫時需為 15 位 ASCII 數字且校驗正確。匯出必須有有效號碼。清空已存號碼時會再次確認。舊版 15 位數字即使未通過 Luhn 也會遷移，請修正、重新產生或清空再存。

## 顯示

![顯示設定](Images/display.png)

| 代號 | 狀態 | 使用方式與限制 |
| --- | --- | --- |
| `screen` | 下次開機 | 預設橫向平板 2560 × 1440、360 DPI。 |
| `otherScreens` | 下次開機 | 平板和手機各四組尺寸，或自訂寬高 320–4096、DPI 120–960。會套用至 AVD、擷取尺寸與觸控座標。 |
| `showFPS` | 已接上 | 預設關閉。Host FPS 計算 Mac 端處理的新影格；一秒沒新影格顯示 0。另列 Apple GPU、橘色 Software 或未識別時的 Emulator，以及開機時 SurfaceFlinger 回報的 Guest Hz（缺值顯示 —）。兩者都不是遊戲 FPS。 |
| `autoRotate` | 已接上 | 預設開啟。接收到橫直方向變化時調整視窗比例；全螢幕不改動外框。 |
| `enhancedGraphics` | 下次開機 | 一般模式限制擷取長邊 1600 px、更新率與擷取上限 60；高畫質以原解析度擷取，可選 90／120。 |
| `graphicsGuide` | 已接上 | 按「點此看教學和適配遊戲」離線查看草稿的後端、擷取尺寸及幀率上限，並查閱登入 WebView 和遊戲建議。 |

![高畫質適配教學](Images/graphics-guide.png)

## 效能

![效能設定](Images/performance.png)

| 代號 | 狀態 | 使用方式與限制 |
| --- | --- | --- |
| `resources` | 下次開機 | 均衡為 4 核、6 GB。自訂可選 2、4、6、8 核和 4、6、8 GB。恢復預設也會重設效能頁的其他選項。 |
| `fastGPU` | 下次開機 | 預設開啟，Metal + MoltenVK，未自訂驅動時只為 Play 商店與服務選 ANGLE。另有 ANGLE + MoltenVK、ANGLE + KosmicKrisp。關閉時用 SDK `-gpu auto`，本機實測為軟體渲染。 |
| `refreshRate` | 下次開機 | 可選 30、60、90、120，預設 60。一般模式把高於 60 的選項限制在 60。 |
| `throttleInBackground` | 已接上 | 預設開啟。失焦但可見時擷取 5 FPS；隱藏、最小化或完全遮蔽時停止擷取，回到前景恢復。關閉此選項則維持前景模式。 |
| `muteWhenMinimized` | 已接上 | 預設關閉。開啟後縮到 Dock 時將 Android 媒體音量降到零，還原時不覆蓋使用者手動調高的音量。 |
| `quickBoot` | 下次開機 | 快速啟動（Snapshot）預設關閉。第一次冷開機，正常關機時儲存快照。變更硬體或異常退出會改用冷開機。 |

## 數據

![數據設定](Images/data.png)

| 代號 | 狀態 | 使用方式與限制 |
| --- | --- | --- |
| `diskUsage` | 已接上 | 分列 Android 可用／總空間（GiB，開機後可更新）、虛擬容量（GiB）及 Mac 的 AVD 已配置空間（十進位 GB，略過符號連結）。 |
| `compactDisk` | 已接上 | 首次開機並完整關機後，按「整理」並確認。執行中、尚未儲存切換或沒有可讀的 QCOW2 資料磁碟時不可按。作業期間顯示進度並阻止啟動與退出。 |
| `revealStorage` | 已接上 | 「在訪達中顯示」選取目前的 `Nyx_Tablet.avd`。尚未建立或讀不到位置時停用。 |

整理需要同一磁碟有「原檔大小 + 2 GiB」的可用空間。只處理目前裝置的 `userdata-qemu.img.qcow2`，確認縮小且內容相同後才置換；失敗或未縮小時保留原檔。釋放量按已配置區塊估算，快照或共用區塊會影響 Mac 實際可用空間。**不會擴大 Android 容量**。切換或建立 64 GiB 裝置見下方「全域」。

## 開發者

![開發者設定](Images/developer.png)

| 代號 | 狀態 | 使用方式與限制 |
| --- | --- | --- |
| `root` | 未開放 | [Google Play 映像](https://developer.android.com/studio/run/managing-avds)嚴格鎖定不提供 Root，設定檔與 `RuntimePlan` 皆禁止開啟。僅於管理器建立獨立的「開發者（`google_apis`）」裝置時解鎖為下次開機套用（`adb root`）。 |
| `systemDisk` | 未開放 | Google Play 映像系統磁碟維持唯讀，安裝的 App 和使用者資料可寫入並保留。僅於獨立「開發者（`google_apis`）」裝置解鎖「可寫系統盤（`-writable-system` 差異層）」與離線「一鍵還原系統磁碟」。 |
| `cutout` | 下次開機 | 無瀏海、角落或中央。透過 Android overlay 套用，映像不支援時顯示警告。 |
| `preferADB5555` | 下次開機 | 預設優先使用 5554／5555，忙碌時換埠。ADB server 保持獨立，ⓘ 顯示本機傳輸埠。 |

## 全域

![全域設定](Images/global.png)

| 代號 | 狀態 | 使用方式與限制 |
| --- | --- | --- |
| `customDirectory` | 已接上 | 關機後可選既有位置、複製或新建 64 GiB 裝置，儲存才切換。複製保留原容量與原件，也包含登入資料和 ADB 授權。外接磁碟中斷時提示重新連接或還原預設，不靜默改用其他裝置。 |
| `bossKey` | 已接上 | 勾選後用 ⌃⌥P 隱藏／還原 Nyx 視窗。快捷鍵註冊失敗會提示，取消勾選會解除註冊。 |
| `customCursor` | 已接上 | 在 Android 畫面內使用 Nyx 24 pt 游標，附 1× 和 2× 圖示，中心為觸控點。 |
| `preventAppNap` | 已接上 | 只在 Android 執行期間抑制 App Nap，可能增加耗電。 |
| `exitPolicy` | 已接上 | Android 運行時退出 Nyx 可選「彈跳窗確認」（預設）或「直接退出」，兩者都先關機。關閉 Android 視窗只會關機。 |

## 實作入口

- [設定資料流與離線整理](architecture/settings-flow.md)說明儲存、回復與鎖定順序；[程式位置](codebase/settings-modules.md)列出各層入口。
- [驗證規則](code-standard/settings-checks.md)包含狀態對照測試。未逐一實測的系統對話框、實體磁碟和遊戲場景見[驗證紀錄](Verification.md)。
