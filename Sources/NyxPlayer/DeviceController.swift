import AppKit
import SwiftUI

final class DeviceWindow: NSWindow {
    override func deminiaturize(_ sender: Any?) {
        guard isMiniaturized, !isReleasedWhenClosed, attachedSheet == nil else {
            return super.deminiaturize(sender)
        }
        // Remove the Dock tile without its blocking animation. Retain the window, view and VM.
        close()
        makeKeyAndOrderFront(sender)
    }
}

/// Owns the full runtime, window, display, settings, and input lifecycle for a single Android device instance.
final class DeviceController: NSObject, ObservableObject, Identifiable, NSWindowDelegate {
    var id: String { record.id }
    @Published var record: DeviceRecord
    @Published private(set) var preferences: PlayerSettings
    var profile: Profile { session?.profile ?? preferences.profile }
    var screen: ScreenSpec { session?.plan.screen ?? preferences.display.selection }
    var managerName: String { preferences.device.name }
    var imageKind: SystemImageKind { record.imageKind }
    private(set) var settingsLoadError: String?
    @Published var status = "未開機"
    @Published var busy = false
    @Published var ready = false
    @Published var progress: Double = 0
    @Published var message = ""
    @Published var hint: String?
    @Published var report: GuestReport?
    @Published private(set) var diskGiB: Int?
    @Published private(set) var isManagingDisk = false
    @Published var keymaps = KeymapEditor()
    var keymap: KeymapConfig { keymaps.draft ?? keymaps.saved }
    var editingKeymap: Bool { keymaps.draft != nil }
    private var keyCapture: Any?
    private var copyInProgress = false

    let files: PlayerFiles
    let pasteboard: NSPasteboard
    let display = AndroidDisplay()
    weak var app: PlayerController?
    private var session: Runtime?
    #if VIDEO_BENCH
    var benchmarkSession: Runtime? { session }
    #endif
    private(set) var device: NSWindow?
    private(set) var settings: NSWindow?
    private var isStopping = false
    private var hintTimer: DispatchWorkItem?
    var isActive: Bool { session != nil }

    init(record: DeviceRecord, settingsFiles: PlayerFiles, pasteboard: NSPasteboard = .general,
         app: PlayerController? = nil) {
        self.record = record
        self.files = settingsFiles
        self.pasteboard = pasteboard
        self.app = app
        do {
            var loaded = try settingsFiles.loadSettings()
            // Keep settings imageKind strictly bound to the device's immutable kind.
            loaded.imageKind = record.imageKind
            self.preferences = loaded
        } catch {
            self.preferences = PlayerSettings(profile: settingsFiles.loadProfile(), imageKind: record.imageKind)
            self.settingsLoadError = "無法讀取「\(record.name)」的設定，已保留原檔並暫停啟動。請還原有效的設定檔後重試。\n\(error.localizedDescription)"
        }
        super.init()
        display.controller = self
        diskGiB = try? deviceFiles().diskSizeGiB()
        keymaps = KeymapEditor(settingsFiles.loadKeymap())
        display.setKeymap(keymap)
        if settingsLoadError != nil { status = "請檢查設定" }
    }

    func deviceFiles() throws -> PlayerFiles {
        if let session { return session.files }
        let root: URL
        if record.isPrimary {
            root = try StorageLocation.resolve(configuredPath: preferences.global.customDirectory,
                                               fallbackRoot: files.root)
        } else {
            root = try StorageLocation.resolve(configuredPath: record.storagePath,
                                               fallbackRoot: files.root)
        }
        return PlayerFiles(root: root, avdName: record.avdName, identifierStore: files.identifierStore)
    }

    func refreshRecord(_ updated: DeviceRecord) {
        record = updated
        if preferences.device.name != updated.name {
            preferences.device.name = updated.name
        }
        device?.title = managerName
        if let settings {
            settings.title = managerName + " - 設定"
        }
        diskGiB = try? deviceFiles().diskSizeGiB()
    }

    func makeWindow(_ title: String, size: NSSize, resizable: Bool) -> NSWindow {
        var style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
        if resizable { style.insert(.resizable) }
        let type = resizable ? DeviceWindow.self : NSWindow.self
        let window = type.init(contentRect: NSRect(origin: .zero, size: size), styleMask: style,
                               backing: .buffered, defer: false)
        window.title = title
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.backgroundColor = NSColor(white: 0.12, alpha: 1)
        window.appearance = NSAppearance(named: .darkAqua)
        window.isReleasedWhenClosed = false
        window.delegate = self
        return window
    }

