import AppKit
import Combine
import Sparkle
import SwiftUI

final class PlayerController: NSObject, ObservableObject, NSApplicationDelegate, NSWindowDelegate {
    let files: PlayerFiles
    let registry: DeviceRegistry
    let pasteboard: NSPasteboard
    @Published private(set) var instances: [DeviceController] = []
    @Published var selectedID: String = DeviceRegistry.primaryID
    @Published var showingCreateSheet = false
    @Published var showingSDKSetup = false
    @Published var showingUpdateSheet = false
    @Published private(set) var sdkReadiness: SDKReadiness
    @Published private(set) var availableUpdate: UpdateRelease?
    @Published private(set) var checkingUpdates = false
    @Published private var dismissedUpdateTag: String?
    @MainActor private lazy var updateInstaller = SPUStandardUpdaterController(
        startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil
    )

    var showsUpdateBanner: Bool {
        guard let update = availableUpdate else { return false }
        return dismissedUpdateTag != update.tag
    }

    private var registryLoadError: String?
    private let activity = VMActivity()
    private var bossKey: BossKey?
    private var manager: NSWindow?
    var managerWindow: NSWindow? { manager }
    private var wantsQuit = false
    private var instanceSubscriptions = [AnyCancellable]()

    var primary: DeviceController {
        instances.first(where: { $0.record.isPrimary }) ?? instances[0]
    }
    var selected: DeviceController {
        instances.first(where: { $0.record.id == selectedID }) ?? primary
    }

    var preferences: PlayerSettings { selected.preferences }
    var profile: Profile { selected.profile }
    var screen: ScreenSpec { selected.screen }
    var managerName: String { selected.managerName }
    var status: String { selected.status }
    var busy: Bool { selected.busy }
    var ready: Bool { selected.ready }
    var progress: Double { selected.progress }
    var message: String { selected.message }
    var hint: String? { selected.hint }
    var report: GuestReport? { selected.report }
    var diskGiB: Int? { selected.diskGiB }
    var isManagingDisk: Bool { anyManagingDisk }
    var keymaps: KeymapEditor { selected.keymaps }
    var keymap: KeymapConfig { selected.keymap }
    var editingKeymap: Bool { selected.editingKeymap }
    var display: AndroidDisplay { selected.display }
    var isActive: Bool { selected.isActive }
    var anyActive: Bool { instances.contains(where: \.isActive) }
    var anyManagingDisk: Bool { instances.contains(where: \.isManagingDisk) }

    init(files: PlayerFiles = .local, pasteboard: NSPasteboard = .general) {
        self.files = files
        self.registry = DeviceRegistry(root: files.root)
        self.pasteboard = pasteboard
        self.sdkReadiness = AndroidSDK.readiness(files: files)
        super.init()
        let records: [DeviceRecord]
        do {
            records = try registry.load()
        } catch {
            registryLoadError = "無法讀取裝置清單（devices.json），已保留原檔並暫停變更。\n\(error.localizedDescription)"
            records = [
                DeviceRecord(id: DeviceRegistry.primaryID, index: 0, name: Profile.name,
                             avdName: files.avdName, storagePath: files.root.path, createdAt: Date())
            ]
        }
        instances = records.map { record in
            let sFiles = record.isPrimary ? files : registry.settingsFiles(for: record)
            return DeviceController(record: record, settingsFiles: sFiles, pasteboard: pasteboard, app: self)
        }
        selectedID = instances.first?.record.id ?? DeviceRegistry.primaryID
        let sharedGlobal = primary.preferences.global
        for instance in instances where !instance.record.isPrimary {
            instance.syncAppGlobalPreferences(from: sharedGlobal)
        }
        bindInstances()
    }

    private func bindInstances() {
        instanceSubscriptions = instances.map { instance in
            instance.objectWillChange.sink { [weak self] _ in
                guard let self, self.manager == nil || self.manager?.isVisible == true else { return }
                self.objectWillChange.send()
            }
        }
    }

