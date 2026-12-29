# 修改設定的驗證規則

- 新增偏好時保留既有 v1 檔案的讀取方式。擴充 `SettingsFeature.support` 和對應 UI，動作透過 `SettingsAction` 路由。同步更新[設定狀態表](../Settings-Status.md)；每個代號一列，前兩欄為代號及狀態。
- 先驗證，再將允許的欄位傳給 `RuntimePlan`。不要把 IMEI、私人匯出內容、ADB 金鑰或登入資料寫入日誌、錯誤訊息及測試報告。
- 執行 `Scripts/test-core.sh` 和 `Scripts/preview-settings.sh`。沒有 XCTest 時須把新測試註冊至 `CoreTestMain.swift`。新增核心檔案也要檢查兩支手列編譯檔案的腳本：`test-core.sh`、`smoke-play.sh`。
- Android 整合測試先跑 `Scripts/build.sh`，再跑 `Scripts/smoke-play.sh`。只用腳本建立的臨時裝置，不要指向已安裝 App 或已登入的正式 AVD。正常測試使用記憶體替身；加測鑰匙圈的命令見[驗證紀錄](../Verification.md)。