    func showDevice() {
        if device == nil {
            let visible = app?.managerWindow?.screen?.visibleFrame
                ?? NSScreen.main?.visibleFrame
                ?? NSScreen.screens.first?.visibleFrame
                ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            let size = PlayerController.windowSize(width: screen.width, height: screen.height, visible: visible)
            let window = makeWindow(managerName, size: size, resizable: true)
            let host = NSHostingView(rootView: PlayerView(device: self))
            host.sizingOptions = []
            host.safeAreaRegions = []
            window.contentView = host
            window.setContentSize(size)
            window.contentMinSize = NSSize(width: 580, height: 340)
            window.collectionBehavior.insert(.fullScreenPrimary)
            window.center()
            // Slightly cascade additional windows so multiple running devices don't stack invisibly.
            if record.index > 0 {
                let offset = CGFloat((record.index % 5) * 28)
                var frame = window.frame
                frame.origin.x = min(visible.maxX - frame.width, frame.origin.x + offset)
                frame.origin.y = max(visible.minY, frame.origin.y - offset)
                window.setFrame(frame, display: false)
            }
            device = window
        }
        if device?.isMiniaturized == true { device?.deminiaturize(nil) }
        device?.makeKeyAndOrderFront(nil)
        device?.makeFirstResponder(display)
        app?.selectDevice(record.id)
    }

    func displaySizeDidChange(width: Int, height: Int) {
        guard let device, !device.styleMask.contains(.fullScreen),
              let visible = device.screen?.visibleFrame, width > 0, height > 0 else { return }
        let current = device.frame
        let size = PlayerController.windowSize(width: width, height: height, visible: visible)
        let x = max(visible.minX, min(visible.maxX - size.width, current.midX - size.width / 2))
        let y = max(visible.minY, min(visible.maxY - size.height, current.midY - size.height / 2))
        device.setFrame(NSRect(origin: NSPoint(x: x, y: y), size: size), display: true)
    }

    func showSettings(tab: SettingsTab = .device) {
        app?.selectDevice(record.id)
        if let settings, settings.isVisible {
            settings.makeKeyAndOrderFront(nil)
            return
        }
        let imei: String
        do { imei = try files.loadIdentifier() }
        catch { alert(error.localizedDescription); return }
        let size = NSSize(width: 500, height: tab.height)
        let window = makeWindow(managerName + " - " + tab.rawValue, size: size, resizable: false)
        window.styleMask.remove(.miniaturizable)
        let host = NSHostingView(rootView: SettingsView(device: self, initial: preferences,
                                                        imei: imei, initialTab: tab))
        host.sizingOptions = []
        host.safeAreaRegions = []
        window.contentView = host
        window.setContentSize(size)
        window.center()
        settings = window
        window.makeKeyAndOrderFront(nil)
    }

    func resizeSettings(for tab: SettingsTab) {
        guard let window = settings else { return }
        window.title = tab == .global ? tab.rawValue : managerName + " - " + tab.rawValue
        var frame = window.frame
        frame.origin.y = frame.maxY - tab.height
        frame.size.height = tab.height
        if let visible = window.screen?.visibleFrame { frame.origin.y = max(frame.minY, visible.minY) }
        window.setFrame(frame, display: true)
    }