    func hideManagerIfIdle() {
        guard let manager, manager.isVisible, manager.attachedSheet == nil,
              !showingCreateSheet, !showingSDKSetup, !showingUpdateSheet else { return }
        manager.orderOut(nil)
    }

    func selectDevice(_ id: String) {
        if instances.contains(where: { $0.record.id == id }) {
            selectedID = id
        }
    }

    func deviceFiles() throws -> PlayerFiles { try selected.deviceFiles() }

    func saveSettings(_ draft: PlayerSettings, storage: StorageOperation = .select) throws {
        try selected.saveSettings(draft, storage: storage)
    }

    func navigate(_ destination: Destination? = nil) { selected.navigate(destination) }
    func showSettings(tab: SettingsTab = .device) { selected.showSettings(tab: tab) }
    func beginKeymapEditing() { selected.beginKeymapEditing() }
    func cancelKeymapEditing() { selected.cancelKeymapEditing() }
    func finishKeymapEditing() { selected.finishKeymapEditing() }
    func selectKeymapTarget(_ target: KeymapTarget) { selected.selectKeymapTarget(target) }
    func addKeymapButton() { selected.addKeymapButton() }
    func removeKeymapButton(_ id: UUID) { selected.removeKeymapButton(id) }
    func toggleKeymap() { selected.toggleKeymap() }
    func toggleKeymapHints() { selected.toggleKeymapHints() }
    func stop() { selected.stop() }
    func search() { selected.search() }
    func showMenu() { selected.showMenu() }

    static func windowSize(width: Int, height: Int, visible: CGRect) -> CGSize {
        let ratio = CGFloat(width) / CGFloat(height)
        let maxHeight = max(302, visible.height - 85)
        let fitWidth = min(visible.width * 0.89, 1280, maxHeight * ratio)
        return CGSize(width: max(580, floor(fitWidth)), height: max(340, round(fitWidth / ratio) + 38))
    }

    static func managerWindowHeight(deviceCount: Int, needsSDKSetup: Bool = false,
                                    hasUpdateBanner: Bool = false) -> CGFloat {
        let rows = max(1, min(deviceCount, 3))
        let banners = (needsSDKSetup ? 38 : 0) + (hasUpdateBanner ? 38 : 0)
        return CGFloat(39 + banners + rows * 145)
    }

    func checkForUpdates(userInitiated: Bool) {
        guard !checkingUpdates else { return }
        checkingUpdates = true
        UpdateChecker.check { [weak self] result in
            guard let self else { return }
            self.checkingUpdates = false
            switch result {
            case .available(let release):
                let bannerBefore = self.showsUpdateBanner
                self.availableUpdate = release
                if userInitiated { self.dismissedUpdateTag = nil }
                if bannerBefore != self.showsUpdateBanner { self.resizeManagerWindow() }
                if userInitiated {
                    self.manager?.makeKeyAndOrderFront(nil)
                    self.showingUpdateSheet = true
                }
            case .upToDate(let current):
                let bannerBefore = self.showsUpdateBanner
                self.availableUpdate = nil
                if bannerBefore != self.showsUpdateBanner { self.resizeManagerWindow() }
                if userInitiated {
                    let notice = NSAlert()
                    notice.messageText = "目前已是最新版本"
                    notice.informativeText = "Nyx Player v\(current) 已是最新版本。"
                    notice.addButton(withTitle: "好")
                    notice.runModal()
                }
            case .failed(let reason):
                guard userInitiated else { return }
                let prompt = NSAlert()
                prompt.messageText = "無法檢查更新"
                prompt.informativeText = reason
                prompt.addButton(withTitle: "前往 GitHub Releases")
                prompt.addButton(withTitle: "關閉").keyEquivalent = "\u{1b}"
                if prompt.runModal() == .alertFirstButtonReturn {
                    NSWorkspace.shared.open(UpdateChecker.releasesPageURL)
                }
            }
        }
    }

