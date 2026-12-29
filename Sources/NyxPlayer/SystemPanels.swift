import SwiftUI

struct DataPanel: View {
    @ObservedObject var device: DeviceController
    @Binding var global: GlobalPreferences
    @Binding var operation: StorageOperation
    let perform: SettingsHandler
    @State private var diskUsage = "讀取中…"
    @State private var canReveal = false
    @State private var hasOverlay = false
    @State private var avdPath = ""
    @State private var hasLargeDevice = false

    private var switching: Bool {
        device.record.isPrimary && global.customDirectory != device.preferences.global.customDirectory
    }
    private var usingLargeDevice: Bool {
        device.record.isPrimary && device.preferences.global.customDirectory == device.files.largeDevice.path
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            SettingRow("Android 儲存空間", .diskUsage) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        Text(device.report?.storage?.summary ?? (device.ready ? "讀取中或無法取得" : "開機後顯示可用空間"))
                            .monospacedDigit()
                        if device.ready {
                            Button { device.refreshStorage() } label: { Image(systemName: "arrow.clockwise") }
                                .buttonStyle(.plain).accessibilityLabel("更新 Android 可用空間")
                        }
                    }.frame(height: 22)
                    SettingNote(device.diskGiB.map { "虛擬磁碟 \($0) GiB。安裝遊戲時還要預留解壓空間。" }
                                ?? "無法讀取目前的裝置，請檢查儲存位置。")
                }
            }
            if device.record.isPrimary {
                SettingRow("切換裝置", .customDirectory) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 7) {
                            if !usingLargeDevice && ((device.diskGiB ?? 0) < PlayerFiles.newDiskGiB || hasLargeDevice) {
                                Button(hasLargeDevice ? "切換至 64 GiB 裝置" : "建立 64 GiB 新裝置") {
                                    operation = hasLargeDevice ? .select : .create
                                    global.customDirectory = device.files.largeDevice.path
                                }.disabled(device.isActive)
                            }
                            if device.preferences.global.customDirectory != nil {
                                Button("切回預設裝置") { operation = .select; global.customDirectory = nil }
                                    .disabled(device.isActive)
                            }
                            if !hasLargeDevice && device.diskGiB == PlayerFiles.newDiskGiB &&
                                device.preferences.global.customDirectory == nil {
                                Text("目前使用 64 GiB 裝置").foregroundStyle(.secondary)
                            }
                        }.frame(height: 22)
                        if switching {
                            Text("儲存後切換至「\(global.customDirectory.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "預設裝置")」")
                                .font(.system(size: 12)).foregroundStyle(.orange).lineLimit(2)
                        }
                        SettingNote(device.isActive ? "請先將 Android 關機，再切換裝置。" :
                                    "新裝置需重新登入並安裝遊戲。原裝置及資料會保留，也可在主管理器同時管理多台裝置。")
                    }
                }
            }
            SettingRow("Mac 磁碟用量", .diskUsage) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text("已占用 \(diskUsage)").monospacedDigit()
                        Button("整理") { perform(.compactDisk) }
                            .disabled(device.isActive || switching || !hasOverlay)
                    }.frame(height: 22)
                    SettingNote(device.isActive ? "先關閉 Android 視窗，等狀態變為「未開機」後再按「整理」。" :
                                switching ? "請先儲存或取消裝置切換，再整理磁碟。" :
                                hasOverlay ? "整理需暫存空間：原檔大小再加 2 GiB。不會增加 Android 容量。" :
                                "請確認磁碟已連接，並在首次開機及關機後整理 QCOW2 磁碟。")
                }
            }
            SettingRow("目前儲存位置", .revealStorage) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(avdPath).textSelection(.enabled).lineLimit(2).truncationMode(.middle)
                    Button("在訪達中顯示") { perform(.revealStorage) }
                        .disabled(!canReveal)
                }
            }
        }
        .padding(.top, 23)
        .task(id: [device.ready, device.isActive, device.isManagingDisk, device.diskGiB != nil]) {
            guard !device.isManagingDisk else { return }
            device.refreshStorage()
            if device.record.isPrimary {
                hasLargeDevice = (try? StorageLocation.resolve(configuredPath: device.files.largeDevice.path,
                                                                fallbackRoot: device.files.root)) != nil
            }
            do {
                let files = try device.deviceFiles()
                avdPath = files.avd.path.replacingOccurrences(of: NSHomeDirectory() + "/", with: "~/")
                canReveal = FileManager.default.fileExists(atPath: files.avd.path)
                hasOverlay = FileManager.default.isReadableFile(atPath: files.userdataOverlay.path)
                if !canReveal {
                    avdPath = "首次開機後建立 \(device.record.avdName).avd"
                }
                let bytes = try await Task.detached(priority: .utility) { try files.allocatedDeviceBytes() }.value
                guard !Task.isCancelled else { return }
                diskUsage = String(format: "%.2f GB", Double(bytes) / 1_000_000_000)
            } catch {
                guard !Task.isCancelled else { return }
                canReveal = false
                hasOverlay = false
                diskUsage = "暫時無法讀取"
                avdPath = "請重新連接原磁碟，或至「全域」切換位置。"
            }
        }
    }
}