    func saveSettings(_ incoming: PlayerSettings, imei: String, storage: StorageOperation = .select) throws {
        var draft = incoming
        guard draft.imageKind == record.imageKind else {
            throw PlayerError("裝置的系統映像類型建立後不可變更。請另行建立新裝置。")
        }
        if !record.isPrimary {
            // Secondary devices are managed directly by DeviceRegistry paths.
            draft.global.customDirectory = nil
        }
        _ = try draft.runtimePlan
        guard !isManagingDisk else { throw PlayerError("正在處理裝置磁碟，請稍候。") }
        let switching = record.isPrimary && draft.global.customDirectory != preferences.global.customDirectory
        guard !switching || !isActive else { throw PlayerError("請先將 Android 完整關機，再切換儲存位置。") }
        guard imei.isEmpty || Profile.validIMEI(imei) else { throw PlayerError(Profile.imeiHint) }
        if imei.isEmpty, try !files.loadIdentifier().isEmpty {
            let prompt = NSAlert()
            prompt.messageText = "清除已儲存的 IMEI？"
            prompt.informativeText = "清除後，這台裝置的設定將不再保留原號碼。"
            prompt.addButton(withTitle: "取消")
            prompt.addButton(withTitle: "清除並儲存").hasDestructiveAction = true
            guard prompt.runModal() == .alertSecondButtonReturn else { return }
        }
        try app?.validateBossKey(for: draft)
        if switching, let path = draft.global.customDirectory {
            let target = URL(fileURLWithPath: path, isDirectory: true)
            switch storage {
            case .select:
                _ = try StorageLocation.resolve(configuredPath: path, fallbackRoot: files.root)
            case .create:
                try StorageLocation.createNew(at: target, sourceRoot: try deviceFiles().root)
            case .copy:
                let source = try deviceFiles().root
                manageDisk("複製裝置中") {
                    try StorageLocation.migrate(from: source, to: target, avdName: self.record.avdName)
                } completion: { [self] _ in
                    try commitSettings(draft, imei: imei)
                }
                return
            }
        }
        try commitSettings(draft, imei: imei)
    }

    func syncAppGlobalPreferences(from source: GlobalPreferences) {
        var updated = preferences
        updated.global.bossKey = source.bossKey
        updated.global.customCursor = source.customCursor
        updated.global.preventAppNap = source.preventAppNap
        updated.global.exitPolicy = source.exitPolicy
        guard updated != preferences else { return }
        preferences = updated
        applyHostSettings()
    }

    private func commitSettings(_ draft: PlayerSettings, imei: String) throws {
        try files.saveSettings(draft, imei: imei)
        if preferences.global.customDirectory != draft.global.customDirectory { report = nil }
        settingsLoadError = nil
        preferences = draft
        record.name = draft.device.name
        if record.isPrimary {
            let storage = draft.global.customDirectory ?? files.root.path
            record.storagePath = URL(fileURLWithPath: storage, isDirectory: true).standardizedFileURL.path
        }
        diskGiB = try? deviceFiles().diskSizeGiB()
        applyHostSettings()
        try app?.syncAfterSettingsChange(self)
        if !isActive { status = "未開機" }
        device?.title = managerName
        closeSettings()
    }

    func applyHostSettings() {
        display.configure(screen: screen, showFPS: preferences.display.showFPS,
                          autoRotate: preferences.display.autoRotate,
                          enhancedGraphics: session?.plan.enhancedGraphics ?? preferences.display.enhancedGraphics,
                          customCursor: preferences.global.customCursor)
        app?.refreshActivity()
        updateWindowPolicy()
    }

    func storageVolumeChanged(_ event: Notification) {
        let watchedPath: String?
        if record.isPrimary {
            watchedPath = preferences.global.customDirectory
        } else {
            watchedPath = record.storagePath
        }
        guard let path = watchedPath,
              let volume = event.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL,
              (URL(fileURLWithPath: path).standardizedFileURL.path + "/")
                .hasPrefix(volume.standardizedFileURL.path + "/") else { return }
        if event.name == NSWorkspace.didUnmountNotification {
            diskGiB = nil
            report = nil
            if isActive {
                stop()
                alert("「\(managerName)」的儲存磁碟已中斷連線。請等 Android 關閉，重新連接原磁碟後再開機。")
            }
        } else {
            diskGiB = try? deviceFiles().diskSizeGiB()
        }
        if !isActive && !isManagingDisk { status = diskGiB == nil ? "請重新連接磁碟" : "未開機" }
    }

    func refreshStorage() { if ready { session?.refreshStorage() } }

    func compactDisk() throws {
        guard !isActive, !isManagingDisk else { throw PlayerError("請等 Android 完全關機後再整理。") }
        let target = try deviceFiles()
        let kind = record.imageKind
        manageDisk("整理磁碟中") {
            try DiskCompactor.compact(target, sdk: AndroidSDK.locate(files: target, kind: kind))
        } completion: { saved in
            let result = NSAlert()
            result.messageText = "磁碟整理完成"
            result.informativeText = saved > 0
                ? "已釋放 \(ByteCountFormatter.string(fromByteCount: saved, countStyle: .file)) 的 Mac 磁碟空間。"
                : "沒有可回收的空間，已保留原檔。"
            result.runModal()
        }
    }

