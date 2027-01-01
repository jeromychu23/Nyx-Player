import AppKit
import SwiftUI

extension Color {
    init(rgb: Int, opacity: Double = 1) {
        self.init(.sRGB, red: Double((rgb >> 16) & 255) / 255,
                  green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255, opacity: opacity)
    }
    static let panel = Color(rgb: 0x1f1f1f)
    static let bar = Color(rgb: 0x292e2e)
    static let secondaryLabel = Color(rgb: 0xb1b1b1)
}

enum Artwork {
    static func image(_ name: String) -> NSImage {
        if let path = Bundle.main.url(forResource: name, withExtension: "png"),
           let image = NSImage(contentsOf: path) { return image }
        return NSImage(size: .init(width: 16, height: 9))
    }
    static let preview = image("Preview")
    static let wallpaper = image("MoonlitSanctuary")
    static let mark = image("Mark")
}

struct SymbolButton: View {
    let icon: String
    let title: String
    var size: CGFloat = 15
    var width: CGFloat = 26
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.controlActiveState) private var active
    @Environment(\.isEnabled) private var enabled

    init(_ icon: String, _ title: String, size: CGFloat = 15, width: CGFloat = 26, action: @escaping () -> Void) {
        self.icon = icon
        self.title = title
        self.size = size
        self.width = width
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: size, weight: .regular))
                .foregroundStyle(.white.opacity(hovered ? 1 : active == .inactive ? 0.4 : 0.74))
                .frame(width: width, height: 25)
                .background(.white.opacity(hovered ? 0.11 : 0), in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.38)
        .accessibilityLabel(title)
        .help(title)
        .onHover { hovered = $0 }
    }
}

private struct RoundButton: View {
    let icon: String
    let title: String
    let prominent: Bool
    let action: () -> Void
    @State private var hovered = false
    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: prominent ? 16 : 14, weight: .medium))
                .rotationEffect(.degrees(icon == "ellipsis" ? 90 : 0))
                .offset(x: icon == "play" ? 1 : 0)
                .foregroundStyle(prominent ? Color.black.opacity(0.85) : Color.secondaryLabel)
                .frame(width: 32, height: 32)
                .background(prominent ? Color(rgb: hovered ? 0xffffff : 0xdfdfdf)
                            : Color(rgb: hovered ? 0x494949 : 0x363636), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .help(title)
        .onHover { hovered = $0 }
    }
}

