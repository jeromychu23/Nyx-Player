import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @ObservedObject var device: DeviceController
    @State private var draft: PlayerSettings
    @State private var identifier: String
    @State private var tab = SettingsTab.device
    @State private var showSystemInfo = false
    @State private var showGuide = false
    @State private var storageOperation: StorageOperation = .select
    private let initial: PlayerSettings
    private let initialIMEI: String

    init(device: DeviceController, initial: PlayerSettings, imei: String, initialTab: SettingsTab = .device) {
        self.device = device
        self.initial = initial
        self.initialIMEI = imei
        _tab = State(initialValue: initialTab)
        _draft = State(initialValue: initial)
        _identifier = State(initialValue: imei)
    }

    init(player: PlayerController, initial: PlayerSettings, imei: String, initialTab: SettingsTab = .device) {
        self.init(device: player.selected, initial: initial, imei: imei, initialTab: initialTab)
    }

    private var invalidIMEI: Bool { !identifier.isEmpty && !Profile.validIMEI(identifier) }

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(Color.black.opacity(0.85)).frame(height: 1)
            Group {
                switch tab {
                case .device:
                    DevicePanel(device: $draft.device, identifier: $identifier, perform: perform)
                case .display:
                    DisplayPanel(display: $draft.display, perform: perform)
                case .performance:
                    PerformancePanel(draft: $draft)
                case .data:
                    DataPanel(device: device, global: $draft.global, operation: $storageOperation, perform: perform)
                case .developer:
                    DeveloperPanel(device: device, developer: $draft.developer, imageKind: draft.imageKind,
                                   onResetOverlay: resetOverlay)
                case .global:
                    GlobalPanel(global: $draft.global, isPrimary: device.record.isPrimary,
                                isActive: device.isActive, operation: storageOperation, perform: perform)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            footer
        }
        .frame(width: 500, height: tab.height)
        .background(Color(rgb: 0x292c2c))
        .sheet(isPresented: $showGuide) { GraphicsGuide(settings: draft) }
        .disabled(device.isManagingDisk)
        .overlay {
            if device.isManagingDisk {
                ProgressView("\(device.status)，請保留磁碟連線…")
                    .padding(20).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .onChange(of: draft != initial || identifier != initialIMEI) { _, changed in
            device.markSettingsEdited(changed)
        }
        .preferredColorScheme(.dark)
        .ignoresSafeArea()
    }

    private var header: some View {
        VStack(spacing: 0) {
            ZStack {
                DragArea()
                Text(tab == .global ? tab.rawValue : "\(draft.device.name) - \(tab.rawValue)")
                    .font(.system(size: 13, weight: .bold)).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(Color(rgb: 0xc2c3c3)).padding(.horizontal, 80)
                    .allowsHitTesting(false)
                HStack {
                    Spacer()
                    SymbolButton("info.circle", "系統資訊與設定狀態", size: 13) { showSystemInfo = true }
                        .popover(isPresented: $showSystemInfo, arrowEdge: .bottom) {
                            SystemInformation(device: device)
                        }
                }.padding(.trailing, 6)
            }
            .frame(height: 27)
            HStack(spacing: 1) {
                ForEach(SettingsTab.allCases, id: \.self) { page in
                    Button {
                        guard tab != page else { return }
                        tab = page
                        device.resizeSettings(for: page)
                    } label: {
                        VStack(spacing: 3) {
                            Image(systemName: page.symbol)
                                .font(.system(size: page == .developer ? 10 : 16, weight: .medium))
                                .frame(width: 18, height: 15)
                                .overlay {
                                    if page == .developer {
                                        RoundedRectangle(cornerRadius: 2).strokeBorder(lineWidth: 1.2)
                                    }
                                }
                                .frame(height: 19)
                            Text(page.rawValue).font(.system(size: 11, weight: .semibold))
                        }
                        .foregroundStyle(tab == page ? Color(rgb: 0x1493ff) : Color(rgb: 0xaaaead))
                        .frame(width: 55, height: 45)
                        .background(.white.opacity(tab == page ? 0.065 : 0), in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(page.rawValue)
                    .accessibilityAddTraits(page == tab ? .isSelected : [])
                }
            }
            .padding(.bottom, 8)
        }
        .frame(maxWidth: .infinity)
        .background(Color(rgb: 0x373a3a))
    }

    private var footer: some View {
        HStack(spacing: 9) {
            if invalidIMEI {
                Text("裝置：" + Profile.imeiHint)
                    .font(.system(size: 11)).foregroundStyle(.orange)
            } else if tab == .device {
                Button("匯出 MuMu 設定檔…", action: export).disabled(!Profile.validIMEI(identifier))
                Text("IMEI 存於鑰匙圈，不傳入 Android")
                    .font(.system(size: 10.5)).foregroundStyle(.secondary)
            } else {
                if tab == .performance {
                    Button("恢復預設") {
                        draft.profile = .defaultProfile
                        draft.performance = PerformancePreferences()
                    }
                }
                if device.record.isPrimary && draft.global.customDirectory != initial.global.customDirectory {
                    Text("儲存後切換裝置，原資料會保留")
                        .font(.system(size: 11)).foregroundStyle(.orange)
                } else if [.display, .performance, .developer].contains(tab) {
                    Label("標記項目於下次開機套用", systemImage: "arrow.triangle.2.circlepath")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            Button("取消") { device.closeSettings() }.keyboardShortcut(.cancelAction)
            Button("儲存", action: save).keyboardShortcut(.defaultAction).disabled(invalidIMEI)
        }
        .padding(.horizontal, 16).frame(height: 42)
        .background(Color.white.opacity(0.025))
        .overlay(alignment: .top) { Divider() }
    }

    private func save() {
        do {
            if device.record.isPrimary, draft.global.customDirectory != initial.global.customDirectory,
               let path = draft.global.customDirectory, storageOperation != .select {
                let copy = storageOperation == .copy
                let prompt = NSAlert()
                prompt.messageText = copy ? "複製目前的 Android 裝置？" : "建立 64 GiB 新裝置？"
                let detail = copy
                    ? "複本包含已登入的帳號、App 資料和這台裝置的 ADB 授權檔，請只存放在可信任的私人磁碟。複製不會增加 Android 容量。"
                    : "新裝置需要重新登入 Google Play 並安裝 App。原裝置和資料會保留，可在「數據」切回。"
                prompt.informativeText = "\(detail)\n\n\(path)"
                prompt.addButton(withTitle: copy ? "複製並切換" : "建立並切換")
                prompt.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
                guard prompt.runModal() == .alertFirstButtonReturn else { return }
            }
            try device.saveSettings(draft, imei: identifier, storage: storageOperation)
        }
        catch { device.alert(error.localizedDescription) }
    }

    private func resetOverlay() {
        guard draft.imageKind.allowsDeveloperPrivileges else { return }
        let prompt = NSAlert()
        prompt.messageText = "還原系統磁碟差異層？"
        prompt.informativeText = "將刪除對 /system 與 /vendor 所做的寫入差異，恢復映像原始系統分割區；已安裝的 App 與使用者資料會保留。快速啟動快照也會清除。"
        prompt.addButton(withTitle: "取消")
        prompt.addButton(withTitle: "立即還原").hasDestructiveAction = true
        guard prompt.runModal() == .alertSecondButtonReturn else { return }
        do { try device.resetSystemDiskOverlay() }
        catch { device.alert(error.localizedDescription) }
    }

    private func perform(_ action: SettingsAction) {
        guard action.feature.support(for: draft.imageKind) != .locked else { return }
        switch action {
        case .revealStorage:
            do { NSWorkspace.shared.activateFileViewerSelecting([try device.deviceFiles().avd]) }
            catch { device.alert(error.localizedDescription) }
        case .chooseDirectory:
            guard device.record.isPrimary else { return }
            let panel = NSOpenPanel()
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.canCreateDirectories = true
            panel.allowsMultipleSelection = false
            panel.prompt = "選取"
            panel.message = "選擇既有 Nyx 裝置，或選擇要存放新裝置的資料夾。"
            if panel.runModal() == .OK, let url = panel.url { chooseStorage(url) }
        case .regenerateIMEI:
            identifier = Profile.generateIMEI(replacing: identifier) {
                let prompt = NSAlert()
                prompt.messageText = "以測試 IMEI 取代目前的號碼？"
                prompt.informativeText = "只修改草稿。按「儲存」才會更新鑰匙圈。"
                prompt.addButton(withTitle: "取消")
                prompt.addButton(withTitle: "重新產生").hasDestructiveAction = true
                return prompt.runModal() == .alertSecondButtonReturn
            }
        case .compactDisk:
            guard draft.global.customDirectory == device.preferences.global.customDirectory else { return }
            let prompt = NSAlert()
            prompt.messageText = "整理目前裝置的磁碟？"
            prompt.informativeText = "立即整理，不需儲存設定。這只會回收 Mac 空間，不會增加 Android 容量。請保持電源與磁碟連線。"
            prompt.addButton(withTitle: "整理")
            prompt.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
            guard prompt.runModal() == .alertFirstButtonReturn else { return }
            do { try device.compactDisk() }
            catch { device.alert(error.localizedDescription) }
        case .showGraphicsGuide:
            showGuide = true
        }
    }

    private func chooseStorage(_ url: URL) {
        let fallback = device.files.root
        if url.resolvingSymlinksInPath().path == fallback.resolvingSymlinksInPath().path {
            draft.global.customDirectory = nil
            storageOperation = .select
            return
        }
        let child = url.appendingPathComponent("Nyx Player", isDirectory: true)
        for folder in [url, child] {
            if let known = try? StorageLocation.resolve(configuredPath: folder.path, fallbackRoot: fallback) {
                storageOperation = .select
                draft.global.customDirectory = known.path
                return
            }
        }
        let prompt = NSAlert()
        prompt.messageText = "如何使用這個位置？"
        prompt.informativeText = "按「儲存」才會建立 Nyx Player 子目錄。複製會保留原裝置容量，若要更多遊戲空間，請建立新裝置。"
        prompt.addButton(withTitle: "建立 64 GiB 新裝置")
        prompt.addButton(withTitle: "複製目前裝置")
        prompt.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
        prompt.buttons[1].isEnabled = (try? device.deviceFiles().avd).map {
            FileManager.default.fileExists(atPath: $0.path)
        } ?? false
        switch prompt.runModal() {
        case .alertFirstButtonReturn: storageOperation = .create
        case .alertSecondButtonReturn: storageOperation = .copy
        default: return
        }
        draft.global.customDirectory = child.path
    }

    private func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "Nyx-MuMu.private.json"
        panel.message = "匯出檔包含完整 IMEI，請妥善保管。這項操作不會修改 MuMu 裝置。"
        if panel.runModal() == .OK, let url = panel.url {
            do { try PlayerFiles.privateWrite(draft.exportMuMu(imei: identifier), to: url) }
            catch { device.alert(error.localizedDescription) }
        }
    }
}

struct GraphicsGuide: View {
    let settings: PlayerSettings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("高畫質適配教學").font(.title2.bold())
            Text((try? settings.runtimePlan.graphicsSummary) ?? "請先檢查草稿中的裝置規格。")
                .foregroundStyle(.secondary)
            Divider()
            section("解析度與幀率", "建議先用 2560 × 1440、60 Hz。一般模式擷取最長邊 1600 px，最高 60 FPS。需要清晰文字或 90／120 Hz 時，開啟高畫質並在「效能」選幀率。卡頓時先降至 1920 × 1080、60 Hz。")
            section("GPU 與登入 WebView", "預設使用 Metal + MoltenVK，未自訂驅動時為 Google Play 商店和服務個別選用 ANGLE。登入白屏時可試 ANGLE + MoltenVK；需要 ES 3.1 時也可試 ANGLE + KosmicKrisp。仍異常可關閉 GPU 快速運算，改用較耗 CPU 的相容模式。變更後請儲存並重新開機。")
            section("實測範圍與遊戲", "預設模式可顯示桌面、Play 商店及 Google 帳號輸入頁。《棕色塵埃 2》2.41.13 在 M5 Pro、MoltenVK、2560 × 1440／60 Hz 測過登入動畫。貼圖異常時先切回預設模式；這不是戰鬥幀率保證。")
            Text("Host FPS 是 Mac 端處理的影格數；Guest Hz 是開機時 Android 回報的更新率，並非遊戲實際幀率。")
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("關閉") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .font(.system(size: 13)).lineSpacing(2).padding(22).frame(width: 450)
        .background(Color(rgb: 0x292c2c))
    }

    private func section(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).bold()
            Text(detail).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct SystemInformation: View {
    @ObservedObject var device: DeviceController

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("系統資訊").font(.headline)
            row("系統映像類型", device.imageKind.displayName)
            row("系統版本", device.report.map { "Android " + $0.os } ?? "開機後顯示")
            row("映像型號", device.report?.model ?? "—")
            row("顯示模式", device.report?.displayMode ?? "—")
            HStack(alignment: .top) {
                Text("實際渲染器").foregroundStyle(.white)
                Spacer(minLength: 12)
                Text(device.report?.renderer ?? "—")
                    .foregroundStyle(device.report?.isSoftwareRenderer == true ? Color.orange : Color.secondaryLabel)
                    .multilineTextAlignment(.trailing).textSelection(.enabled)
            }
            row("Android 儲存空間", device.report?.storage?.summary ?? "—")
            row("本機 ADB 連接埠", device.report.map { String($0.transportPort) } ?? "—")
            if device.imageKind.supportsPlayStore {
                row("Google Play 商店與服務", device.ready ? "已啟用" : "開機後檢查")
            } else {
                row("ADB Root", device.ready ? (device.report?.rootActive == true ? "已啟用" : "未啟用") : "開機後顯示")
                row("系統磁碟", device.ready ? (device.report?.writableSystem == true ? "可寫（差異層）" : "唯讀") : "開機後顯示")
            }
            Divider()
            Text(device.ready ? "以上資料由 Android 回報。\(device.imageKind.supportsPlayStore ? "登入與下載由 Google Play 處理。" : "此為獨立開發者映像，與 Google Play 裝置完全隔離。")" :
                    "開機後讀取系統資訊，關機時保留最近一次的回報。")
            Text("循環箭頭表示下次開機套用。灰色控制項於目前映像未開放。")
            ForEach(device.report?.warnings ?? [], id: \.self) { Text($0).foregroundStyle(.orange) }
        }
        .lineSpacing(2).font(.system(size: 12)).foregroundStyle(Color.secondaryLabel)
        .padding(18).frame(width: 360).fixedSize(horizontal: false, vertical: true)
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(label).foregroundStyle(.white)
            Spacer(minLength: 12)
            Text(value).multilineTextAlignment(.trailing).textSelection(.enabled)
        }
    }
}
