# REA Player 效能優化與後續實作執行計劃（Plan）

> **狀態**：Phase 1／2 仍有待驗項目。Phase 2.5 自訂按鍵待實際遊戲驗收。Phase 3 已通過隔離驗收。Phase 4 已完成實作與音訊評估，Quick Boot 通過隔離驗收，商店及遊戲操作仍待驗證。Phase 5 已完成實作並通過隔離驗收（本機尚未安裝可選的 `google_apis` 映像與 Apple Developer ID 憑證，已覆蓋單元測試、模擬 SDK 隔離測試與 fail-closed 發布檢查）。未勾選的門檻不視為通過。
> **初次盤點**：2026-12-25；**隔離測試更新**：2026-12-29。第一節為優化前基線。
> **診斷基準環境**：Apple M5 Pro (18 核心 / 48 GB RAM)、macOS、Android Emulator 37.3.10、API 37.0 Google Play arm64-v8a、運行實測遊戲 `com.neowizgames.game.browndust2`

---

## 一、模擬器 CPU 過載根因診斷（實測證據）

根據實機 `btop`、`ps -M`、`sample`、`hardware-qemu.ini` 與客體 `dumpsys SurfaceFlinger` / `top` 取樣，目前 `qemu-system-aarch64-headless` 單一程序佔用 **1167.7% CPU（約 12 顆滿載核心，整機 18 核全達 77%–94%、溫度 80–95°C、Load Avg 27.03）**，根因分為四層：

### 1. [P0 致命] Headless `-gpu auto` 靜默退化為 18 執行緒 CPU 軟體渲染（Lavapipe / LLVMpipe）
- **實測啟動指令**：
  `qemu-system-aarch64-headless -avd REA_Tablet -no-window ... -cores 4 -memory 6144 -gpu auto -vsync-rate 120`
- **實測結果**：
  - `REA Player 64GiB/.android/avd/REA_Tablet.avd/hardware-qemu.ini` 被 Emulator 37.3.10 解析為 **`hw.gpu.mode = lavapipe`**。
  - 客體 `SurfaceFlinger` 回報 `ANGLE (SwiftShader)`，主機端 `sample` 抓到 **18 條 `llvmpipe-0` ~ `llvmpipe-17` 軟體光柵化執行緒**（等於主機全部核心數），每條各佔 **37%–44.4% CPU（合計 ~750%+ CPU）**，另加 `VkDecoder` 與 4 條 vCPU 執行緒（~130%）。
- **程式碼位置**：
  - `Sources/REAPlayer/SettingsModel.swift`：`PerformancePreferences.fastGPU` 預設為 `false`。
  - `Sources/REAPlayer/Processes.swift` (`emulatorArguments`) 與 `Sources/REAPlayer/Configuration.swift` (`configure`)：未開啟 `fastGPU` 時送出 `-gpu auto`，搭配 `-no-window` 在 macOS Emulator 37.3.10 會自動放棄主機 Metal/GPU 並啟用 `lavapipe`。
  - 歷史原因（`Docs/Verification.md`）：早期強制 `-gpu host` 時 Google 登入 WebView 曾遇 EGL 組態失敗，當時直接退回 `-gpu auto`，未針對 Emulator 37.3.10 的 Vulkan/Metal 後端（`MoltenVK` / `KosmicKrisp` / `GuestAngle`）做相容性定位與修復。

### 2. [P0 嚴重] 客體 2K@120Hz 渲染與主機 1600×900@60FPS 擷取嚴重錯配（浪費 5.12× 算力）
- **現況**：
  - `Configuration.swift` (`Profile.defaultProfile`) 預設開機為 **`2560 × 1440`、`refreshRate = 120`（`-vsync-rate 120`、`peak_refresh_rate = 120.0`）**。
  - 但 `VideoLink.swift` 在一般模式（`enhancedGraphics == false`）會將擷取上限裁切為 **`1600 × 900 @ 60 FPS`**。
- **浪費計算**：
  - 像素數：`2560×1440 (3.69M)` vs `1600×900 (1.44M)` = **2.56×**
  - 更新率：`120 Hz` vs `60 FPS` = **2.0×**
  - 總計客體 SurfaceFlinger、Composer3（30.7% guest CPU）、遊戲引擎與 QEMU 渲染端額外白做 **5.12× 渲染與合成工作**，還要由 QEMU 在 CPU 端軟體縮放後才丟棄一半影格。

### 3. [P1 高耗] 無壓縮 RGBA8888 逐幀多段拷貝串流 + 背景未真正停止擷取
- **現有影像管線瓶頸**：
  1. `Bridge/main.go` 呼叫 `StreamScreenshot(RGBA8888)`：每幀 `1600×900×4 = 5.76 MB`（高畫質 2K 模式為 **`14.75 MB/幀`**），60 FPS 等於 **345 MB/s**（2K@120FPS 達 **1.77 GB/s**）。
  2. 資料歷經：**GPU/Lavapipe 讀回 → CPU 縮放 → Protobuf 序列化 → Localhost TCP gRPC → Go 反序列化 → 64KB stdout Pipe → Swift `FrameCodec.frame()` 每幀 `Data(count:)` 重新配置記憶體 → `CGDataProvider`/`CGImage` → `DispatchQueue.main.sync` 阻塞主執行緒 → `CALayer` 再次上傳紋理**。
  3. **SDK 已原生支援零拷貝 `ImageTransport.MMAP`**（位於本地 SDK `emulator_controller.proto` L1601–L1619），但 `Bridge/proto/emulator_controller_min.proto` 尚未接入。
- **背景節流設計缺陷**：
  - `SettingsModel.swift` 中使用者目前設定 `throttleInBackground = false`，且即使開啟，現有實作僅讓 `Bridge` 改為 `5 FPS`，**完全沒有在最小化／遮蔽／隱藏時暫停 `StreamScreenshot`（0 FPS）**。
  - `Bridge/main.go` 在 `stream.Recv()` 前 `time.NewTimer(delay)` 會讓 server-streaming 在 HTTP/2 緩衝區堆積舊幀，不僅延遲高，模擬器端仍持續進行截圖讀回。

### 4. [P2 中耗] 客體背景硬體與多餘感測器輪詢
- `hardware-qemu.ini` 啟用了 `light / pressure / humidity / proximity / magnetic_field / gyroscope / temperature` 等 7 種虛擬感測器，實測客體 `android.hardware.sensors-service.multihal` 持續吃掉 **7.6% guest CPU**，加上高頻 VSync IRQ 導致 guest `78%–88% irq` 與 `kworker` 34.6%。
- 預設開啟 `GLPipeChecksum = on`（逐次 GL 傳輸校驗）與關閉 `AsyncComposeSupport = off`，在高畫質 3D 遊戲場景增加 Host–Guest 同步開銷。

---

## 二、目標系統架構設計

### 1. 現況（As-Is）vs 優化後（To-Be）渲染與串流架構