    func resetSystemDiskOverlay() throws {
        guard record.imageKind.allowsDeveloperPrivileges else {
            throw PlayerError("Google Play 映像不支援可寫系統磁碟或差異層還原。")
        }
        guard !isActive, !isManagingDisk else { throw PlayerError("請等裝置完全關機後再還原系統磁碟。") }
        let target = try deviceFiles()
        let kind = record.imageKind
        manageDisk("還原系統磁碟中") {
            try SystemDiskOverlay.reset(target, imageKind: kind)
        } completion: { freed in
            let result = NSAlert()
            result.messageText = "系統磁碟差異層已還原"
            result.informativeText = freed > 0
                ? "已清除系統分割區寫入差異（釋放 \(ByteCountFormatter.string(fromByteCount: freed, countStyle: .file))），已保留安裝的 App 與使用者資料。"
                : "目前沒有系統磁碟寫入差異，系統分割區已是初始狀態。"
            result.runModal()
        }
    }

    func manageDisk<T>(_ label: String, work: @escaping () throws -> T,
                       completion: @escaping (T) throws -> Void) {
        isManagingDisk = true
        status = label
        DispatchQueue.global(qos: .utility).async {
            let result = Result { try work() }
            DispatchQueue.main.async { [self] in
                isManagingDisk = false
                status = "未開機"
                do { try completion(result.get()) }
                catch { alert(error.localizedDescription) }
            }
        }
    }

    func closeSettings() { settings?.close() }

    func markSettingsEdited(_ edited: Bool) { settings?.isDocumentEdited = edited }

    func mayDiscardSettings() -> Bool {
        guard let settings, settings.isDocumentEdited else { return true }
        settings.makeKeyAndOrderFront(nil)
        let prompt = NSAlert()
        prompt.messageText = "捨棄「\(managerName)」尚未儲存的設定？"
        prompt.informativeText = "選擇「繼續編輯」可回到設定視窗儲存修改。"
        prompt.addButton(withTitle: "繼續編輯")
        prompt.addButton(withTitle: "捨棄變更").hasDestructiveAction = true
        return prompt.runModal() == .alertSecondButtonReturn
    }

    func windowWillClose(_ notification: Notification) {
        if notification.object as? NSWindow === settings {
            settings = nil
        }
    }

    func navigate(_ destination: Destination? = nil) {
        if isStopping || isManagingDisk { return }
        if let session {
            showDevice()
            if let destination, ready { session.navigate(destination) }
            device?.makeFirstResponder(display)
            return
        }
        do {
            var stored = try files.loadSettings()
            stored.imageKind = record.imageKind
            if let shared = app?.primary.preferences.global, !record.isPrimary {
                stored.global.bossKey = shared.bossKey
                stored.global.customCursor = shared.customCursor
                stored.global.preventAppNap = shared.preventAppNap
                stored.global.exitPolicy = shared.exitPolicy
            }
            if stored != preferences {
                try app?.validateBossKey(for: stored)
                preferences = stored
            }
            settingsLoadError = nil
            guard let bridge = Bundle.main.url(forAuxiliaryExecutable: "Nyx-Bridge"),
                  let launcher = Bundle.main.url(forResource: "Nyx-Launcher", withExtension: "apk") else {
                throw PlayerError("請開啟打包完成的 Nyx Player.app。")
            }
            let plan = try stored.runtimePlan
            let run = try Runtime(files: deviceFiles(), plan: plan, bridge: bridge, launcher: launcher,
                                  onEvent: { [weak self] in self?.handle($0) },
                                  onRawFrame: { [weak self] bytes, width, height, bytesPerRow, mapping in
                                      self?.display.submitFrame(bytes: bytes, width: width,
                                                                height: height, bytesPerRow: bytesPerRow, mapping: mapping)
                                  })
            session = run
            status = "啟動中"
            message = "準備啟動"
            progress = 0.03
            busy = true
            ready = false
            report = nil
            showDevice()
            applyHostSettings()
            let initialTarget: Destination = destination ?? .home
            run.start(initialTarget)
        } catch { alert(error.localizedDescription) }
    }

    func send(_ data: [String: Any]) {
        if ready && !editingKeymap { session?.input(data) }
    }