struct ManagerView: View {
    @ObservedObject var player: PlayerController

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                DragArea()
                HStack(spacing: 6) {
                    Text("Nyx Player")
                        .font(.system(size: 14, weight: .semibold))
                    if player.instances.count > 1 {
                        Text("\(player.instances.count) 台裝置")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Color.secondaryLabel)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(.white.opacity(0.08), in: Capsule())
                    }
                }
                .allowsHitTesting(false)
                HStack(spacing: 2) {
                    Spacer()
                    SymbolButton("plus", "新增 Android 裝置") { player.showingCreateSheet = true }
                    SymbolButton("folder.badge.plus", "加入既有裝置資料夾") { player.promptAttachExisting() }
                    SymbolButton("person", "Android 帳戶") { player.selected.navigate(.accounts) }
                    SymbolButton("magnifyingglass", "搜尋 Google Play") { player.selected.search() }
                    SymbolButton("ellipsis", "更多選項") { player.selected.showMenu() }
                }
                .padding(.trailing, 6)
            }
            .frame(height: 38)
            .background(Color.bar)
            Rectangle().fill(.black.opacity(0.82)).frame(height: 1)
            if !player.sdkReadiness.isReady {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12)).foregroundStyle(.orange)
                    Text("尚未完成本機 Android SDK 安裝，無法啟動裝置")
                        .font(.system(size: 12, weight: .medium)).lineLimit(1)
                    Spacer()
                    Button("重新檢查") { _ = player.refreshSDKReadiness() }
                        .buttonStyle(.bordered).controlSize(.small)
                    Button("安裝引導") { player.presentSDKSetup() }
                        .buttonStyle(.borderedProminent).controlSize(.small).tint(Color(rgb: 0x3887fc))
                }
                .padding(.horizontal, 16)
                .frame(height: 38)
                .background(Color.orange.opacity(0.14))
                Rectangle().fill(.white.opacity(0.08)).frame(height: 1)
            }
            if player.showsUpdateBanner, let update = player.availableUpdate {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 12)).foregroundStyle(Color(rgb: 0x3887fc))
                    Text("有新版本 \(update.tag) 可供更新")
                        .font(.system(size: 12, weight: .medium)).lineLimit(1)
                    Spacer()
                    Button("查看更新") { player.presentUpdateSheet() }
                        .buttonStyle(.borderedProminent).controlSize(.small).tint(Color(rgb: 0x3887fc))
                    Button { player.dismissUpdateBanner() } label: {
                        Image(systemName: "xmark").font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Color.secondaryLabel)
                    }
                    .buttonStyle(.plain)
                    .help("暫時隱藏")
                }
                .padding(.horizontal, 16)
                .frame(height: 38)
                .background(Color(rgb: 0x3887fc).opacity(0.14))
                Rectangle().fill(.white.opacity(0.08)).frame(height: 1)
            }
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(player.instances.enumerated()), id: \.element.id) { idx, device in
                        DeviceRowView(player: player, device: device, selected: player.selectedID == device.id)
                        if idx < player.instances.count - 1 {
                            Rectangle().fill(.white.opacity(0.07)).frame(height: 1).padding(.horizontal, 20)
                        }
                    }
                }
            }
        }
        .frame(width: 640, height: PlayerController.managerWindowHeight(deviceCount: player.instances.count,
                                                                        needsSDKSetup: !player.sdkReadiness.isReady,
                                                                        hasUpdateBanner: player.showsUpdateBanner))
        .background(Color.panel)
        .foregroundStyle(Color.white)
        .preferredColorScheme(.dark)
        .ignoresSafeArea()
        .sheet(isPresented: $player.showingCreateSheet) {
            CreateDeviceSheet(player: player)
        }
        .sheet(isPresented: $player.showingSDKSetup) {
            SDKSetupSheet(readiness: player.sdkReadiness,
                          onRecheck: { _ = player.refreshSDKReadiness() },
                          onDismiss: { player.showingSDKSetup = false })
        }
        .sheet(isPresented: $player.showingUpdateSheet) {
            if let update = player.availableUpdate {
                UpdateSheet(currentVersion: UpdateChecker.currentBundleVersion(),
                            release: update,
                            onInstall: player.installUpdate,
                            onDismiss: { player.showingUpdateSheet = false })
            }
        }
    }
}

struct UpdateSheet: View {
    let currentVersion: String
    let release: UpdateRelease
    let onInstall: @MainActor () -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 24))
                    .foregroundStyle(Color(rgb: 0x3887fc))
                VStack(alignment: .leading, spacing: 2) {
                    Text("有新版本可用：\(release.tag)")
                        .font(.title3.bold())
                    Text("目前版本 v\(currentVersion) → 最新版本 \(release.tag)")
                        .font(.system(size: 12)).foregroundStyle(Color.secondaryLabel)
                }
            }

            if !release.notes.isEmpty {
                ScrollView {
                    Text(release.notes)
                        .font(.system(size: 12))
                        .foregroundStyle(Color(rgb: 0xd9e1ea))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 220)
                .padding(12)
                .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.white.opacity(0.09)))
            }

            Text("安裝時會關閉執行中的 Android 裝置並重新啟動 Nyx Player，請先儲存遊戲進度。")
                .font(.system(size: 12))
                .foregroundStyle(Color.secondaryLabel)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Button("前往 GitHub") {
                    NSWorkspace.shared.open(release.pageURL)
                }
                Spacer()
                Button("稍後再說") { onDismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("立即更新", action: onInstall)
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .tint(Color(rgb: 0x3887fc))
            }
        }
        .padding(20)
        .frame(width: 480)
        .background(Color(rgb: 0x292c2c))
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
    }
}