struct DeveloperPanel: View {
    @Binding var developer: DeveloperPreferences

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SettingRow("瀏海螢幕", .cutout) {
                SettingPicker("瀏海螢幕", $developer.cutout, DeveloperPreferences.Cutout.allCases) {
                    $0.rawValue
                }.frame(width: 98)
            }
            SettingToggle(title: "ADB", feature: .preferADB5555, value: $developer.preferADB5555,
                          label: "優先使用預設 ADB 連接埠（5555）",
                          note: "5554 或 5555 忙碌時會自動改用其他埠。ADB server 維持獨立，實際連接埠可在 ⓘ 查看。")
            SettingNote("Google Play 映像維持系統磁碟唯讀與非 Root，已安裝的 App 與使用者資料照常保存。")
                .padding(.leading, 140)
        }
        .padding(.top, 26)
    }
}

struct GlobalPanel: View {
    @Binding var global: GlobalPreferences
    let isPrimary: Bool
    let isActive: Bool
    let operation: StorageOperation
    let perform: SettingsHandler

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            SettingRow("裝置儲存目錄", .customDirectory) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text(isPrimary
                             ? (global.customDirectory.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "預設路徑")
                             : "由多裝置管理器控管")
                            .lineLimit(1).truncationMode(.middle)
                            .help(global.customDirectory ?? "預設裝置")
                        if isPrimary {
                            Button("自訂…") { perform(.chooseDirectory) }.fixedSize()
                            if global.customDirectory != nil {
                                Button("還原") { global.customDirectory = nil }.fixedSize()
                            }
                        }
                    }.frame(height: 22).disabled(isActive || !isPrimary)
                    SettingNote(!isPrimary ? "此裝置的獨立目錄由管理器維護，可在管理器新增、複製或刪除裝置。" :
                                isActive ? "關機後才可切換儲存位置。" :
                                (operation == .copy && global.customDirectory != nil
                                 ? "儲存後會複製裝置、保留原件。磁碟容量維持不變。"
                                 : "關機後可選擇既有裝置、複製目前裝置或建立新裝置。"))
                }
            }
            SettingToggle(title: "老闆鍵", feature: .bossKey, value: $global.bossKey,
                          label: "啟用 ⌃⌥P", note: "按一次隱藏所有 Nyx Player 視窗，再按一次還原。")
            SettingToggle(title: "滑鼠樣式", feature: .customCursor, value: $global.customCursor,
                          label: "在 Android 畫面使用 Nyx Retina 游標")
            SettingToggle(title: "電源使用", feature: .preventAppNap, value: $global.preventAppNap,
                          label: "禁止進入 App 小睡", note: "Android 運行時抑制 App Nap，可能增加耗電。")
            SettingRow("退出", .exitPolicy) {
                HStack(spacing: 10) {
                    ForEach(GlobalPreferences.ExitPolicy.allCases, id: \.self) { policy in
                        RadioChoice(policy.rawValue, policy, selection: $global.exitPolicy)
                    }
                }.help("裝置運行中結束 Nyx Player 時生效")
            }
        }.padding(.top, 26)
    }
}