```mermaid
flowchart LR
    subgraph AsIs["現況架構 (CPU ~1167% / 84% 整機)"]
        direction LR
        G1["Android Guest<br/>2560x1440 @ 120Hz<br/>7 種虛擬感測器常開"] --> Q1["QEMU Headless<br/>-gpu auto -> Lavapipe<br/>18x llvmpipe CPU 執行緒"]
        Q1 -->|"RGBA8888 345MB/s<br/>Protobuf/TCP"| B1["REA-Bridge (Go)<br/>Sleep 節流 / 舊幀堆積"]
        B1 -->|"64KB Pipe 拷貝"| S1["Swift FrameCodec<br/>每幀 Data malloc + CGImage<br/>main.sync -> CALayer"]
    end

    subgraph ToBe["優化目標架構 (預期 CPU < 150%–250% / 整機 < 15%)"]
        direction LR
        G2["Android Guest<br/>解析度/更新率與模式對齊<br/>停用無用感測器"] --> Q2["QEMU Headless<br/>Apple Silicon Host GPU<br/>(Metal / MoltenVK / KosmicKrisp)<br/>+ 軟體備援 LP_NUM_THREADS 上限"]
        Q2 -->|"ImageTransport.MMAP<br/>共享像素"| M2["mmap Shared Frame Buffer<br/>Bridge 透過 stdout 傳 24 B metadata"]
        M2 -->|"Metal 讀取共享記憶體"| S2["Swift MetalFramePresenter (CAMetalLayer)<br/>三緩衝 MTLTexture + 非阻塞最新幀替換<br/>最小化/遮蔽 -> 暫停串流 0 FPS"]
        Q2 -.->|"gRPC 控制訊號<br/>Touch/Key/IME/Wheel"| B2["REA-Bridge (Go)<br/>控制面 + MMAP 通知"]
    end
```

### 2. 核心模組分層與職責調整

| 模組 | 檔案 | 架構職責變更 |
| --- | --- | --- |
| **GPU 與硬體設定層** | `Configuration.swift`, `Processes.swift`, `GuestFeatures.swift` | 1. 導入 `GPUMode` 策略（`autoHardware` / `hostMetal` / `softwareSafe`），優先啟用 Apple Silicon 硬體 GPU。<br>2. 軟體備援模式強制注入 `LP_NUM_THREADS`（上限 `min(cores, 4)`）避免 18 核全爆。<br>3. 關閉未使用的虛擬感測器（`hw.sensors.*=no`）。<br>4. 對齊 `hw.lcd.width/height/vsync` 與主機擷取規格，消除 5.12× 冗餘渲染。 |
| **零拷貝影像橋接層** | `Bridge/proto/emulator_controller_min.proto`, `Bridge/main.go`, `VideoLink.swift` | 1. 擴充 proto 加入 `ImageTransport { channel = MMAP, handle = "file:///..." }`。<br>2. `REA-Bridge` 建立 `0600` 共享記憶體檔案交給 Emulator 直接寫入，stdout 僅傳遞固定長度 frame metadata（`seq, width, height, stride, flags`），消除 TCP 與 Pipe 的數百 MB/s 像素拷貝。<br>3. 支援 `active: false`（遮蔽／最小化）時**真正取消 `StreamScreenshot`**（0 FPS），背景降幀改採定頻 `GetScreenshot` 避免舊幀堆積。 |
| **原生 Metal 呈現層** | `DisplayView.swift` | 1. 以 `CAMetalLayer` / `MTLTexture`（或雙緩衝 `CVPixelBuffer`）取代每幀 `Data(count:)` + `CGImage`。<br>2. 改用非阻塞「最新幀覆蓋（Drop-Oldest）」佇列，移除 `DispatchQueue.main.sync` 避免阻塞讀幀執行緒。<br>3. 強化 `showFPS` HUD：同時顯示主機呈現 FPS、實際渲染器標籤（Apple GPU / Software 警告）與客體 FPS。 |
| **生命週期與節能策略** | `PlayerController.swift`, `Runtime.swift` | 1. 視窗狀態三段節能：`Foreground`（全速）→ `Background Visible`（5–10 FPS）→ `Minimized / Hidden / Occluded`（串流 0 FPS + 選配客體降頻 + 選配靜音）。<br>2. 新增 `Runtime.readReport()` 精準識別 `Apple GPU / MoltenVK / KosmicKrisp / Lavapipe / SwiftShader`，軟體渲染時在 UI 顯示效能警示。 |
| **離線磁碟與儲存層** | `StorageLocation.swift`, `StorageCapacity.swift`, 新增 `DiskCompactor.swift` | 1. 封裝 SDK `qemu-img convert -O qcow2` 離線整理，複用 `OfflineLock`、backing-file 檢查與暫存原子置換，失敗自動回滾。<br>2. 加入外接磁碟卸載偵測與健康檢查。 |
| **多裝置與快照演進層** | `Processes.swift`、`Runtime.swift`、`DeviceRegistry.swift`、`DeviceController.swift`、`SystemDiskOverlay.swift` | 1. 以 `DeviceRegistry`（`devices.json`）與每裝置獨立 `DeviceController` 取代單一 `REA_Tablet`，支援新增、複製、加入既有目錄、重新命名、刪除與同時多開（獨立 AVD、進程內 `PortLease` 與 `DeviceLock`）。<br>2. 支援可選 Quick Boot 快照（硬體規格、Root／可寫系統盤變動或異常時自動降級冷開機）。<br>3. 支援隔離式開發者（`google_apis`）裝置與系統磁碟差異層一鍵還原。 |

---

## 三、全專案尚未實作／部分實作項目總盤點

### A. 六頁設定（Phase 3 驗收基準：29 項）

以 [SettingsFeature.support](Sources/REAPlayer/SettingsModel.swift) 為準，[六頁狀態表](Docs/Settings-Status.md)逐項列出最新操作與限制。下表只統計 Phase 3 的範圍，不含後續階段新增的設定。Phase 3 已接上磁碟整理、產生測試 IMEI 及高畫質教學，型號改於下次開機套用。

| 狀態 | 項數 | 適用範圍與後續限制 |
| --- | ---: | --- |
| 已接上 `.live` | 15 | 含五個操作、Host FPS／渲染器／Guest Hz、Retina 游標及外接位置偵測。老闆鍵仍固定為 ⌃⌥P。 |
| 下次開機 `.reboot` | 10 | 含型號、電話、尺寸、GPU 後端、更新率、瀏海與 ADB。實際系統型號仍由 Play 映像決定；高畫質目前是全域設定。 |
| 僅設定檔 `.profileOnly` | 2 | `imei` 儲存於鑰匙圈，`gpu` 是匯出標籤；不傳給 Android。MuMu 實機匯入相容性未驗證。 |
| 未開放 `.locked` | 2 | `root` 關閉、`systemDisk` 唯讀。若要做開發模式，需使用獨立、無 Play 的測試映像，不解鎖正式裝置。 |

### B. 模擬器核心體驗與工程基建進度