struct SDKSetupSheet: View {
    let readiness: SDKReadiness
    let onRecheck: () -> Void
    let onDismiss: () -> Void
    @State private var copied = false
    @State private var checkedOnce = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: readiness.isReady ? "checkmark.seal.fill" : "shippingbox.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(readiness.isReady ? Color.green : Color(rgb: 0x3887fc))
                VStack(alignment: .leading, spacing: 2) {
                    Text(readiness.isReady ? "Android SDK 環境已就緒" : "首次使用：安裝 Android SDK")
                        .font(.title3.bold())
                    Text("Nyx Player 不內含 Google 系統映像，啟動前需先備妥本機官方 Android SDK。")
                        .font(.system(size: 12)).foregroundStyle(Color.secondaryLabel)
                }
            }

            VStack(alignment: .leading, spacing: 7) {
                statusRow("Android SDK 目錄", ok: readiness.sdkRoot != nil,
                          detail: readiness.sdkRoot != nil ? readiness.displayPath : "未找到（預設 \(readiness.displayPath)）")
                statusRow("Platform-Tools（adb）", ok: readiness.hasADB,
                          detail: readiness.hasADB ? "已安裝" : "缺少 platform-tools/adb")
                statusRow("Android Emulator", ok: readiness.hasEmulator,
                          detail: readiness.hasEmulator ? "已安裝" : "缺少 emulator/emulator")
                statusRow("Google Play ARM64 映像", ok: readiness.systemImage != nil,
                          detail: readiness.systemImage ?? "缺少 \(readiness.targetImageID) Google Play (arm64)")
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.white.opacity(0.09)))

            if !readiness.isReady {
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Text("終端機一鍵安裝指令").font(.system(size: 12, weight: .semibold))
                        Spacer()
                        Button(copied ? "已複製指令" : "複製指令") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(readiness.installCommand, forType: .string)
                            copied = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
                        }
                        .controlSize(.small)
                        Button("開啟終端機") {
                            let terminal = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
                            NSWorkspace.shared.openApplication(at: terminal, configuration: NSWorkspace.OpenConfiguration())
                        }
                        .controlSize(.small)
                    }
                    Text(readiness.installCommand)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Color(rgb: 0xd9e1ea))
                        .textSelection(.enabled)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.black.opacity(0.42), in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.white.opacity(0.08)))
                    HStack(spacing: 6) {
                        Text("也可改用 Android Studio 的 SDK Manager 安裝：")
                            .font(.system(size: 11)).foregroundStyle(Color.secondaryLabel)
                        Button("開啟 Android Studio 下載頁") {
                            if let url = URL(string: "https://developer.android.com/studio") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        .buttonStyle(.link).font(.system(size: 11))
                    }
                }
            }

            HStack {
                Button("重新檢查") {
                    checkedOnce = true
                    onRecheck()
                }
                if checkedOnce && !readiness.isReady {
                    Text("仍有缺漏項目，請完成安裝後再試")
                        .font(.system(size: 11)).foregroundStyle(.orange)
                }
                Spacer()
                Button(readiness.isReady ? "開始使用" : "稍後再說") { onDismiss() }
                    .keyboardShortcut(readiness.isReady ? .defaultAction : .cancelAction)
                    .buttonStyle(.borderedProminent)
                    .tint(readiness.isReady ? Color.green : Color(rgb: 0x3887fc))
            }
        }
        .padding(20)
        .frame(width: 520)
        .background(Color(rgb: 0x292c2c))
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
    }

    private func statusRow(_ title: String, ok: Bool, detail: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                .font(.system(size: 13))
                .foregroundStyle(ok ? Color.green : Color.orange)
            Text(title).font(.system(size: 12, weight: .semibold)).frame(width: 158, alignment: .leading)
            Text(detail).font(.system(size: 11.5)).foregroundStyle(ok ? Color.secondaryLabel : Color.orange)
                .lineLimit(1).truncationMode(.middle)
        }
    }
}

private struct DeviceRowView: View {
    @ObservedObject var player: PlayerController
    @ObservedObject var device: DeviceController
    let selected: Bool

