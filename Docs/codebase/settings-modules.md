# 設定程式位置

入口位於 [Sources/NyxPlayer](../../Sources/NyxPlayer)。

| 工作 | 從哪裡開始 |
| --- | --- |
| 修改功能狀態與選項 | `SettingsModel.swift` 的 `SettingsFeature`、`SettingsAction`、`PlayerSettings` 與 `RuntimePlan` |
| 修改分頁或操作 | `SettingsView.swift` 管理草稿、確認與教學；`DevicePanels.swift` 提供前三頁，`SystemPanels.swift` 提供後三頁，`SettingsControls.swift` 提供共用控制項 |
| 儲存及讀取 | `Configuration.swift` 管理設定檔原子寫入、SDK 搜尋與 AVD 設定；`DeviceRegistry.swift` 管理 `devices.json` 多裝置清單 |
| 切換或整理磁碟 | `DeviceController.swift` 與 `PlayerController.swift` 控制作業生命週期；`StorageLocation.swift` 處理位置與離線鎖，`StorageCapacity.swift` 讀取容量，`DiskCompactor.swift` 處理轉換與置換 |
| 核對畫面及客體 | `Runtime.swift` 套用裝置名稱並讀取客體回報，`GuestFeatures.swift` 辨識渲染器，`VideoLink.swift` 計算擷取範圍，`DisplayView.swift` 顯示 HUD 和游標 |
| 快速啟動 | `Processes.swift` 的 `QuickBootSession` 決定是否載入快照，`Runtime.swift` 負責啟動、失敗重試與關機，`Configuration.swift` 核對殘留鎖 |
| 操控與文字輸入 | `DisplayView.swift` 接收 AppKit 事件，`GuestTextInput.swift` 管理組字，`GameInput.swift` 與 `Keymap.swift` 轉換觸點，`VideoLink.swift` 依畫面旋轉轉換座標並送至 Go Bridge |

[Swift 核心測試](../../Tests/NyxPlayerTests)涵蓋模型和檔案安全；[設定預覽](../../Tests/Integration/SettingsPreviews.swift)和[開機測試](../../Tests/Integration/PlaySmoke.swift)分別檢查 Mac 端與 Android 行為。