    func dismissUpdateBanner() {
        guard let tag = availableUpdate?.tag else { return }
        dismissedUpdateTag = tag
        resizeManagerWindow()
    }

    func presentUpdateSheet() {
        guard availableUpdate != nil else {
            checkForUpdates(userInitiated: true)
            return
        }
        manager?.makeKeyAndOrderFront(nil)
        showingUpdateSheet = true
    }

    @MainActor func installUpdate() {
        guard !anyManagingDisk else {
            alert("請等待磁碟作業完成，再開始更新。")
            return
        }
        showingUpdateSheet = false
        updateInstaller.checkForUpdates(nil)
    }

    @discardableResult
    func refreshSDKReadiness(for device: DeviceController? = nil) -> SDKReadiness {
        let targetFiles = (try? (device ?? selected).deviceFiles()) ?? files
        let next = AndroidSDK.readiness(files: targetFiles)
        let bannerChanged = (next.isReady != sdkReadiness.isReady)
        sdkReadiness = next
        if bannerChanged { resizeManagerWindow() }
        return next
    }

    func presentSDKSetup(for device: DeviceController? = nil) {
        _ = refreshSDKReadiness(for: device)
        manager?.makeKeyAndOrderFront(nil)
        showingSDKSetup = true
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        makeMenuBar()
        _ = refreshSDKReadiness()
        let initialHeight = Self.managerWindowHeight(deviceCount: instances.count,
                                                     needsSDKSetup: !sdkReadiness.isReady)
        let window = primary.makeWindow("Nyx Player", size: NSSize(width: 640, height: initialHeight), resizable: false)
        window.delegate = self
        let host = NSHostingView(rootView: ManagerView(player: self))
        host.sizingOptions = []
        host.safeAreaRegions = []
        window.contentView = host
        window.setContentSize(NSSize(width: 640, height: initialHeight))
        window.center()
        manager = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        if let registryLoadError {
            alert(registryLoadError)
            return
        }
        if let loadError = primary.settingsLoadError {
            alert(loadError)
            return
        }
        for event in [NSWorkspace.didUnmountNotification, NSWorkspace.didMountNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(storageVolumeChanged),
                                                               name: event, object: nil)
        }
        do { try syncBossKey() }
        catch { alert(error.localizedDescription) }
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--play") { selected.navigate(.play) }
        else if args.contains("--home") { selected.navigate(.home) }
        else if args.contains("--settings") { selected.showSettings() }
        else if !sdkReadiness.isReady { showingSDKSetup = true }
        if !args.contains("--no-update-check") {
            checkForUpdates(userInitiated: false)
        }
    }

    func resizeManagerWindow() {
        guard let manager else { return }
        let targetHeight = Self.managerWindowHeight(deviceCount: instances.count,
                                                    needsSDKSetup: !sdkReadiness.isReady,
                                                    hasUpdateBanner: showsUpdateBanner)
        var frame = manager.frame
        let delta = targetHeight - frame.height
        if abs(delta) < 1 { return }
        frame.origin.y -= delta
        frame.size.height = targetHeight
        if let visible = manager.screen?.visibleFrame {
            frame.origin.y = max(visible.minY, frame.origin.y)
        }
        manager.setFrame(frame, display: true, animate: true)
    }

    @discardableResult
    func createDevice(name: String, profile: Profile = .defaultProfile,
                      screen: ScreenSpec = .defaultTablet, directory: URL? = nil,
                      image: DeviceImageChoice = .automatic) throws -> DeviceController {
        guard registryLoadError == nil else { throw PlayerError("無法修改裝置清單，請先修正 devices.json。") }
        let record = try registry.createDevice(name: name, profile: profile, screen: screen, directory: directory,
                                               image: image)
        let sFiles = registry.settingsFiles(for: record)
        let controller = DeviceController(record: record, settingsFiles: sFiles, pasteboard: pasteboard, app: self)
        controller.syncAppGlobalPreferences(from: primary.preferences.global)
        instances.append(controller)
        instances.sort { $0.record.index < $1.record.index }
        selectedID = record.id
        bindInstances()
        resizeManagerWindow()
        return controller
    }

    @discardableResult
    func cloneDevice(_ source: DeviceController, newName: String,
                     directory: URL? = nil) throws -> DeviceController {
        guard registryLoadError == nil else { throw PlayerError("無法修改裝置清單，請先修正 devices.json。") }
        guard !source.isActive, !source.isManagingDisk else {
            throw PlayerError("請先將「\(source.managerName)」完全關機，再複製裝置。")
        }
        let record = try registry.cloneDevice(id: source.record.id, newName: newName, directory: directory)
        let sFiles = registry.settingsFiles(for: record)
        let controller = DeviceController(record: record, settingsFiles: sFiles, pasteboard: pasteboard, app: self)
        controller.syncAppGlobalPreferences(from: primary.preferences.global)
        instances.append(controller)
        instances.sort { $0.record.index < $1.record.index }
        selectedID = record.id
        bindInstances()
        resizeManagerWindow()
        return controller
    }

    func renameDevice(_ target: DeviceController, newName: String) throws {
        guard registryLoadError == nil else { throw PlayerError("無法修改裝置清單，請先修正 devices.json。") }
        let updated = try registry.renameDevice(id: target.record.id, newName: newName)
        target.refreshRecord(updated)
    }

    @discardableResult
    func attachExistingDevice(name: String, storagePath: URL) throws -> DeviceController {
        guard registryLoadError == nil else { throw PlayerError("無法修改裝置清單，請先修正 devices.json。") }
        let record = try registry.attachExistingDevice(name: name, storagePath: storagePath)
        let sFiles = registry.settingsFiles(for: record)
        let controller = DeviceController(record: record, settingsFiles: sFiles, pasteboard: pasteboard, app: self)
        controller.syncAppGlobalPreferences(from: primary.preferences.global)
        instances.append(controller)
        instances.sort { $0.record.index < $1.record.index }
        selectedID = record.id
        bindInstances()
        resizeManagerWindow()
        return controller
    }

    func deleteDevice(_ target: DeviceController) throws {
        guard registryLoadError == nil else { throw PlayerError("無法修改裝置清單，請先修正 devices.json。") }
        guard !target.isActive, !target.isManagingDisk else {
            throw PlayerError("請先將「\(target.managerName)」關機後再刪除。")
        }
        guard target.mayDiscardSettings() else { return }
        target.closeSettings()
        _ = try registry.deleteDevice(id: target.record.id)
        instances.removeAll { $0.record.id == target.record.id }
        if selectedID == target.record.id {
            selectedID = instances.first?.record.id ?? DeviceRegistry.primaryID
        }
        bindInstances()
        resizeManagerWindow()
    }

    func promptRename(_ target: DeviceController) {
        let dialog = NSAlert()
        dialog.messageText = "重新命名裝置"
        dialog.informativeText = "輸入新的裝置名稱（1 至 32 個字元）。"
        let field = NSTextField(frame: .init(x: 0, y: 0, width: 280, height: 24))
        field.stringValue = target.managerName
        dialog.accessoryView = field
        dialog.addButton(withTitle: "儲存")
        dialog.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
        dialog.window.initialFirstResponder = field
        guard dialog.runModal() == .alertFirstButtonReturn else { return }
        do { try renameDevice(target, newName: field.stringValue) }
        catch { alert(error.localizedDescription) }
    }

    func promptClone(_ target: DeviceController) {
        guard registryLoadError == nil else {
            alert("無法修改裝置清單，請先修正 devices.json。")
            return
        }
        guard !target.isActive, !target.isManagingDisk else {
            alert("請先將「\(target.managerName)」完全關機，再複製裝置。")
            return
        }
        let dialog = NSAlert()
        dialog.messageText = "複製「\(target.managerName)」"
        dialog.informativeText = "複本會保留原裝置的 App 與使用者資料。"
        let field = NSTextField(frame: .init(x: 0, y: 0, width: 280, height: 24))
        field.stringValue = String((target.managerName + " 複本").prefix(32))
        dialog.accessoryView = field
        dialog.addButton(withTitle: "複製")
        dialog.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
        dialog.window.initialFirstResponder = field
        guard dialog.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue
        target.manageDisk("複製裝置中") {
            try self.registry.cloneDevice(id: target.record.id, newName: name)
        } completion: { [self] record in
            let sFiles = registry.settingsFiles(for: record)
            let controller = DeviceController(record: record, settingsFiles: sFiles,
                                              pasteboard: pasteboard, app: self)
            controller.syncAppGlobalPreferences(from: primary.preferences.global)
            instances.append(controller)
            instances.sort { $0.record.index < $1.record.index }
            selectedID = record.id
            bindInstances()
            resizeManagerWindow()
        }
    }

    func promptDelete(_ target: DeviceController) {
        guard !target.record.isPrimary else {
            alert("無法刪除主要裝置，請保留主要裝置或改為刪除其他裝置。")
            return
        }
        guard !target.isActive, !target.isManagingDisk else {
            alert("請先將「\(target.managerName)」關機後再刪除。")
            return
        }
        let isManaged = URL(fileURLWithPath: target.record.storagePath).standardizedFileURL.path
            .hasPrefix(registry.devicesDirectory.standardizedFileURL.path + "/")
        let dialog = NSAlert()
        dialog.messageText = "刪除「\(target.managerName)」？"
        dialog.informativeText = isManaged
            ? "將永久移除此裝置的設定、AVD 與所有使用者資料，無法復原。"
            : "只會從裝置清單移除此項目，保留外部目錄的檔案。"
        dialog.addButton(withTitle: "取消")
        dialog.addButton(withTitle: "刪除").hasDestructiveAction = true
        guard dialog.runModal() == .alertSecondButtonReturn else { return }
        do { try deleteDevice(target) }
        catch { alert(error.localizedDescription) }
    }

    func promptAttachExisting() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "加入裝置"
        panel.message = "選擇由 Nyx Player 建立的既有裝置資料夾（例如 64 GiB 裝置或外接磁碟裝置）。"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let name = String(url.lastPathComponent.prefix(32))
        do { _ = try attachExistingDevice(name: name.isEmpty ? "已匯入裝置" : name, storagePath: url) }
        catch { alert(error.localizedDescription) }
    }

    func syncAfterSettingsChange(_ instance: DeviceController) throws {
        if FileManager.default.fileExists(atPath: registry.fileURL.path) {
            try registry.syncRecord(id: instance.record.id, name: instance.record.name,
                                    storagePath: instance.record.isPrimary ? instance.record.storagePath : nil)
        }
        let shared = instance.preferences.global
        if !instance.record.isPrimary && primary.settingsLoadError == nil {
            var primaryDraft = primary.preferences
            let changed = primaryDraft.global.bossKey != shared.bossKey ||
                primaryDraft.global.customCursor != shared.customCursor ||
                primaryDraft.global.preventAppNap != shared.preventAppNap ||
                primaryDraft.global.exitPolicy != shared.exitPolicy
            if changed {
                primaryDraft.global.bossKey = shared.bossKey
                primaryDraft.global.customCursor = shared.customCursor
                primaryDraft.global.preventAppNap = shared.preventAppNap
                primaryDraft.global.exitPolicy = shared.exitPolicy
                try primary.files.saveSettings(primaryDraft)
            }
        }
        for other in instances where other !== instance {
            other.syncAppGlobalPreferences(from: shared)
        }
        try syncBossKey()
        refreshActivity()
    }

    func validateBossKey(for draft: PlayerSettings) throws {
        guard draft.global.bossKey, bossKey == nil else { return }
        _ = try makeBossKey()
    }

    private func syncBossKey() throws {
        if primary.preferences.global.bossKey {
            if bossKey == nil { bossKey = try makeBossKey() }
        } else {
            bossKey = nil
        }
    }

    private func makeBossKey() throws -> BossKey {
        try BossKey { [weak self] in
            guard let self else { return }
            if NSApp.isHidden {
                NSApp.unhide(nil)
                NSApp.activate(ignoringOtherApps: true)
                (self.selected.settings ?? (self.selected.isActive ? self.selected.device : self.manager))?
                    .makeKeyAndOrderFront(nil)
            } else {
                NSApp.hide(nil)
            }
        }
    }

    func refreshActivity() {
        activity.setEnabled(anyActive && primary.preferences.global.preventAppNap)
    }

    func didEndInstance(_ instance: DeviceController, failure: String?) {
        if wantsQuit {
            if !anyActive {
                NSApp.reply(toApplicationShouldTerminate: true)
            }
            return
        }
        if !anyActive {
            manager?.makeKeyAndOrderFront(nil)
        }
        if let failure { alert(failure) }
    }

    @objc func storageVolumeChanged(_ event: Notification) {
        for instance in instances {
            instance.storageVolumeChanged(event)
        }
    }

    func alert(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "Nyx Player"
        alert.informativeText = message
        alert.addButton(withTitle: "好")
        alert.alertStyle = .warning
        alert.runModal()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if anyManagingDisk { return false }
        if sender === manager {
            if let running = instances.first(where: \.isActive) {
                running.device?.makeKeyAndOrderFront(nil)
                return true
            }
            NSApp.terminate(nil)
            return false
        }
        return true
    }

    func applicationDidHide(_ notification: Notification) { instances.forEach { $0.updateWindowPolicy() } }
    func applicationDidUnhide(_ notification: Notification) { instances.forEach { $0.updateWindowPolicy() } }
    func applicationDidBecomeActive(_ notification: Notification) { instances.forEach { $0.updateWindowPolicy() } }
    func applicationDidResignActive(_ notification: Notification) {
        for instance in instances {
            instance.display.releaseInputs()
            instance.updateWindowPolicy()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if anyActive {
            for instance in instances where instance.isActive {
                if instance.device?.isMiniaturized == true {
                    instance.device?.deminiaturize(nil)
                }
                instance.device?.makeKeyAndOrderFront(nil)
            }
        } else {
            manager?.makeKeyAndOrderFront(nil)
        }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !anyManagingDisk else { return .terminateCancel }
        for instance in instances where !instance.mayDiscardSettings() { return .terminateCancel }
        let active = instances.filter(\.isActive)
        guard !active.isEmpty else { return .terminateNow }
        if primary.preferences.global.exitPolicy == .confirm {
            let prompt = NSAlert()
            prompt.messageText = active.count == 1
                ? "關閉「\(active[0].managerName)」並結束 Nyx Player？"
                : "關閉全部 \(active.count) 台執行中的裝置並結束 Nyx Player？"
            prompt.informativeText = "Android 會關機。請先儲存應用程式中正在編輯的內容。"
            prompt.addButton(withTitle: "結束")
            prompt.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
            guard prompt.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        }
        wantsQuit = true
        for instance in active { instance.stop() }
        return .terminateLater
    }

    private func item(_ title: String, _ action: Selector, _ key: String = "",
                      target: AnyObject? = nil) -> NSMenuItem {
        let result = NSMenuItem(title: title, action: action, keyEquivalent: key)
        result.target = target ?? self
        return result
    }

    func deviceMenu(for instance: DeviceController, shortcuts: Bool) -> NSMenu {
        let menu = NSMenu(title: "裝置")
        let target: AnyObject = shortcuts ? self : instance
        menu.addItem(item("Google Play 商店", shortcuts ? #selector(play) : #selector(openPlayForContext),
                          shortcuts ? "p" : "", target: shortcuts ? self : self))
        if !shortcuts { menu.items.last?.representedObject = instance }
        let homeItem = item("Android 桌面", shortcuts ? #selector(home) : #selector(openHomeForContext),
                            shortcuts ? "1" : "", target: self)
        if !shortcuts { homeItem.representedObject = instance }
        menu.addItem(homeItem)
        let searchItem = item("搜尋 Google Play…", shortcuts ? #selector(searchPlay) : #selector(searchPlayForContext),
                              shortcuts ? "f" : "", target: self)
        if !shortcuts { searchItem.representedObject = instance }
        menu.addItem(searchItem)
        menu.addItem(.separator())
        let toggleMap = item(instance.keymap.enabled ? "關閉鍵盤映射" : "開啟鍵盤映射",
                             shortcuts ? #selector(toggleSelectedKeymap) : #selector(DeviceController.toggleKeymap),
                             shortcuts ? "k" : "", target: target)
        if shortcuts { toggleMap.keyEquivalentModifierMask = [.option] }
        toggleMap.isEnabled = instance.ready && !instance.editingKeymap
        menu.addItem(toggleMap)
        let editMap = item("編輯鍵盤映射…",
                           shortcuts ? #selector(beginSelectedKeymapEditing) : #selector(DeviceController.beginKeymapEditing),
                           "", target: target)
        editMap.isEnabled = instance.ready && !instance.editingKeymap
        menu.addItem(editMap)
        menu.addItem(.separator())
        let prefsItem = item("裝置設定…", shortcuts ? #selector(openPreferences) : #selector(openPreferencesForContext),
                             shortcuts ? "," : "", target: self)
        if !shortcuts { prefsItem.representedObject = instance }
        menu.addItem(prefsItem)
        let storageItem = item("儲存空間與磁碟…", shortcuts ? #selector(openStorage) : #selector(openStorageForContext),
                               "", target: self)
        if !shortcuts { storageItem.representedObject = instance }
        menu.addItem(storageItem)
        if !shortcuts {
            menu.addItem(.separator())
            let renameItem = item("重新命名…", #selector(renameForContext), "", target: self)
            renameItem.representedObject = instance
            menu.addItem(renameItem)
            let cloneItem = item("複製裝置…", #selector(cloneForContext), "", target: self)
            cloneItem.representedObject = instance
            cloneItem.isEnabled = !instance.isActive && !instance.isManagingDisk
            menu.addItem(cloneItem)
            if !instance.record.isPrimary {
                let deleteItem = item("刪除裝置…", #selector(deleteForContext), "", target: self)
                deleteItem.representedObject = instance
                deleteItem.isEnabled = !instance.isActive && !instance.isManagingDisk
                menu.addItem(deleteItem)
            }
        }
        menu.addItem(.separator())
        menu.addItem(item("顯示管理器", #selector(revealManager), shortcuts ? "0" : ""))
        menu.addItem(.separator())
        let stopItem = item("關機", shortcuts ? #selector(stopSelected) : #selector(DeviceController.stop),
                            "", target: target)
        stopItem.isEnabled = instance.isActive
        menu.addItem(stopItem)
        return menu
    }

    private func makeMenuBar() {
        let menu = NSMenu()
        func add(_ submenu: NSMenu) {
            let heading = NSMenuItem()
            heading.submenu = submenu
            menu.addItem(heading)
        }
        let app = NSMenu(title: "Nyx Player")
        app.addItem(withTitle: "關於 Nyx Player", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
                    keyEquivalent: "")
        app.addItem(item("檢查更新…", #selector(checkForUpdatesManually)))
        app.addItem(.separator())
        app.addItem(item("新增裝置…", #selector(openNewDeviceSheet), "n"))
        app.addItem(item("裝置設定…", #selector(openPreferences), ","))
        app.addItem(item("Android SDK 環境引導…", #selector(openSDKSetup)))
        app.addItem(.separator())
        app.addItem(withTitle: "隱藏 Nyx Player", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "結束 Nyx Player", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        add(app)

        let edit = NSMenu(title: "編輯")
        for (name, action, shortcut) in [("剪下", "cut:", "x"), ("複製", "copy:", "c"),
                                         ("貼上", "paste:", "v"), ("全部選取", "selectAll:", "a")] {
            edit.addItem(withTitle: name, action: Selector(action), keyEquivalent: shortcut)
        }
        add(edit)
        add(deviceMenu(for: selected, shortcuts: true))
        let windows = NSMenu(title: "視窗")
        windows.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windows.addItem(withTitle: "關閉", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let fullscreen = windows.addItem(withTitle: "切換全螢幕", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
        fullscreen.keyEquivalentModifierMask = [.command, .control]
        add(windows)
        NSApp.windowsMenu = windows
        NSApp.mainMenu = menu
    }

    @objc private func revealManager() { manager?.makeKeyAndOrderFront(nil) }
    @objc private func checkForUpdatesManually() { checkForUpdates(userInitiated: true) }
    @objc private func openNewDeviceSheet() { manager?.makeKeyAndOrderFront(nil); showingCreateSheet = true }
    @objc private func openSDKSetup() { presentSDKSetup() }
    @objc private func openPreferences() { selected.showSettings() }
    @objc private func openStorage() { selected.showSettings(tab: .data) }
    @objc private func play() { selected.navigate(.play) }
    @objc private func home() { selected.navigate(.home) }
    @objc private func searchPlay() { selected.search() }
    @objc private func stopSelected() { selected.stop() }
    @objc private func toggleSelectedKeymap() { selected.toggleKeymap() }
    @objc private func beginSelectedKeymapEditing() { selected.beginKeymapEditing() }

    @objc private func openPlayForContext(_ sender: NSMenuItem) {
        (sender.representedObject as? DeviceController)?.navigate(.play)
    }
    @objc private func openHomeForContext(_ sender: NSMenuItem) {
        (sender.representedObject as? DeviceController)?.navigate(.home)
    }
    @objc private func searchPlayForContext(_ sender: NSMenuItem) {
        (sender.representedObject as? DeviceController)?.search()
    }
    @objc private func openPreferencesForContext(_ sender: NSMenuItem) {
        (sender.representedObject as? DeviceController)?.showSettings()
    }
    @objc private func openStorageForContext(_ sender: NSMenuItem) {
        (sender.representedObject as? DeviceController)?.showSettings(tab: .data)
    }
    @objc private func renameForContext(_ sender: NSMenuItem) {
        if let device = sender.representedObject as? DeviceController { promptRename(device) }
    }
    @objc private func cloneForContext(_ sender: NSMenuItem) {
        if let device = sender.representedObject as? DeviceController { promptClone(device) }
    }
    @objc private func deleteForContext(_ sender: NSMenuItem) {
        if let device = sender.representedObject as? DeviceController { promptDelete(device) }
    }
}

extension PlayerController: NSMenuItemValidation {
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(checkForUpdatesManually) {
            menuItem.title = checkingUpdates ? "正在檢查更新…" : "檢查更新…"
            return !checkingUpdates
        }
        if menuItem.action == #selector(stopSelected) { return selected.isActive }
        if menuItem.action == #selector(beginSelectedKeymapEditing) { return selected.ready && !selected.editingKeymap }
        if menuItem.action == #selector(toggleSelectedKeymap) {
            menuItem.title = selected.keymaps.saved.enabled ? "關閉鍵盤映射" : "開啟鍵盤映射"
            return selected.ready && !selected.editingKeymap
        }
        if let action = menuItem.action,
           [#selector(play), #selector(searchPlay), #selector(home)].contains(action) {
            return !selected.busy
        }
        return true
    }
}