    func copySelection() {
        guard ready, !editingKeymap, !copyInProgress, let session,
              device?.isKeyWindow == true, device?.firstResponder === display else { return }
        let generation = pasteboard.changeCount
        copyInProgress = true
        session.copySelection { [weak self, weak session] text in
            guard let self else { return }
            self.copyInProgress = false
            guard self.ready, !self.editingKeymap, self.session === session,
                  self.device?.isKeyWindow == true, self.device?.firstResponder === self.display,
                  self.pasteboard.changeCount == generation else { return }
            guard let text else {
                self.showHint("未收到新的 Android 選取文字，Mac 剪貼簿已保留")
                return
            }
            self.pasteboard.clearContents()
            self.pasteboard.setString(text, forType: .string)
        }
    }

    private func handle(_ event: RuntimeEvent) {
        switch event {
        case let .progress(step, percent):
            if !isStopping { message = step; progress = percent }
        case let .ready(report):
            guard !isStopping else { return }
            self.report = report
            display.setRendererBadge(report.shortRenderer, isSoftware: report.isSoftwareRenderer, guestMode: report.displayMode)
            status = "已開機"
            progress = 1
            busy = false
            ready = true
            updateWindowPolicy()
            device?.makeFirstResponder(display)
        case let .storage(value):
            report?.storage = value
        case let .notice(message):
            showHint(message)
        case let .ended(failure):
            cancelKeymapEditing()
            display.releaseInputs()
            session = nil
            app?.refreshActivity()
            isStopping = false
            ready = false
            busy = false
            status = "未開機"
            hint = nil
            display.setRendererBadge("", isSoftware: false)
            display.update(nil)
            device?.orderOut(nil)
            app?.didEndInstance(self, failure: failure)
        }
    }