| 類別 | 項目 | 現況缺口 | 規劃方向 |
| --- | --- | --- | --- |
| **輸入體驗** | 中文 / 非 ASCII 輸入與雙向剪貼簿 | AppKit 本機組字，確認後以 Android 剪貼簿貼上 Unicode。⌘C 僅讀回新的選取內容。 | 待商店搜尋及遊戲聊天實測。 |
| **遊戲操控** | 鍵鼠映射、多點觸控與手把支援 | 可自訂搖桿、拖曳及改綁技能鍵，已接入捏合、Option 拖曳和 GCController。 | 待實際遊戲與實體手把驗收。 |
| **啟動速度** | Quick Boot 快照（選配） | 效能頁可開啟，舊設定預設關閉。規格變更、異常關機或快照不符時冷開機。 | 更新 SDK 或系統映像後重測恢復相容性。 |
| **多裝置管理** | 多實例管理器（Multi-Instance） | 已實作 `DeviceRegistry`（`devices.json`）與多視窗 `DeviceController`，支援新增、複製、加入既有裝置、重新命名、刪除及同時啟動多台隔離裝置。 | 隔離雙開實測通過；後續可視需求擴充群組操作與資源配額提示。 |
| **音訊控制** | 最小化靜音 | 僅在狀態改變時透過 ADB 讀取媒體音量與確認切換。 | 已評估主機端控制，保留 Android 端靜音，理由見 Phase 4。 |
| **工程與交付** | 文件同步、Git 版本控制、自動化基準與簽章 | 已加入設定狀態對照測試。專案根目錄未見 `.git`，僅 ad-hoc 簽章（無公證），效能門檻仍待通過。 | 1. 以 `Scripts/bench-perf.sh`、`Scripts/bench-video.sh` 追蹤效能。<br>2. 同步更新 `Docs/Settings-Status.md` 與 `README.md`。<br>3. 視發布需求規劃 Developer ID 簽章與公證流程。 |

---

## 四、分階段執行計劃（Roadmap & Checklists）

### Phase 1（P0 — 立即止血）：GPU 硬體加速驗證與預設調優【最優先】
**目標**：將遊戲運行時 QEMU CPU 佔用從 **~1167%（12 核滿載）降至 < 250%（約 2–3 核）**，機身溫度回落至正常範圍，同時確保 Google 登入頁與 Unity 遊戲正常顯示。

#### 執行 Checklist
- [x] **隔離 AVD GPU 矩陣實測**（已執行 A–E，採用組合及未通過原因見下表）：
  - [x] 基準組 A：`-gpu auto`（記錄 Lavapipe 現況 CPU% / GPU% / 執行緒數）
  - [x] 測試組 B：`-gpu host`（預設 feature）
  - [x] 測試組 C：`-gpu host -feature Vulkan`（實測 MoltenVK / KosmicKrisp）
  - [x] 測試組 D：`-gpu host -feature -GuestAngle` 與 `-gpu host -feature ForceANGLE`
  - [x] 測試組 E：驗證 `-feature -GLPipeChecksum` 與 `AsyncComposeSupport` 對 CPU/穩定的影響
  - [x] 逐組檢查桌面、商店、登入頁焦點、非空白畫面與 EGL 記錄（**測完不等於各組相容**，結果如下）
- [ ] 所有候選組均無黑屏／EGL 錯誤。部分組合仍報錯，見下方重測紀錄。
- [x] **修正預設組態與安全防護**：
  - [x] 依實測最佳組合調整 `Processes.swift` 與 `Configuration.swift`，將硬體 GPU（`fastGPU = true`）設為預設，並保留「軟體相容模式」一鍵回退
  - [x] 軟體渲染模式自動注入 `LP_NUM_THREADS = min(profile.cores, 4)`，防止 Lavapipe 吃滿全部 18 核心
  - [x] 在 `Configuration.swift` 停用未使用的虛擬感測器（`hw.sensors.light / pressure / humidity / proximity / magnetic_field / magnetic_field_uncalibrated / gyroscope_uncalibrated / temperature = no`）
  - [x] 對齊預設更新率與解析度策略（預設客體 2K@60Hz，一般模式擷取上限 1600×900@60FPS）
  - [x] 更新 `Runtime.readReport()` 精準識別 `Apple GPU (Metal)`、`Lavapipe (CPU 軟體渲染)`、`ANGLE / SwiftShader`，軟體模式時於 `ⓘ` 與狀態列提示警告
- [x] **建立效能基準腳本**：
  - [x] 新增 `Scripts/bench-perf.sh` 自動量測並輸出 CPU%、執行緒數、渲染器與冷開機時間

#### 隔離 AVD 實測（2026-12-27～29）

先執行 `Scripts/build.sh`，再執行 `Scripts/bench-perf.sh --mode matrix --samples 8`；單組以 `--case selective` 等參數重跑。每組使用臨時 AVD、獨立 ADB 與全新 userdata。每個畫面取三次像素樣本並核對前景套件，登入只到帳號欄，不輸入憑證。矩陣遇到不相容組合會回傳非零。

| 組別 / `--case` | 結果與取捨 |
| --- | --- |
| A `software` | `auto` → Lavapipe / SwiftShader；暖機後 8 秒平均 CPU 102.8%，整機 GPU 59.2%，163 條執行緒，取樣含 4 筆 llvmpipe。登入可見，僅作相容備援。 |
| B `default` | 裸 `host` 可顯示桌面與商店，未找到登入欄。 |
| C `vulkan` / `molten` | 確認載入 KosmicKrisp / MoltenVK；單換 ICD 仍有 `EGL_BAD_CONFIG: no ES 3.1 support`。 |
| D `native` / `angle` | 關閉 GuestAngle 仍有 EGL 錯誤；ForceANGLE 退成 SwiftShader，登入頁焦點未通過。 |
| E `checksum` / `async` | 分別關閉 GLPipeChecksum、開啟 AsyncComposeSupport，登入都失敗。初測滑動 CPU 44.9% / 19.8%（裸 host 32.8%），開機背景負載不同，不據此調整預設。 |
| `host` / `login` | 原遊戲模式重現 EGL 錯誤；全域 GuestAngle + MoltenVK 可到帳號欄。 |
| `kosmic` | GuestAngle + Vulkan + 關閉 GLPipeChecksum。KosmicKrisp 26.1.99、ES 3.1、60 Hz。桌面、商店、登入頁各三幀非空白，帳號欄可見。開機及登入均未匹配 EGL 或崩潰記錄。未以此組驗證遊戲。 |
| **採用：`selective`** | 保留 Metal + MoltenVK，僅在未自訂驅動時為 Play 商店與 Google Play 服務指定 ANGLE。桌面、商店與帳號欄均可見，這三個畫面未匹配 EGL／崩潰錯誤。暖機 60 秒後 12 秒平均 QEMU CPU **16.3%**，148 條執行緒，llvmpipe 取樣 0。 |

GPU 數字為整機使用率。可用 `Scripts/bench-perf.sh --mode matrix --login-compat --case default` 重測 Google 套件的 ANGLE 設定。腳本分開保存開機與開機後的錯誤，任一階段失敗都回傳非零。重測 `selective` 時，SurfaceFlinger 在 REA 套用登入設定前曾於查詢 GPU 優先權時記錄 `EGL_BAD_ATTRIBUTE`。桌面、商店與帳號欄各三次取樣皆正常。這與 Chromium 缺少 ES 3.1 的 `EGL_BAD_CONFIG` 是兩個問題。

補測 Google 套件 ANGLE 後，`angle` 可見登入欄但實際退回 SwiftShader。`async` 與 `checksum` 縮短暖機後仍遇到 `EGL_BAD_CONFIG`。這兩組只作相容性診斷，不用於 CPU 比較。

#### 《棕色塵埃 2》實測（2026-12-28）

