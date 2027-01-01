# 六頁設定的可用範圍與後續工作

Nyx Player 1.2.0　·　2026-12-29

按 **⌘,** 或選「⋮ → 裝置設定」。換頁保留草稿，「儲存」套用偏好，「取消」捨棄草稿。**整理磁碟是獨立操作**，確認後立即執行，不會隨草稿取消。右上角 ⓘ 顯示 Android 回報的型號、更新率、渲染器、儲存、ADB 埠與警告。

[SettingsFeature](../Sources/NyxPlayer/SettingsModel.swift) 共 27 項，**已接上 14、下次開機 13**。「已接上」含可直接執行的動作和儲存即生效的主機設定。循環箭頭表示要關機再開。

以下為隔離測試資料渲染的預覽。實測範圍見[驗證紀錄](Verification.md)。

## 裝置

![裝置設定](Images/device.png)

| 代號 | 狀態 | 使用方式與限制 |
| --- | --- | --- |
| `name` | 已接上 | 裝置名稱預設「我的安卓」，用在管理器和視窗，限 1–32 字。 |
| `formFactor` | 下次開機 | 切換平板（橫向）與手機（直向）模式，與「顯示」的螢幕尺寸預設同步。於「顯示」使用自訂解析度時不選取任一模式，點選平板或手機即切回對應預設並於下次開機套用。 |
| `model` | 下次開機 | 選預設型號或自訂品牌、型號、入網型號。寫入 AVD 的廠牌與型號，並更新 Android 的裝置名稱；不改寫 Play 映像的 `ro.product.*`。 |
| `phone` | 下次開機 | 只填測試號碼。允許開頭的 +、空格、括號與連字號；移除格式後須為 1–15 位 ASCII 數字。由模擬器 console 套用，不能收真實簡訊。 |

預設配對：OnePlus Ace 3（PJE110）、OnePlus 12（PJD110）、Samsung Galaxy S24（SM-S9210）、Samsung Galaxy S24 Ultra（SM-S9280）。自訂欄位若使用清單中的廠牌與型號或入網型號，必須相互對應；其他組合只驗證輸入格式。

## 顯示

![顯示設定](Images/display.png)

| 代號 | 狀態 | 使用方式與限制 |
| --- | --- | --- |
| `screen` | 下次開機 | 預設橫向平板 2560 × 1440、360 DPI。 |
| `otherScreens` | 下次開機 | 平板和手機各四組尺寸，或自訂寬高 320–4096、DPI 120–960。會套用至 AVD、擷取尺寸與觸控座標。 |
| `showFPS` | 已接上 | 預設關閉。Host FPS 計算 Mac 端處理的新影格；一秒沒新影格顯示 0。另列 Apple GPU、橘色 Software 或未識別時的 Emulator，以及開機時 SurfaceFlinger 回報的 Guest Hz（缺值顯示 —）。兩者都不是遊戲 FPS。 |
| `autoRotate` | 已接上 | 預設開啟。接收到橫直方向變化時調整視窗比例；全螢幕不改動外框。 |
| `enhancedGraphics` | 下次開機 | 一般硬體模式將客體渲染與擷取對齊最長邊 1600 px、更新率與擷取上限 60 FPS；高畫質以原解析度渲染與擷取，可選 90／120。 |
| `graphicsGuide` | 已接上 | 按「點此看教學和適配遊戲」離線查看草稿的後端、擷取尺寸及幀率上限，並查閱登入 WebView 和遊戲建議。 |

![高畫質適配教學](Images/graphics-guide.png)

## 效能

![效能設定](Images/performance.png)