    func showHint(_ message: String) {
        hintTimer?.cancel()
        hint = message
        let cleanup = DispatchWorkItem { [weak self] in self?.hint = nil }
        hintTimer = cleanup
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.6, execute: cleanup)
    }

    func alert(_ message: String) {
        if let app {
            app.alert(message)
            return
        }
        let alert = NSAlert()
        alert.messageText = "Nyx Player"
        alert.informativeText = message
        alert.addButton(withTitle: "好")
        alert.alertStyle = .warning
        alert.runModal()
    }

    func toggleKeyboard() {
        navigate(.keyboard)
        device?.makeFirstResponder(display)
    }

    @objc func toggleKeymap() {
        display.releaseInputs()
        do { try keymaps.toggle(\.enabled, in: files) }
        catch { showHint(error.localizedDescription); return }
        display.setKeymap(keymap)
        showHint(keymap.enabled ? "已開啟鍵盤映射" : "已切回一般鍵盤輸入")
        device?.makeFirstResponder(display)
    }

    func toggleKeymapHints() {
        do { try keymaps.toggle(\.showHints, in: files) }
        catch { showHint(error.localizedDescription) }
        device?.makeFirstResponder(display)
    }

    @objc func beginKeymapEditing() {
        guard ready, !editingKeymap else { return }
        showDevice()
        display.releaseInputs()
        keymaps.begin()
        device?.makeFirstResponder(display)
        showHint("拖曳調整位置；點選方向或技能鍵，再按新鍵。Esc 取消")
        keyCapture = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            guard let self, event.window === self.device, self.editingKeymap else { return event }
            if event.type == .keyDown && !event.isARepeat {
                self.captureKeyForEditor(event)
            }
            return nil
        }
    }

    func cancelKeymapEditing() {
        guard editingKeymap else { return }
        keymaps.cancel()
        endKeyCapture()
        showHint("已取消鍵位編輯")
    }

    private func endKeyCapture() {
        if let keyCapture { NSEvent.removeMonitor(keyCapture) }
        keyCapture = nil
        device?.makeFirstResponder(display)
    }

    func finishKeymapEditing() {
        guard editingKeymap else { return }
        do { try keymaps.commit(to: files) }
        catch { showHint(error.localizedDescription); return }
        endKeyCapture()
        display.setKeymap(keymap)
        showHint("鍵位配置已儲存")
    }

    func setJoystickEnabled(_ enabled: Bool) {
        do { try keymaps.setJoystickEnabled(enabled) }
        catch { showHint(error.localizedDescription) }
    }

    func addKeymapButton() {
        do {
            guard let id = try keymaps.draft?.addButton() else { return }
            selectKeymapTarget(.button(id))
        } catch { showHint(error.localizedDescription) }
    }

    func removeKeymapButton(_ id: UUID) {
        keymaps.draft?.buttons.removeAll { $0.id == id }
        if keymaps.selection == .button(id) { keymaps.selection = nil }
    }

    func selectKeymapTarget(_ target: KeymapTarget) {
        guard editingKeymap else { return }
        keymaps.selection = target
        device?.makeFirstResponder(display)
        showHint("按下新鍵以重新綁定，Esc 取消編輯")
    }

    func captureKeyForEditor(_ event: NSEvent) {
        guard editingKeymap, !event.isARepeat else { return }
        guard event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else {
            showHint("組合鍵保留給快捷功能，請按單一按鍵。")
            return
        }
        if event.keyCode == 53 { cancelKeymapEditing(); return }
        guard let target = keymaps.selection else { showHint("請先選取方向或技能鍵"); return }
        do {
            try keymaps.draft?.rebind(target, to: event.keyCode)
            keymaps.selection = nil
            if let entry = PhysicalKeyMap.entry(for: event.keyCode) { showHint("已綁定為「\(entry.label)」") }
        } catch { showHint(error.localizedDescription) }
    }

    func search() {
        guard imageKind.supportsPlayStore else {
            showHint("開發者映像不含 Google Play 商店。")
            return
        }
        let alert = NSAlert()
        alert.messageText = "搜尋 Google Play"
        alert.informativeText = "輸入想要安裝的應用程式名稱。"
        let field = NSSearchField(frame: .init(x: 0, y: 0, width: 300, height: 26))
        field.placeholderString = "搜尋應用程式"
        alert.accessoryView = field
        alert.addButton(withTitle: "搜尋")
        alert.addButton(withTitle: "取消")
        alert.window.initialFirstResponder = field
        if alert.runModal() == .alertFirstButtonReturn {
            let query = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            navigate(query.isEmpty ? .play : .search(query))
        }
    }

    @objc func stop() {
        guard let session, !isStopping else { return }
        cancelKeymapEditing()
        display.releaseInputs()
        isStopping = true
        status = "關機中"
        message = "正在關閉 Android 裝置"
        busy = true
        progress = 1
        ready = false
        session.stop()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if isManagingDisk { return false }
        if sender === settings { return mayDiscardSettings() }
        if sender === device, isActive {
            stop()
            return false
        }
        return true
    }

    func windowDidResignKey(_ notification: Notification) {
        if notification.object as? NSWindow === device { display.releaseInputs(); updateWindowPolicy() }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        if notification.object as? NSWindow === device {
            app?.selectDevice(record.id)
            device?.makeFirstResponder(display)
        }
        updateWindowPolicy()
    }

    func windowDidChangeOcclusionState(_ notification: Notification) { updateWindowPolicy() }
    func windowDidMiniaturize(_ notification: Notification) { updateWindowPolicy() }
    func windowDidDeminiaturize(_ notification: Notification) { updateWindowPolicy() }

    func updateWindowPolicy() {
        guard let device, let session else { return }
        let mode = WindowPowerPolicy.mode(
            isKeyWindow: device.isKeyWindow,
            appActive: NSApp.isActive,
            appHidden: NSApp.isHidden,
            miniaturized: device.isMiniaturized,
            visible: device.occlusionState.contains(.visible),
            throttleInBackground: preferences.performance.throttleInBackground
        )
        session.setVideoMode(mode)
        session.setMinimized(device.isMiniaturized, mute: preferences.performance.muteWhenMinimized)
    }

    func showMenu() {
        app?.deviceMenu(for: self, shortcuts: false).popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    func soundMenu() {
        let menu = NSMenu()
        let up = NSMenuItem(title: "提高音量", action: #selector(louder), keyEquivalent: "")
        up.target = self
        let down = NSMenuItem(title: "降低音量", action: #selector(quieter), keyEquivalent: "")
        down.target = self
        let muteItem = NSMenuItem(title: "切換靜音", action: #selector(mute), keyEquivalent: "")
        muteItem.target = self
        menu.addItem(up)
        menu.addItem(down)
        menu.addItem(muteItem)
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    @objc private func louder() { navigate(.louder) }
    @objc private func quieter() { navigate(.quieter) }
    @objc private func mute() { navigate(.mute) }
}