- 使用者確認已自行測試登入與遊玩，運行正常。另在臨時 64 GiB AVD 以訪客測試 2.41.13，確認 Apple M5 Pro、MoltenVK、2560 × 1440 @ 60 Hz。登入動畫取樣 8 秒、241 幀，未見黑屏。綠色像素（G 比 R 和 B 各高逾 38）只出現在 Google 圖示區域，未在雪花和角色周圍檢出綠塊。
- 僅計算該 QEMU 的 CPU 時間差。標題動畫含條款視窗為 90.33 CPU 秒 / 30.019 秒 = **300.91%**，訪客下載期間的開場動畫為 91.18 CPU 秒 / 30.013 秒 = **303.80%**。兩者均低於 350%，相對歷史 1167.7% 低約 74%，未達 250%。取樣時另有測試並行，未接前景 MMAP 串流，舊基準缺同場景紀錄，不能推論戰鬥中的降幅。使用者確認後已停止下載並移除測試裝置。

#### Phase 1 驗收 Checklist
- [x] `qemu-system-aarch64-headless` 無 `llvmpipe-*` 滿載，閒置 CPU < 50%
- [ ] 遊戲負載 CPU 下降 **≥ 65%**（從 ~1167% 降至 < 350%，目標 < 250%）
- [x] Google Play 商店、Google 帳號登入 WebView、REA 桌面與遊戲畫面均正常無閃爍／黑屏（預設後端，遊玩由使用者確認）
- [x] `Scripts/test-core.sh`、`go -C Bridge test -race` 與 `Scripts/smoke-play.sh` 全部通過

---

### Phase 2（P1 — 影像管線重構）：MMAP 零拷貝 + Metal 渲染 + 真背景休眠
**目標**：消除 345–1770 MB/s 的像素拷貝與主執行緒卡頓，並讓背景／最小化時接近零負載。

#### 執行 Checklist
- [x] **零拷貝 `ImageTransport.MMAP` 協定升級**：
  - [x] 更新 `Bridge/proto/emulator_controller_min.proto`（加入 `ImageTransport` 與 `GetScreenshot`）並重新產生 `.pb.go`
  - [x] `Bridge/main.go` 於裝置隔離暫存目錄建立 `0600` 共享記憶體檔，以 `ImageTransport{Channel: MMAP, Handle: "file://..."}` 串流
  - [x] `Bridge` stdout 改為輸出固定長度 frame metadata（`seq, width, height, stride, flags`），`VideoLink.swift` 直接 `mmap` 讀取像素
  - [x] 實作啟動探測與自動優雅降級機制（若 Emulator 不支援 MMAP 則無縫退回既有串流）
- [x] **Swift `DisplayView` 遷移至 Metal**：
  - [x] 以 `CAMetalLayer` + 三緩衝 `MTLTexture` 取代每幀 `Data(count:)` 配置與 `CGImage` 包裝
  - [x] 移除 `DispatchQueue.main.sync`，改採非阻塞「最新幀覆蓋（Drop-Oldest）」同步機制
- [x] **三段式背景節能與節流修正**：
  - [x] 將 `throttleInBackground` 預設改為 `true`
  - [x] **最小化 / 隱藏 / 完全遮蔽**：真正取消 `StreamScreenshot`（**0 FPS**），回前景時自動重連
  - [x] **失焦但可見**：改以定頻 `GetScreenshot`（5 FPS）取代 `StreamScreenshot` + `sleep`，消除 HTTP/2 舊幀堆積
  - [x] 評估並實作影像暫停時透過 ADB 將客體 `peak_refresh_rate` 上限降至 30 Hz（離開暫停時恢復原設定）

#### Phase 2 驗收 Checklist
- [ ] `REAPlayer` + `REA-Bridge` 合計 CPU 佔用 < 3%（60 FPS 前景串流）
- [x] 無每幀大量記憶體配置抖動（Instruments / `vmmap` 確認）：30 秒取樣期間 Metal 緩衝槽維持 3 個，未見影格大小的持續配置。
- [x] 最小化後 2 秒內停止影格傳輸；還原後再次呈現新幀
- [ ] 從要求還原到新畫面 ≤ 200 ms（含系統動畫，舊版 568.6 ms，新版待前景實測）
- [x] Go `test -race` 與 Swift 核心測試完整覆蓋 MMAP、降級路徑與三段節能狀態機

#### 本次修改與驗證（2026-12-29）

- 管理器的 ▶、縮圖和雙擊裝置名稱共用 `navigate()`。隔離測試不傳 `--home`，確認預設進入 REA 主頁（`DEFAULT_HOME_OK`）。另用打包版桌面 APK 連續測兩次開機。首次進入主頁，手動開啟商店後再按一般啟動仍停留在商店，從商店關機重開後回主頁（`DEFAULT_HOME_REBOOT_OK`）。每次都連續八次核對 Android 前景套件。商店仍可由 ＋、⌘P 或 `--play` 開啟。
- 對齊的 MMAP 畫面由 Metal 讀取唯讀映射，使用 GPU blit 複製到有完成追蹤的三緩衝。無法使用映射或列寬不符時保留 CPU 複製。獨立探針在 GPU 完成後讀回 255 種不同的中心像素值。
- 僅為 MMAP Bridge 設定 `GOMAXPROCS=1`。本機 gRPC 測試每輪送出 720 筆通知，預設 CPU 1.26–1.29%，單一 Go 執行核心 1.03–1.04%，兩者約 60 筆／秒。此數字只涵蓋 Bridge。
- 裝置視窗還原時移除 Dock 縮圖並重新顯示原視窗。三次 AppKit 呼叫均保留原內容與尺寸，約 1.0–1.5 ms 返回。Mac 鎖定時沒有可見畫面，無法驗收第一張新幀或前景合計 CPU。驗收只計入 `presentedTime > 0` 的新幀，保留原門檻。
- Swift 核心 77 項、3662 個斷言、Go race、vet、App 簽章與雙開機 `PLAY_SMOKE_OK` 均通過。硬體模式確認 Apple GPU、60 Hz、MMAP、三段休眠與主頁／商店切換。軟體備援重啟後保留 APK、使用者檔案及設定。

#### 修改前的前景與最小化實測（2026-12-28）

`Scripts/build.sh` 後執行 `Scripts/bench-video.sh`，保持測試視窗在前景。測試只在臨時 QA 套件中替換桌面為隨 VSync 重繪的 Android 測試畫面，走實際 AppKit 視窗、MMAP 與 Metal。舊版按呈現 callback 計數，未排除時間戳為零的幀。

- 客體 2560 × 1440 @ 60 Hz、擷取 1600 × 900。30 秒內接收與呈現 callback 均為 **59.92 FPS**。按兩個程序的 CPU 時間差計算，Player 4.17% + Bridge 1.12% = **5.29%**，高於 3%。
- `vmmap -summary`：取樣起訖 Player 179.6 → 179.8 MB、Bridge 10.4 → 11.2 MB。固定尺寸下重用 Metal 緩衝；MMAP 消除管線傳輸像素，仍需快照複製以免 GPU 讀到覆寫中的畫面。
- 最小化第 2–3 秒收到 0 幀。AppKit 還原動畫 544.9 ms，視窗還原通知後 **23.6 ms** 呈現第一張新幀。未改動 macOS 全域動畫設定。
- Swift 核心 68 項、492 個斷言通過；Go race、雙開機 Play 冒煙測試通過。覆蓋開機中最小化、恢復影像、切回軟體模式時移除自管 ANGLE 設定，以及串流失敗不會無限重試。

