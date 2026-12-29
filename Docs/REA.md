# MuMuPlayer Pro 觀察紀錄

本機參考版本為 MuMuPlayer Pro 1.10.8，build 1010008000，識別碼 `com.netease.mumu.nemux-global`。使用 REA 讀取本機套件資訊、原生介面結構和可見視窗。另以使用者提供的六張設定圖核對欄位。未修改 MuMu 套件、原裝置、授權或訂閱。

## 參考依據

- [MuMuPlayer Pro Mac 官網](https://www.mumuplayer.com/google_mac/) 將 Apple Silicon Mac 列為目標。Nyx Player 的交付版本為 arm64。
- [Mac 工具列說明](https://www.mumuplayer.com/help/mac/customize-toolbar.html) 顯示音量、鍵盤及其他操作的位置。Nyx Player 選用返回、主畫面、最近使用、音量、鍵盤和 Google Play 入口。
- [MuMu 開發者支援](https://www.mumuplayer.com/help/mac/developer-support-function.html) 記載 CLI 與 ADB 管理功能。Nyx Player 使用自己的本機 ADB server，不會呼叫 MuMu 的管理指令變更設定。
- [Android 官方 AVD 說明](https://developer.android.com/studio/run/managing-avds) 用於確認 Play 系統映像及權限限制。渲染選擇依據 [Android Emulator 硬體加速說明](https://developer.android.com/studio/run/emulator-acceleration) 和本機登入頁實測。

## 直接觀察

| REA 檢查 | 證據 ID | 結果 |
| --- | --- | --- |
| 主程式 `inspect_plist` | `ev_4a71eef3c7f9415afaed21566e156d0c9303052d5f3a8eceaecddf12c42f7b38` | 版本與 bundle ID 如上 |
| 主程式 `inspect_macho` | `ev_704978ca2b40f12ae8647c5214514a811fc840ff6e84de3a23bc1facc4e83387`、`ev_9598ea22f019772dded60d7866146081de54191405ee05584e3bfd7d6ebc591b` | arm64 Mach-O |
| 主程式依賴 | `ev_f8a95db38b69ae5331199afc33f04273bb21ffdc823c01c68aa7b95999110bf7` | 出現 AppKit、SwiftUI、MetalKit |
| 原生類別中繼資料 | `ev_b744fb00a022e3331d38b3cca93cef29915172070954ee176d8bc2aea236d549` | 可見 ManagerMainWindow、ManagerMainToolbar、ManagerPerformanceSettingViewController、ManagerDeviceSettingViewController |
| 管理器 `observe_native_ui` | `ev_8d237b091e2dbda2127c3cf8cdc86d4d52f79e951ef7ac74aec6f46b87de11f6` | 深色視窗約 608 × 184 pt、頂欄約 38 pt、裝置縮圖約 192 × 108 pt、裝置編號、規格、啟動與更多選項 |
| 原程式啟動入口 | `ev_939313f6c97e20384b16ba5329d9267ce84cbea4ae7a38bcf2b110958680e489` | 當時出現 SVIP 購買畫面，觀察停於此處，沒有購買 |
| 內嵌裝置程式 | `ev_305ff7b4f927e1a43a6900c9b85b9a0462bca9fc7f2658a73cf843b55e0be0d4`、`ev_bb8d1e96f267420e01013204e918ed810b64e4d0209af034b433298fdee049a3`、`ev_553aab1f1ff3e60fda7833fdc16510050a64e748e5746ef363314514f591abb5` | 可見 MuMu Android Device.app、NemuMainWindow 與裝置工具列相關類別 |

參考的兩個可執行檔 SHA-256 如下，供辨識觀察版本。

| 主體 | SHA-256 |
| --- | --- |
| MuMuPlayer Pro | `c3c16a362d91567d1b25788ad494ecf31305c9b1b803bf8966f0c01525b29014` |
| MuMu Android Device | `f694541f325f5073f516060469d0497a280377bca487a950e26e89745380cde7` |

本機 `resolution_preset.json` 前四個平板選項依序是 3840 × 2160／540、2560 × 1440／360、1920 × 1080／280、1600 × 900／240。手機前四項為 2160 × 3840／720、1440 × 2560／480、1080 × 1920／360、900 × 1600／300。`phone_prop_preset.json` 中可核對 OnePlus Ace 3 的入網型號 PJE110。參考畫面所示的 IMEI、電話號碼與個人路徑未收入這份文件。

## 設計判斷與未知項目

管理器與裝置視窗分工的判斷來自類別名稱和畫面。Nyx Player 以 SwiftUI、AppKit、Android SDK、獨立的 Android 桌面與 Go 影像橋接實作，不載入 MuMu 執行檔、磁碟或圖示。六頁依參考圖排列，另加儲存、取消、系統資訊及待接入標記。幻夜幽境背景與 Nyx 銀月月蝕標誌為獨立製作。

原程式的內部設定套用順序、完整遊戲相容清單、訂閱後裝置執行流程，以及不同版本對自訂 GPU 和幀率代碼的解讀都未驗證。私人 JSON 匯出只測試產出欄位，不承諾 MuMu 能匯入。驗收以 [Nyx Player 的實際狀態](Settings-Status.md) 為準。
