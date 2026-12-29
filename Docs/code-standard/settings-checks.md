# 修改設定的驗證規則

- 新增偏好時保留既有 v1 檔案的讀取方式。擴充 `SettingsFeature.support` 和對應 UI，動作透過 `SettingsAction` 路由。同步更新[設定狀態表](../Settings-Status.md)；每個代號一列，前兩欄為代號及狀態。
- 先驗證，再將允許的欄位傳給 `RuntimePlan`。不要把 ADB 金鑰或登入資料寫入日誌、錯誤訊息及測試報告。
- 執行 `Scripts/test-core.sh` 和 `go -C Bridge test -race -count=1 ./...`。沒有 XCTest 時須把新測試註冊至 `CoreTestMain.swift`；新增核心檔案也要檢查手列編譯檔案的 `Scripts/test-core.sh`。
- 本機封裝與驗證可執行 `Scripts/build.sh` 與 `Scripts/verify-release.sh`。手動測試一律使用臨時裝置，不要指向已安裝 App 或已登入的正式 AVD。