---

### Phase 2.5：自訂遊戲按鍵
**目標**：不用手改 JSON，即可在遊戲畫面設定方向與技能鍵。已實作；隔離 Android 觸控測試通過，實際遊戲待驗。

#### 執行 Checklist
- [x] 沿用「裝置 → 編輯鍵盤映射」與 `KeymapOverlayView`，可分別選取搖桿的上、下、左、右並按實體鍵改綁；提示依實際鍵位更新，不寫死 WASD。保留拖曳中心，增加半徑調整。
- [x] 沿用技能鍵新增、拖曳、改鍵、刪除；以實際畫面範圍儲存比例座標，排除黑邊，調整視窗、旋轉與切換解析度後仍對準。
- [x] 方向鍵與技能鍵共用衝突檢查，重複、保留快捷鍵或不支援的鍵須提示且不覆寫；新增自動挑未使用的鍵。滑鼠、搖桿及同時按下的技能鍵各用獨立觸點。
- [x] 編輯使用草稿；「取消」或 Esc 丟棄修改，「重置」只改草稿。「完成」驗證並原子寫入 `keymap.json`，成功才套用，失敗保留舊配置並可重試；相容既有 v1 設定。
- [x] 編輯、失焦、切換映射或關機時釋放所有觸點，編輯時不把捕捉到的按鍵送入遊戲；關閉映射後恢復一般輸入與貼上。

#### Phase 2.5 驗收 Checklist
- [x] 單元測試：方向改綁、斜向與反向、長按、重複鍵、舊檔載入、取消、寫入失敗及重新啟動還原。
- [x] 隔離 Android 觸控測試：`Scripts/bench-video.sh --keymap` 通過。於測試桌面點選方向、驗證保留快捷鍵與 Esc、改綁四方向，刪除 J 並新增、拖曳 F。調整視窗後，橫向 2560 × 1440、直向 1440 × 2560 都收到 ↑ + Space + F 三點命中，切窗後收到最後的 `ACTION_UP`。
- [ ] 隔離遊戲實測：改用方向鍵移動並同時按兩個技能鍵；縮放、旋轉、切窗後位置正確且不黏鍵。

---

### Phase 3（P1–P2 — 補齊設定視窗未實作項目與文件同步）
**目標**：解除設定視窗中可安全開放的灰色停用項目，補齊 `.profileOnly` 缺口，並同步所有文件。

#### 執行 Checklist
- [x] **`compactDisk`（磁碟整理）**：
  - [x] 新增 `DiskCompactor.swift`，複用 `OfflineLock` 與 `hardware-qemu.ini.lock` 離線檢查
  - [x] 壓縮前檢查目標磁區剩餘空間（≥ 原檔大小 + 2 GB）
  - [x] 呼叫 SDK `qemu-img convert -O qcow2` 至同磁區暫存檔 → 驗證 qcow2 header → 原子置換並回報釋放空間（失敗自動還原）
  - [x] 開放「數據」頁「整理」按鈕、進度遮罩，以及運行中提示關機後整理流程
- [x] **`generateIMEI`（IMEI 重新產生）**：
  - [x] 實作符合 Luhn 校驗碼的 15 位測試 IMEI 產生器與驗證提示
  - [x] 開放「裝置」頁重新產生按鈕，已有值時跳覆蓋確認，取消可還原草稿
- [x] **`graphicsGuide`（高畫質適配教學）**：
  - [x] 建立內建教學視窗（涵蓋 GPU 模式、解析度／FPS 建議、WebView 與遊戲相容性說明）
  - [x] 開放「顯示」頁「點此看教學和適配遊戲」連結
- [x] **補齊既有設定缺口**：
  - [x] `Configuration.swift` 與 `Runtime.swift` 改讀使用者設定的品牌／型號（移除寫死 `OnePlus` / `Ace 3`）
  - [x] 擴充預設手機型號清單與入網型號對應驗證
  - [x] `showFPS` HUD 補上渲染器摘要（Apple GPU / Software）與客體幀率參考
  - [x] `customCursor` 改用獨立製作的 Retina 游標圖示（取代系統 `.crosshair`）
  - [x] `customDirectory` 加入外接磁碟未掛載／拔除偵測與友善錯誤復原提示
  - [x] 評估並實作 `imei` 的 macOS Keychain 儲存與舊檔自動遷移
- [x] **文件同步**：
  - [x] 全面同步更新 `Docs/Settings-Status.md`、`README.md` 與 `Docs/Verification.md`（使 29 項狀態與程式碼 100% 一致）

#### Phase 3 驗收 Checklist
- [x] 隔離測試裝置執行磁碟整理前後皆能正常開機，App 與使用者資料完整且體積確實縮減
- [x] 產生的 IMEI 100% 通過 Luhn 校驗且不外洩至日誌／一般報告
- [x] 所有新開放控制項補齊 Swift 單元測試與 `Scripts/preview-settings.sh` 預覽驗證
- [x] 文件與實際 UI／程式碼狀態零落差

#### Phase 3 隔離驗收（2026-12-29）

- `Scripts/smoke-play.sh`：兩次開機皆進入 Play 商店。離線整理後已配置空間從 2,279,141,376 減至 2,227,367,936 bytes（回收 51,773,440 bytes）。重開核對桌面 APK 路徑、使用者檔案及設定，確認套用 Samsung Galaxy S24 Ultra。
- `Scripts/test-core.sh`：77 項、3,664 個斷言、0 失敗，包含 1,000 組獨立 Luhn 檢查、覆蓋取消、鑰匙圈異常與整理失敗保留原檔。一般設定與執行計畫不含 IMEI；三份測試輸出未出現完整號碼。
- `REA_TEST_KEYCHAIN=1 Scripts/preview-settings.sh`：六頁與教學共七張預覽，驗證隔離鑰匙圈遷移、更新及清除，模擬卸載與重掛，檢查 Retina 游標、Host FPS、渲染器與 Guest Hz。Guest 是開機時 SurfaceFlinger 回報的更新率，並非遊戲幀率。
- [設定狀態表](Docs/Settings-Status.md)中的 Phase 3 全部 29 項代號和狀態已納入 Swift 測試；[完整紀錄與未測情境](Docs/Verification.md)另列。

---

### Phase 4（P2 — 核心體驗升級：輸入、操控與啟動速度）
**目標**：大幅提升日常操作與手遊操控體驗。

#### 執行 Checklist
- [x] **中文 / Unicode 輸入與雙向剪貼簿**：
  - [x] 擴充 `emulator_controller_min.proto` 加入 `setClipboard` / `getClipboard`
  - [x] 支援 `⌘V` 貼上任意中文／Unicode 文字（突破目前僅支援 ASCII `0x20–0x7E` 限制）
  - [x] 規劃並實作 macOS 中文輸入法直打路徑（`NSTextInputClient` 本機組字與剪貼簿輔助）
- [x] **多點觸控與遊戲操控**：
  - [x] 實作雙指縮放（觸控板捏合／Option+拖曳轉換為雙點 `TouchEvent` `Identifier: 0, 1`）
  - [x] 基礎鍵鼠映射覆蓋層（WASD、技能鍵與 JSON 編輯）；完整自訂按鍵驗收移至 Phase 2.5
  - [x] 評估並接入 macOS `GCController` 遊戲手把轉發