    var body: some View {
        HStack(spacing: 0) {
            Button {
                player.selectDevice(device.id)
                device.navigate()
            } label: {
                ZStack(alignment: .bottom) {
                    Image(nsImage: Artwork.preview)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 192, height: 108)
                    HStack(spacing: 7) {
                        if device.busy {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: device.isActive ? "checkmark.circle" : "power")
                                .font(.system(size: 17, weight: .semibold))
                        }
                        Text(device.status).font(.system(size: 14, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .frame(width: 192, height: 31)
                    .background(.ultraThinMaterial)
                    .background(Color(rgb: 0x6983a2, opacity: 0.5))
                }
                .overlay(alignment: .topLeading) {
                    Text("#\(device.record.index)")
                        .font(.system(size: 11, weight: .semibold)).padding(.horizontal, 6)
                        .frame(height: 17).background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 4))
                        .padding(4)
                }
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.white.opacity(selected ? 0.35 : 0.11)))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("顯示\(device.managerName)桌面")
            .help(device.isActive ? "顯示裝置" : "開啟 Android 桌面")
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 7) {
                    Text(device.managerName).lineLimit(1).truncationMode(.tail)
                        .font(.system(size: 19, weight: .semibold))
                    if let port = device.report?.transportPort, device.isActive {
                        Text("ADB \(port)")
                            .font(.system(size: 10.5, weight: .medium)).monospacedDigit()
                            .foregroundStyle(Color.secondaryLabel)
                            .padding(.horizontal, 5).padding(.vertical, 2)
                            .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
                    }
                }
                .frame(height: 27)
                Spacer().frame(height: 12)
                HStack(spacing: 6) {
                    badge("\(device.profile.cores) 核")
                    badge("\(device.profile.memoryGB) GB")
                    if let size = device.diskGiB { badge("\(size) GiB") }
                }
                Spacer().frame(height: 5)
                Text("\(device.screen.dimensions) | \(device.screen.dpi) DPI")
                    .font(.system(size: 14, weight: .medium)).foregroundStyle(Color.secondaryLabel)
                if device.record.isPrimary, let size = device.diskGiB, size < PlayerFiles.newDiskGiB {
                    Button("\(size) GiB · 切換至 64 GiB 裝置…") { device.showSettings(tab: .data) }
                        .buttonStyle(.link).font(.system(size: 12)).padding(.top, 4)
                }
            }
            .padding(.leading, 24)
            .contentShape(Rectangle())
            .onTapGesture { player.selectDevice(device.id) }
            .onTapGesture(count: 2) {
                player.selectDevice(device.id)
                device.navigate()
            }
            Spacer()
            RoundButton(icon: device.isActive ? "macwindow" : "play",
                        title: device.isActive ? "顯示裝置" : "開啟 Android 桌面",
                        prominent: true) {
                player.selectDevice(device.id)
                device.navigate()
            }
            Spacer().frame(width: 14)
            RoundButton(icon: "ellipsis", title: "裝置選項", prominent: false) {
                player.selectDevice(device.id)
                device.showMenu()
            }
        }
        .padding(.leading, 20)
        .padding(.trailing, 24)
        .frame(height: 145)
        .background(selected && player.instances.count > 1 ? Color.white.opacity(0.03) : Color.clear)
    }

    private func badge(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Color.secondaryLabel)
            .padding(.horizontal, 6)
            .frame(height: 22)
            .background(Color(rgb: 0x373737), in: RoundedRectangle(cornerRadius: 3))
    }
}