| 代號 | 狀態 | 使用方式與限制 |
| --- | --- | --- |
| `resources` | 下次開機 | 均衡為 4 核、6 GB。自訂可選 2、4、6、8 核和 4、6、8 GB。恢復預設也會重設效能頁的其他選項。 |
| `fastGPU` | 下次開機 | 預設開啟，Metal + MoltenVK，未自訂驅動時僅為 Google Play 服務選用 ANGLE。另有 ANGLE + MoltenVK、ANGLE + KosmicKrisp。關閉時改用 Lavapipe（CPU 軟體）渲染（`-gpu lavapipe`、GuestAngle + Vulkan），啟用著色器快取並動態分配多執行緒；一般模式客體解析度最長邊上限 1280 px，更新率上限 60 FPS。 |
| `moltenAppCompatibility` | 下次開機 | 預設關閉。只在「GPU 快速運算 → ANGLE + MoltenVK」提供。偵測 Chrome 和 Play 商店的程序啟動，短暫調整這台 Android 的繪圖屬性，同時啟動的其他程式也可能受影響。詳見[實測與限制](Verification.md#molten-apps)。 |
| `refreshRate` | 下次開機 | 可選 30、60、90、120，預設 60。一般模式把高於 60 的選項限制在 60。 |
| `throttleInBackground` | 已接上 | 預設開啟。失焦但可見時擷取 5 FPS；隱藏、最小化或完全遮蔽時停止擷取，回到前景恢復。關閉此選項則維持前景模式。 |
| `muteWhenMinimized` | 已接上 | 預設關閉。開啟後縮到 Dock 時將 Android 媒體音量降到零，還原時不覆蓋使用者手動調高的音量。 |
| `quickBoot` | 下次開機 | 快速啟動（Snapshot）預設開啟（舊版未含此欄位的 v1 設定檔維持關閉）。第一次冷開機，正常關機時儲存快照。變更硬體或異常退出會改用冷開機。 |

## 數據

![數據設定](Images/data.png)

| 代號 | 狀態 | 使用方式與限制 |
| --- | --- | --- |
| `diskUsage` | 已接上 | 分列 Android 可用／總空間（GiB，開機後可更新）、虛擬容量（GiB）及 Mac 的 AVD 已配置空間（十進位 GB，略過符號連結）。 |
| `compactDisk` | 已接上 | 首次開機並完整關機後，按「整理」並確認。執行中、尚未儲存切換或沒有可讀的 QCOW2 資料磁碟時不可按。作業期間顯示進度並阻止啟動與退出。 |
| `revealStorage` | 已接上 | 「在訪達中顯示」選取目前的 AVD 目錄。尚未建立或讀不到位置時停用。 |

整理需要同一磁碟有「原檔大小 + 2 GiB」的可用空間。只處理目前裝置的 `userdata-qemu.img.qcow2`，確認縮小且內容相同後才置換；失敗或未縮小時保留原檔。釋放量按已配置區塊估算，快照或共用區塊會影響 Mac 實際可用空間。**不會擴大 Android 容量**。切換或建立 64 GiB 裝置見下方「全域」。

## 開發者

![開發者設定](Images/developer.png)

| 代號 | 狀態 | 使用方式與限制 |
| --- | --- | --- |
| `cutout` | 下次開機 | 無瀏海、角落或中央。透過 Android overlay 套用，映像不支援時顯示警告。 |
| `preferADB5555` | 下次開機 | 預設優先使用 5554／5555，忙碌時換埠。ADB server 保持獨立，ⓘ 顯示本機傳輸埠。 |

Google Play 映像嚴格維持唯讀系統磁碟與非 Root，已安裝的 App 與使用者資料照常保存。

## 全域

![全域設定](Images/global.png)

| 代號 | 狀態 | 使用方式與限制 |
| --- | --- | --- |
| `customDirectory` | 已接上 | 關機後可選既有位置、複製或新建 64 GiB 裝置，儲存才切換。複製保留原容量與原件，也包含登入資料和 ADB 授權。外接磁碟中斷時提示重新連接或還原預設，不靜默改用其他裝置。 |
| `bossKey` | 已接上 | 勾選後用 ⌃⌥P 隱藏／還原 Nyx 視窗。快捷鍵註冊失敗會提示，取消勾選會解除註冊。 |
| `customCursor` | 已接上 | 在 Android 畫面內使用 Nyx 24 pt 游標，附 1× 和 2× 圖示，中心為觸控點。 |
| `preventAppNap` | 已接上 | 只在 Android 執行期間抑制 App Nap，可能增加耗電。 |
| `exitPolicy` | 已接上 | Android 運行時退出 Nyx 可選「彈跳窗確認」（預設）或「直接退出」，兩者都先關機。關閉 Android 視窗只會關機。 |

老闆鍵、游標樣式、禁止 App 小睡與退出策略以主裝置設定為單一來源，儲存後同步套用至所有裝置視窗。

## 實作入口

- [設定資料流與離線整理](architecture/settings-flow.md)說明儲存、回復與鎖定順序；[程式位置](codebase/settings-modules.md)列出各層入口。
- [驗證規則](code-standard/settings-checks.md)包含狀態對照測試。