- [x] **Quick Boot 快照模式（選配）**：
  - [x] 新增選配「快速啟動（Snapshot）」設定項
  - [x] 實作硬體規格變更／異常關機自動清除快照並安全降級冷開機機制
- [x] **低延遲音訊控制**：
  - [x] 評估以主機端音訊控制取代 `GuestAudioSilencer` 的 ADB `dumpsys audio` 輪詢

#### Phase 4 驗收 Checklist
- [ ] macOS 可直接貼上與輸入繁體中文至 Google Play 搜尋框與遊戲聊天框
- [ ] 雙指縮放與自訂鍵位映射於實機遊戲可穩定觸發且無殘留按鍵卡死
- [x] Quick Boot 開啟時二次開機時間明顯縮短，且切換規格或異常終止時不卡死開機

#### Phase 4 隔離驗證（2026-12-29）

- **輸入**：前景 AppKit 測試通過組字確認、Esc 取消、失焦清除及雙向複製。Android 設定搜尋欄收到「繁體中文第一二三四五」。調整連續貼上間隔後，五輪各七筆含繁中、英文、輪次數字及 🌟 的文字均逐字相符。Play 搜尋連結停在登入頁，未輸入帳密或進入遊戲聊天。
- **操控**：[前景 AppKit](Docs/Checks/Phase4-AppKit.txt) 驗證橫直向改綁方向加兩個技能、切窗釋放、Option 拖曳及模擬捏合。另有[八組直接輸入測試](Docs/Checks/Phase4-Input.txt)涵蓋模擬手把。Android 測試桌面均收到最後的 `ACTION_UP`。未測實體手把及遊戲。
- **Quick Boot**：五輪隔離測試通過。首次 19.41 秒，快照恢復 6.24 秒（相同 Android boot ID）。4 核改 2 核、強制終止及損壞快照後皆以新 boot ID 冷開機，分別為 9.42、9.71、8.63 秒。首次含桌面安裝，數字為本機單次觀測。[完整紀錄](Docs/Checks/Phase4-QuickBoot.txt)
- **音訊**：本機 CoreAudio SDK 的 `kAudioDevicePropertyProcessMute` 僅控制呼叫程序，音訊由 QEMU 子程序輸出。Emulator 37.3.10 的控制介面提供串流與注入，沒有獨立的播放靜音開關。保留客體靜音和手動音量優先的還原邏輯，只傳回 `STREAM_MUSIC` 區段。切換後最多檢查 10 次，平時不查詢。詳見[驗證紀錄](Docs/Verification.md)。

---

### Phase 5（P3 — 架構演進：多裝置、開發者映像與發布）
**目標**：支援多開／多裝置管理，以及隔離式的開發者 Root／可寫系統盤能力。

#### 執行 Checklist
- [x] **多裝置管理器（Multi-Instance Manager）**：
  - [x] 設計 `DeviceRegistry`（`devices.json`）取代單一寫死 `REA_Tablet`
  - [x] 支援於管理器新增、複製、重新命名、刪除與同時／分別啟動多個裝置（各自獨立 AVD、連接埠與 session lock）
- [x] **隔離式開發者映像模式（`root` + `systemDisk`）**：
  - [x] 支援選用非 Google Play 的 `google_apis` 測試映像建立獨立「開發者裝置」
  - [x] 僅於開發者裝置解鎖 `root` 與可寫系統磁碟（附寫入差異層與一鍵還原），Google Play 裝置維持嚴格鎖定
- [x] **工程治理與正式發布**：
  - [x] 確認 Git 版本控制策略與敏感檔（`.private` / AVD）忽略規則
  - [x] 視發布需求整合 Developer ID 簽章、Apple Notarization 與跨機驗證腳本

#### Phase 5 驗收 Checklist
- [x] 可同時管理並切換至少 2 台裝置（例如 16 GiB 測試機與 64 GiB 遊戲機），鎖檔與埠號完全隔離無衝突
- [x] 開發者裝置與 Google Play 裝置權限邊界清楚隔離，Play 裝置絕不允許誤開 Root／可寫系統盤
- [x] 全套件測試、整合冒煙測試與效能基準全部通過

#### Phase 5 隔離驗證（2026-12-29）

- **多裝置與同時雙開**：`Scripts/smoke-play.sh --multi-instance`（`MULTI_INSTANCE_SMOKE_OK`）透過 `DeviceRegistry` 在隔離目錄同時啟動 `#0 (REA_Tablet)` 與 `#1 (REA_Device_694d3d8f)` 兩台 Android 17 裝置（console `5584`/`5582`、ADB server `54020`/`54022`、gRPC `54021`/`54023`）。兩台皆以 Apple GPU (Metal) + MMAP 同時進入就緒狀態，驗證各自獨佔 `session.lock`、`emu avd name` 與非零影格，並正常關機無殘留鎖檔。
- **開發者映像隔離邊界**：`Scripts/test-core.sh`（90 項、3,889 個斷言、0 失敗）與 `Scripts/preview-settings.sh`（含 `manager-multi` 與 `developer-unlocked` 預覽）完整驗證 `AndroidSDK.locate(kind:)` 嚴格區分 `google_apis_playstore` 與 `google_apis`、`system-image-kind` 禁止跨類型重設、`PlayerSettings` 與 `RuntimePlan` 雙重禁止 Play 裝置開啟 Root／可寫系統盤，以及 `SystemDiskOverlay.reset` 離線清除 `system.img.qcow2`／`vendor.img.qcow2` 並保留 `userdata` 與重設 Quick Boot 快照。本機目前僅安裝 `google_apis_playstore` 映像，若需實機啟動開發者映像，請先透過 Android Studio SDK Manager 安裝 `google_apis` arm64-v8a 映像。
- **全套件、冒煙、基準與發布驗證**：`go -C Bridge test -race` 與 `vet`、`Scripts/smoke-play.sh`（`PLAY_SMOKE_OK`，離線壓縮回收 56,557,568 bytes）、`Scripts/smoke-play.sh --quick-boot`（`QUICK_BOOT_SMOKE_OK`，冷開機 16.69s → 快照恢復 5.74s）、`Scripts/bench-video.sh --text-direct --touch-direct`（`DEFAULT_HOME_OK` / `TEXT_DIRECT_OK` / `TOUCH_DIRECT_OK`）、`Scripts/bench-perf.sh --mode host --samples 5`（冷開機 11s、閒置 28.3%、操作 30.0%、0 llvmpipe）皆通過。`Scripts/release.sh --dry-run` 與 `Scripts/verify-release.sh` 驗證封裝、arm64 架構、零私密檔案外洩、ZIP 與 SHA-256，以及未提供 Developer ID／Notarization 憑證時的 fail-closed 行為（本機無 Developer ID 憑證，未送交 Apple 公證伺服器）。

---

## 五、風險控管與回退策略