private struct CreateDeviceSheet: View {
    @ObservedObject var player: PlayerController
    @Environment(\.dismiss) private var dismiss
    @State private var name = "新 Android 裝置"
    @State private var cores = 4
    @State private var memoryGB = 6
    @State private var isPhone = false
    @State private var image = DeviceImageChoice.automatic
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("新增 Android 裝置").font(.title3.bold())
            VStack(alignment: .leading, spacing: 6) {
                Text("裝置名稱").font(.system(size: 12, weight: .semibold))
                TextField("裝置名稱", text: $name).textFieldStyle(SettingFieldStyle())
            }
            HStack(spacing: 16) {
                HStack(spacing: 6) {
                    Text("處理器：").font(.system(size: 12, weight: .medium))
                    SettingPicker("處理器", $cores, [2, 4, 6, 8]) { "\($0) 核" }.frame(width: 78)
                }
                HStack(spacing: 6) {
                    Text("記憶體：").font(.system(size: 12, weight: .medium))
                    SettingPicker("記憶體", $memoryGB, [4, 6, 8]) { "\($0) GB" }.frame(width: 78)
                }
            }
            HStack(spacing: 12) {
                Text("螢幕比例：").font(.system(size: 12, weight: .medium))
                RadioChoice("平板 2560×1440", false, selection: $isPhone)
                RadioChoice(image == .android15 ? "手機 900×1600" : "手機 1440×2560", true, selection: $isPhone)
            }
            HStack {
                Text("系統版本")
                SettingPicker("系統版本", $image, DeviceImageChoice.allCases) { $0.rawValue }
                    .frame(width: 210)
            }
            if image == .android17 {
                SettingNote("API 37.0 · ANGLE + KosmicKrisp（ES 3.1）· 冷開機")
            } else if image == .android15 {
                SettingNote("API 35 · ANGLE + MoltenVK · 冷開機")
            }
            SettingNote("建立獨立的 64 GiB Google Play ARM64 裝置，可與現有裝置同時啟動。")
            if let errorMessage {
                Text(errorMessage).font(.system(size: 11)).foregroundStyle(.orange)
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("建立") { create() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 420)
        .background(Color(rgb: 0x292c2c))
    }

