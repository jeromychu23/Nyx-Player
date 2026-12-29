# 設定如何生效

1. `SettingsView` 保留 `PlayerSettings` 草稿。切頁不落盤，取消不改偏好；離線整理確認後獨立執行。
2. `DeviceController` 先驗證草稿與裝置位置，確認老闆鍵可用。偏好檔留在原設定目錄，切換主裝置的儲存位置不會搬走設定檔。
3. `PlayerFiles` 在 `settings.lock` 下建立 0600 暫存 JSON 並以 `rename` 原子置換 `settings-v1.private.json`。
4. 儲存成功才套用主機偏好，並由 `PlayerController.syncAfterSettingsChange` 更新 `devices.json` 與所有實例共用的全域偏好（老闆鍵、游標、禁止 App 小睡與退出策略）。下次啟動再次讀取設定，驗證後產生 `RuntimePlan`；畫質教學也讀取同一計畫的有效尺寸、後端及上限。

## 快速啟動

效能頁的 `quickBoot` 預設關閉。開啟後，`Runtime` 取得裝置鎖並寫入 AVD 設定，`QuickBootSession` 比對硬體、GPU 後端、SDK 版本，以及快照和資料磁碟的檔案資訊。只有上一次正常關機留下的有效記錄才允許還原。

啟動前會將 `quick-boot.receipt` 清空。若此時中斷，下一次直接冷開機。還原期間若在就緒前出錯，最多再冷開機一次。收到關機要求、Android 曾就緒、模擬器正常退出且產生新快照後，才會重新寫入記錄。關閉選項後下次開機會移除受管的 `default_boot`，不清除其他具名快照或 Android 使用者資料。

## 離線整理

`DiskCompactor` 取得 `session.lock` 並確認 SDK 沒有 `hardware-qemu.ini.lock`。核對映像版本、QCOW2 標頭、基底檔與剩餘空間後，將資料磁碟轉至 AVD 內的私人暫存目錄。

只有配置區塊減少、虛擬容量相符、`qemu-img check` 與 `compare` 成功的輸出才可置換。同步寫入後再次確認 SDK 鎖與來源檔案狀態，最後用同磁區 `rename` 提交。整個過程不先移除原檔，也不改寫基底磁碟。