| 風險項目 | 影響 | 緩解與回退策略 |
| --- | --- | --- |
| **`-gpu host` 在部分 WebView / 遊戲出現 EGL 或閃爍** | Google 登入失敗或畫面異常 | Phase 1 先在隔離 AVD 完整測完 Metal/MoltenVK/KosmicKrisp/ANGLE 矩陣；UI 保留「切換軟體相容模式（含 `LP_NUM_THREADS` 限流）」開關，隨時可一鍵切回。 |
| **`ImageTransport.MMAP` 撕裂或跨版本不相容** | 畫面撕裂或更新 Emulator 後失效 | MMAP 像素快照複製到三個 Metal 槽之一，等 GPU 完成才重用；啟動探測失敗回退 gRPC 像素串流。 |
| **磁碟整理（`compactDisk`）中途斷電或磁碟滿** | `userdata` 損壞導致資料遺失 | 嚴格離線鎖 + 目標磁區預檢可用空間（≥ 原檔大小 + 2 GB）+ 轉換至暫存檔驗證後才原子 rename，原檔失敗絕不刪除。 |
| **影響使用者現有 64 GiB 正式裝置** | 破壞已安裝遊戲與登入狀態 | 所有開發測試與效能壓測全程於隔離臨時目錄（`mktemp`）執行，不碰觸 `~/Library/Application Support/REA Player*`。 |

---

## 六、執行順序與待確認事項

1. **執行順序**：Phase 1 → Phase 2 → Phase 2.5（自訂按鍵）→ Phase 3 → Phase 4／5 → Final Check Phase。
2. **顯示預設**：客體 2560 × 1440 @ 60 Hz；一般模式擷取上限 1600 × 900 @ 60 FPS。
3. **Root / 可寫系統盤（Phase 5）**：這兩項在 Google Play 映像受限於 Google 政策無法啟用，是否維持鎖定（僅在未來獨立非 Play 開發映像才開放），還是現階段不需要開發映像？

---

## 七、Final Check Phase（未完成 Checklist 總驗收）

> **目的**：彙整 `Plan.md` 中所有尚未勾選的 **7 項驗收／執行 Checklist**（Phase 1 ×2、Phase 2 ×2、Phase 2.5 ×1、Phase 4 ×2），以可執行的前景實測與遊戲實測作為最終結案門檻。
> **前置條件**：Mac 須處於**已解鎖且螢幕開啟**狀態、測試視窗維持於**前景**、執行效能測試時不得與其他背景測試並行；所有隔離自動化測試皆不得碰觸正式裝置目錄。

### 總覽對照

| 編號 | 來源階段 | 未完成 Checklist 項目 | 驗收性質 |
| --- | --- | --- | --- |
| **FC-1** | Phase 1 執行 | 所有候選組均無黑屏／EGL 錯誤 | GPU 後端穩定性與結案決議 |
| **FC-2** | Phase 1 驗收 | 遊戲負載 CPU 下降 ≥ 65%（< 350%，目標 < 250%） | 實機遊戲負載效能基準 |
| **FC-3** | Phase 2 驗收 | `REAPlayer` + `REA-Bridge` 合計 CPU < 3%（60 FPS 前景） | 前景 MMAP + Metal 串流基準 |
| **FC-4** | Phase 2 驗收 | 最小化要求還原至首張新畫面 ≤ 200 ms | 前景最小化／還原延遲實測 |
| **FC-5** | Phase 2.5 驗收 | 隔離遊戲自訂按鍵、縮放／旋轉／切窗對準且不黏鍵 | 實機遊戲鍵鼠映射操作 |
| **FC-6** | Phase 4 驗收 | macOS 繁體中文輸入／貼上至 Play 搜尋框與遊戲聊天框 | 前景中文輸入法與雙向剪貼簿 |
| **FC-7** | Phase 4 驗收 | 實機遊戲雙指縮放、自訂鍵位與手把操作無殘留卡鍵 | 前景多點觸控與實體手把操作 |

---

### FC-1｜Phase 1：GPU 候選組穩定性與 EGL 記錄結案
- **對應項目**：`所有候選組均無黑屏／EGL 錯誤`
- **背景現況**：已選定 `selective`（Metal + MoltenVK，僅對 Google Play／Play Services 套用 ANGLE）為預設後端；其他診斷組（`default`、`vulkan`、`molten`、`native`、`angle`、`checksum`、`async`）已確認存在 `EGL_BAD_CONFIG`，僅作相容性診斷用途。
- **重點檢查項目**：
  - [ ] 確認預設 `selective` 後端於 REA 桌面、Google Play 商店、Google 帳號登入頁及實測遊戲中皆無黑屏、閃爍、綠塊或渲染崩潰。
  - [ ] 檢查 `adb logcat` 區分開機初期套用登入設定前的 SurfaceFlinger `EGL_BAD_ATTRIBUTE` 與致命的 Chromium `EGL_BAD_CONFIG`，確認前景畫面載入與登入頁全程無 `EGL_BAD_CONFIG`。
  - [ ] 驗證由預設硬體模式切換至「軟體相容模式（`LP_NUM_THREADS` 限流）」再切回硬體模式，兩次重開皆正常，且切回軟體模式時確實移除 REA 自管的 ANGLE 覆寫。
  - [ ] 確認僅以 `selective` 與軟體相容模式為正式支援後端，將其餘不通過之探索診斷組歸檔為歷史紀錄後結案此項。

### FC-2｜Phase 1：實機遊戲負載 CPU 降幅驗收（≥ 65%，目標 < 250%）
- **對應項目**：`遊戲負載 CPU 下降 ≥ 65%（從 ~1167% 降至 < 350%，目標 < 250%）`
- **背景現況**：先前訪客測試標題動畫 300.91%、下載開場動畫 303.80%（相對 1167.7% 降約 74%），但當時有並行測試、未走前景 MMAP 串流，且缺實際戰鬥場景數據。
- **重點檢查項目**：
  - [ ] 在無其他並行測試與背景編譯的情況下，以正式前景視窗啟動並確認使用 `Apple GPU (Metal)`、客體 60 Hz 與 MMAP 串流。
  - [ ] 進入實測遊戲（如《棕色塵埃 2》）量測三個固定場景：**主城／大廳待機**、**介面切換**、**實際戰鬥特效**，每個場景獨立取樣 30 秒 QEMU CPU 時間差。
  - [ ] 以 `ps -M` / `sample` 確認 `llvmpipe-*` 執行緒數量為 **0**，確認無靜默退化回軟體渲染。
  - [ ] 驗證全部場景均 **< 350%**（達成 ≥ 65% 降幅硬門檻），並記錄是否達成 **< 250%** 目標、整機 CPU% 與機身散熱／溫度狀態。

### FC-3｜Phase 2：前景 60 FPS 串流主機端合計 CPU 佔用（< 3%）
- **對應項目**：`REAPlayer + REA-Bridge 合計 CPU 佔用 < 3%（60 FPS 前景串流）`
- **背景現況**：修改前合計 5.29%（Player 4.17% + Bridge 1.12%）；新版已改採 Metal GPU blit 與 Bridge `GOMAXPROCS=1`，因先前 Mac 鎖定尚未於前景重測。
- **重點檢查項目**：
  - [ ] 於解鎖桌面執行 `Scripts/build.sh` 後執行 `Scripts/bench-video.sh`，保持測試視窗在前景且不被遮蔽連續 30 秒。
  - [ ] 確認串流維持 MMAP 零拷貝 + Metal GPU blit 路徑（無退回 CPU 拷貝或 gRPC 像素串流），且僅統計 `presentedTime > 0` 的實際呈現幀率穩定接近 **60 FPS**。
  - [ ] 以 30 秒 CPU 時間差分別記錄 `REAPlayer` 與 `REA-Bridge` CPU%，確認**兩者合計 < 3%**。
  - [ ] 同步複查 `vmmap -summary` 記憶體前後差異與三緩衝 Metal 槽位，確認無每幀配置抖動或持續成長。