    private func create() {
        var profile = Profile.defaultProfile
        profile.cores = cores
        profile.memoryGB = memoryGB
        let phone = image == .android15 ? ScreenSpec.android15Phone : ScreenSpec.phones[1]
        let screen = isPhone ? phone : ScreenSpec.defaultTablet
        do {
            _ = try player.createDevice(name: name, profile: profile, screen: screen,
                                        image: image)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

struct PlayerView: View {
    @ObservedObject var device: DeviceController

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                DragArea()
                if device.editingKeymap {
                    KeymapToolbar(device: device)
                        .padding(.leading, 84).padding(.trailing, 10)
                } else {
                    HStack(spacing: 10) {
                        Text(device.managerName).font(.system(size: 14, weight: .semibold))
                            .lineLimit(1).allowsHitTesting(false)
                        if device.report?.isSoftwareRenderer == true {
                            Label("CPU 軟體渲染", systemImage: "exclamationmark.triangle.fill")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.orange)
                                .padding(.horizontal, 7).padding(.vertical, 2)
                                .background(.orange.opacity(0.16), in: Capsule())
                                .help("目前使用 CPU 軟體渲染，CPU 負載與耗電會明顯升高。請於設定 → 效能開啟「GPU 快速運算」並重新開機。")
                        }
                        Spacer()
                        HStack(spacing: 0) {
                            SymbolButton("play.fill", "返回", size: 12, width: 25) { device.navigate(.back) }
                                .rotationEffect(.degrees(180))
                            SymbolButton("circle.fill", "主畫面", size: 12, width: 25) { device.navigate(.home) }
                            SymbolButton("square.fill", "最近使用", size: 12, width: 25) { device.navigate(.recent) }
                        }
                        .background(.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 5))
                        SymbolButton("speaker.wave.2", "音量") { device.soundMenu() }
                        Button {
                            device.toggleKeymap()
                        } label: {
                            Image(systemName: device.keymap.enabled ? "gamecontroller.fill" : "gamecontroller")
                                .font(.system(size: 14, weight: .regular))
                                .foregroundStyle(device.keymap.enabled ? Color(rgb: 0x3887fc) : .white.opacity(0.74))
                                .frame(width: 26, height: 25)
                                .background(device.keymap.enabled ? Color(rgb: 0x3887fc).opacity(0.18) : .clear,
                                            in: RoundedRectangle(cornerRadius: 6))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(device.keymap.enabled ? "鍵盤映射已開啟（點按切換回一般打字）" : "開啟鍵盤映射（搖桿與快捷鍵）")
                        if device.keymap.enabled {
                            SymbolButton(device.keymap.showHints ? "eye" : "eye.slash",
                                         device.keymap.showHints ? "隱藏按鍵圖示（保留映射）" : "顯示按鍵圖示") {
                                device.toggleKeymapHints()
                            }
                        }
                        SymbolButton("slider.horizontal.3", "編輯鍵盤映射") { device.beginKeymapEditing() }
                        SymbolButton("keyboard", "螢幕鍵盤") { device.toggleKeyboard() }
                        Button("Google Play") { device.navigate(.play) }
                            .buttonStyle(.borderedProminent).controlSize(.small).tint(Color(rgb: 0x3887fc))
                            .font(.system(size: 12, weight: .semibold))
                            .help("前往 Google Play 商店")
                        SymbolButton("ellipsis", "更多選項", width: 21) { device.showMenu() }
                    }
                    .padding(.leading, 84).padding(.trailing, 10)
                    .disabled(!device.ready)
                }
            }
            .frame(height: 38)
            .background(Color.bar)
            ZStack {
                DisplayHost(view: device.display)
                if device.ready && (device.editingKeymap || (device.keymap.enabled && device.keymap.showHints)) {
                    KeymapOverlayView(device: device)
                }
                if !device.ready { splash }
                if let hint = device.hint {
                    VStack {
                        Spacer()
                        Text(hint).font(.system(size: 13, weight: .medium))
                            .padding(.vertical, 8).padding(.horizontal, 16)
                            .background(.black.opacity(0.76), in: Capsule())
                            .padding(.bottom, 36)
                    }
                    .allowsHitTesting(false)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(.black)
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .ignoresSafeArea()
    }

    private var splash: some View {
        GeometryReader { proxy in
            ZStack {
                Image(nsImage: Artwork.wallpaper).resizable().scaledToFill()
                    .frame(width: proxy.size.width, height: proxy.size.height).clipped()
                VStack(spacing: 22) {
                    Image(nsImage: Artwork.mark).resizable().scaledToFit()
                        .frame(width: min(proxy.size.width * 0.15, 174))
                        .shadow(color: .black.opacity(0.14), radius: 14, y: 5)
                    Text(device.message).font(.system(size: 15, weight: .medium))
                    ProgressView(value: device.progress).progressViewStyle(.linear)
                        .tint(.white).frame(maxWidth: min(308, proxy.size.width * 0.4))
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
    }
}

private struct KeymapToolbar: View {
    @ObservedObject var device: DeviceController

    var body: some View {
        HStack(spacing: 7) {
            Toggle("搖桿", isOn: Binding(get: { device.keymap.joystick != nil },
                                      set: device.setJoystickEnabled))
            if let stick = device.keymap.joystick {
                Text("半徑 \(Int((stick.radius * 100).rounded()))%").monospacedDigit()
                Slider(value: Binding(get: { stick.radius }, set: { device.keymaps.draft?.joystick?.radius = $0 }),
                       in: VirtualJoystickConfig.radiusRange, step: 0.01)
                    .frame(minWidth: 52, maxWidth: 105)
                    .accessibilityLabel("搖桿半徑")
                    .help("相對於畫面短邊的比例")
            }
            Toggle("圖示", isOn: Binding(get: { device.keymap.showHints },
                                      set: { device.keymaps.draft?.showHints = $0 }))
                .help("遊玩時顯示按鍵圖示，隱藏不影響按鍵功能")
            Spacer(minLength: 0)
            Button("新增按鍵") { device.addKeymapButton() }
            Button("重置") { device.keymaps.reset() }.help("將草稿重置為預設值")
            Button("取消") { device.cancelKeymapEditing() }.help("取消編輯（Esc）")
            Button("完成") { device.finishKeymapEditing() }
                .buttonStyle(.borderedProminent).tint(Color(rgb: 0x3887fc))
        }
        .toggleStyle(.checkbox)
        .font(.system(size: 12))
        .controlSize(.small)
    }
}

private struct KeymapOverlayView: View {
    @ObservedObject var device: DeviceController
    private let space = "keymap-overlay"

    var body: some View {
        GeometryReader { proxy in
            let geometry = DisplayGeometry(surface: proxy.size, guest: device.display.currentGuestSize)
            ZStack {
                if device.editingKeymap {
                    Color.black.opacity(0.32)
                        .contentShape(Rectangle())
                        .onTapGesture { device.keymaps.selection = nil }
                }
                if let stick = device.keymap.joystick {
                    joystick(stick, geometry)
                }
                ForEach(device.keymap.buttons) { button in
                    skillButton(button, geometry)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .coordinateSpace(name: space)
        }
        .allowsHitTesting(device.editingKeymap)
    }

    private func joystick(_ stick: VirtualJoystickConfig, _ geometry: DisplayGeometry) -> some View {
        let rect = geometry.contentRect
        let radius = stick.radius * min(rect.width, rect.height)
        let offset = max(24, radius - 12)
        return ZStack {
            Circle().fill(.black.opacity(device.editingKeymap ? 0.5 : 0.25))
                .overlay(Circle().strokeBorder(.white.opacity(0.5)))
                .frame(width: radius * 2, height: radius * 2)
            if device.editingKeymap {
                Image(systemName: "move.3d").font(.caption)
            }
            ForEach(StickDirection.allCases, id: \.self) { direction in
                let label = PhysicalKeyMap.entry(for: stick[keyPath: direction.key])?.label ?? "?"
                let target = KeymapTarget.direction(direction)
                Button { device.selectKeymapTarget(target) } label: {
                    Text(label).font(.system(size: 11, weight: .bold))
                        .lineLimit(1).minimumScaleFactor(0.6)
                        .frame(width: 30, height: 24)
                        .background(device.keymaps.selection == target ? Color.blue : Color.black.opacity(0.45), in: Capsule())
                        .contentShape(Rectangle())
                }
                    .buttonStyle(.plain)
                    .accessibilityLabel("搖桿\(direction.rawValue)：\(label)")
                    .offset(x: direction == .left ? -offset : direction == .right ? offset : 0,
                            y: direction == .up ? -offset : direction == .down ? offset : 0)
            }
        }
        .frame(width: max(78, radius * 2), height: max(72, radius * 2))
        .contentShape(Circle())
        .simultaneousGesture(DragGesture(minimumDistance: 4, coordinateSpace: .named(space)).onChanged { value in
            guard device.editingKeymap, let point = geometry.normalized(value.location, inset: max(39, radius)) else { return }
            device.keymaps.draft?.joystick?.centerX = point.x
            device.keymaps.draft?.joystick?.centerY = point.y
        })
        .position(x: rect.minX + rect.width * stick.centerX, y: rect.minY + rect.height * stick.centerY)
    }

    private func skillButton(_ button: KeymapButtonConfig, _ geometry: DisplayGeometry) -> some View {
        let target = KeymapTarget.button(button.id)
        let selected = device.keymaps.selection == target
        let rect = geometry.contentRect
        let label = PhysicalKeyMap.entry(for: button.keyCode)?.label ?? button.label
        return ZStack(alignment: .topTrailing) {
            Button { device.selectKeymapTarget(target) } label: {
                Text(label).font(.system(size: 12, weight: .bold))
                    .lineLimit(1).minimumScaleFactor(0.65)
                    .frame(width: 36, height: 36)
                    .background(selected ? Color.blue : Color.black.opacity(device.editingKeymap ? 0.6 : 0.3), in: Circle())
                    .overlay(Circle().strokeBorder(.white.opacity(selected ? 1 : 0.65), lineWidth: selected ? 2 : 1))
                    .contentShape(Circle())
            }
                .buttonStyle(.plain)
                .accessibilityLabel("技能鍵 \(label)")
                .simultaneousGesture(DragGesture(minimumDistance: 3, coordinateSpace: .named(space)).onChanged { value in
                    guard device.editingKeymap, let point = geometry.normalized(value.location, inset: 24),
                          let i = device.keymap.buttons.firstIndex(where: { $0.id == button.id }) else { return }
                    device.keymaps.selection = target
                    device.keymaps.draft?.buttons[i].x = point.x
                    device.keymaps.draft?.buttons[i].y = point.y
                })
            if device.editingKeymap {
                Button { device.removeKeymapButton(button.id) } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 15)).foregroundStyle(.red, .white)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("刪除技能鍵 \(label)")
                .offset(x: 5, y: -5)
            }
        }
        .position(x: rect.minX + rect.width * button.x, y: rect.minY + rect.height * button.y)
    }
}