### FC-4｜Phase 2：最小化還原至首張新畫面延遲（≤ 200 ms）
- **對應項目**：`從要求還原到新畫面 ≤ 200 ms（含系統動畫，舊版 568.6 ms，新版待前景實測）`
- **背景現況**：舊版受 AppKit 還原動畫影響達 568.6 ms；新版已改為移除 Dock 縮圖並直接重顯原視窗（AppKit 呼叫 1.0–1.5 ms），待解鎖前景量測完整端到端呈現時間。
- **重點檢查項目**：
  - [ ] 最小化後等待 2–3 秒，確認影格傳輸降至 **0 FPS**（`StreamScreenshot` 確實中斷）且無背景空轉。
  - [ ] 連續執行至少 3 次「最小化 → 要求還原」，量測「發出還原要求 → 視窗顯示 → 收到首張 `presentedTime > 0` 新幀」總耗時。
  - [ ] 確認每次還原延遲皆 **≤ 200 ms**，視窗位置、尺寸、畫面比例與內容完整保留且無閃白／黑屏。
  - [ ] 確認離開暫停狀態後，客體 `peak_refresh_rate` 正確自 30 Hz 還原為原設定（60 Hz）。

### FC-5｜Phase 2.5：實際遊戲自訂按鍵映射與視窗變動驗證
- **對應項目**：`隔離遊戲實測：改用方向鍵移動並同時按兩個技能鍵；縮放、旋轉、切窗後位置正確且不黏鍵。`
- **背景現況**：隔離測試桌面（`Scripts/bench-video.sh --keymap`）已驗證多點觸控座標與 `ACTION_UP`，待實際遊戲驗收視覺對準與連操作體驗。
- **重點檢查項目**：
  - [ ] 開啟「裝置 → 編輯鍵盤映射」，將搖桿改綁為方向鍵（↑↓←→）、調整中心與半徑，並於實際技能鍵位置新增／拖曳至少 2 個技能鍵；確認編輯模式下按鍵不會透傳進遊戲。
  - [ ] 檢查衝突攔截（重複鍵、系統保留快捷鍵提示且不覆寫）、草稿取消／Esc 丟棄、重置草稿，以及按「完成」儲存後重啟 App 正確讀回 `keymap.json`。
  - [ ] 於實戰操作中測試四向／斜向移動，並在按住方向移動時**同時按下兩個技能鍵**，確認三組獨立觸點穩定觸發、互不中斷。
  - [ ] 依序拖曳縮放視窗（產生不同黑邊比例）、切換橫／直向或解析度，確認映射覆蓋層圖示與實際觸點仍精準對準按鈕。
  - [ ] 按住移動與技能鍵時切換焦點（⌘Tab）、開啟編輯器或關閉映射，再回到遊戲確認所有觸點已完全抬起（**無持續奔跑或技能黏鍵**）。

### FC-6｜Phase 4：Google Play 搜尋框與遊戲聊天框繁體中文輸入／貼上驗證
- **對應項目**：`macOS 可直接貼上與輸入繁體中文至 Google Play 搜尋框與遊戲聊天框`
- **背景現況**：`--text-direct` 與 `--text-input` 已驗證 Android 設定搜尋欄連續貼上與反向複製。前景測試以 AppKit 組字介面模擬候選字確認，實際注音選字、Google Play 搜尋框與遊戲聊天框待測。
- **重點檢查項目**：
  - [x] 於解鎖環境執行 `Scripts/bench-video.sh --text-input`，先通過前景 AppKit 組字、候選字確認、Esc 取消與失焦釋放檢查。
  - [ ] 於已登入測試裝置關閉鍵盤映射，分別點擊 **Google Play 搜尋框**與**遊戲聊天輸入欄**（僅檢視草稿，不送出訊息）。
  - [ ] 使用 macOS 繁體中文輸入法直打多字詞與標點：驗證候選字選詞正確、按 Esc 取消組字不殘留亂碼、刪除鍵（Backspace）行為正常。
  - [ ] 測試 `⌘V` 單次與連續多次貼上繁體中文、中英混排與 Emoji，確認逐字完整且不會發生後一次覆寫前一次；並驗證選取文字後 `⌘C` 可正確複製回 macOS 剪貼簿。

### FC-7｜Phase 4：實機遊戲雙指縮放、多點操控與實體手把斷線防護驗證
- **對應項目**：`雙指縮放與自訂鍵位映射於實機遊戲可穩定觸發且無殘留按鍵卡死`
- **背景現況**：`--touch-direct` 與 `--game-input` 已通過事件、座標及前景失焦釋放驗證。測試以合成事件呼叫 AppKit 的 `magnify(with:)`，真實遊戲鏡頭縮放與實體手把尚待實測。
- **重點檢查項目**：
  - [x] 於解鎖環境執行 `Scripts/bench-video.sh --game-input`，先通過前景捏合、Option+拖曳、改綁鍵位與失焦釋放檢查。
  - [ ] 於支援視角縮放的遊戲場景實測**觸控板雙指捏合**與 **Option + 滑鼠拖曳**，確認放大／縮小方向一致、縮放順暢且不誤觸周邊介面按鈕。
  - [ ] 配對實體手把（藍牙或 USB，透過 `GCController`），驗證搖桿移動與技能按鍵轉發延遲正常，且可與鍵盤映射安全共存。
  - [ ] 執行異常中斷測試：持續按住縮放手勢、方向鍵、技能鍵或手把按鍵時，直接**切窗、最小化、關閉映射或中斷手把連線**，恢復前景後確認所有觸點皆釋放、無角色自動移動或按鍵卡死。

---

### 附錄：選配環境與結案收尾檢查

#### A. 環境備妥後選配／正式發布前補驗（不阻擋上述 7 項核心驗收）
- [ ] **開發者映像實機驗證**（需先透過 Android Studio SDK Manager 安裝 `google_apis` arm64-v8a 映像）：建立獨立開發者裝置 → 驗證開啟 Root 與可寫系統盤可寫入差異層 → 離線一鍵還原後確認 `userdata` 保留且差異層清空 → 確認同機 Google Play 裝置仍嚴格鎖定。
- [ ] **正式簽章、公證與跨機驗證**（需 Apple Developer ID 與 Notarization 憑證）：執行 `Scripts/release.sh --notarize` 與 `Scripts/verify-release.sh --require-notarized`，並於乾淨 Apple Silicon Mac 驗證 Gatekeeper 放行與首次啟動。

#### B. 最終結案收尾
- [ ] 將 FC-1 ～ FC-7 實測數據與結果回填至 `Plan.md` 對應 Phase Checklist 並勾選完成，同步更新 `Docs/Verification.md`。
- [ ] 結案前重跑一輪核心回歸：`Scripts/test-core.sh`、`go -C Bridge test -race -count=1 ./...`、`Scripts/smoke-play.sh` 與 `Scripts/smoke-play.sh --multi-instance`，確認全數通過且零殘留鎖檔。
