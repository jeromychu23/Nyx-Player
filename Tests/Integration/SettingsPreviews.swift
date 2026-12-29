import AppKit
import SwiftUI
import Carbon.HIToolbox

/// In-process snapshots only. Creates neither a real player profile nor an Android instance.
@main @MainActor enum SettingsPreviews {
    static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.appearance = NSAppearance(named: .darkAqua)
        try testControllerPersistence()
        try testHostFeatures()
        let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("nyx-preview-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let files = PlayerFiles(root: scratch.appendingPathComponent("Nyx Player"))
        // A synthetic old device makes the upgrade path visible without reading the real AVD.
        try FileManager.default.createDirectory(at: files.avd, withIntermediateDirectories: true)
        try Data("disk.dataPartition.size=16G\n".utf8).write(to: files.avd.appendingPathComponent("config.ini"))
        try Data("fixture".utf8).write(to: files.userdataOverlay)
        let player = PlayerController(files: files)
        let names = ["device", "display", "performance", "data", "developer", "global"]
        precondition(names.count == SettingsTab.allCases.count)
        for (tab, name) in zip(SettingsTab.allCases, names) {
            guard NSImage(systemSymbolName: tab.symbol, accessibilityDescription: nil) != nil else {
                throw PlayerError("Missing settings symbol \(tab.symbol)")
            }
            let view = SettingsView(player: player, initial: PlayerSettings(), initialTab: tab)
            try render(view, name: name, size: NSSize(width: 500, height: tab.height), output: output)
        }
        let guide = GraphicsGuide(settings: PlayerSettings()).preferredColorScheme(.dark)
        let size = NSHostingView(rootView: guide).fittingSize
        guard size.width == 450, size.height > 240, size.height < 700 else {
            throw PlayerError("Unexpected graphics guide dimensions")
        }
        try render(guide, name: "graphics-guide", size: size, output: output)

        // Render multi-device manager & first-launch SDK setup previews.
        _ = try player.createDevice(name: "64G 遊戲機", screen: ScreenSpec.defaultTablet)
        let managerHeight = PlayerController.managerWindowHeight(deviceCount: player.instances.count,
                                                                 needsSDKSetup: !player.sdkReadiness.isReady)
        try render(ManagerView(player: player), name: "manager-multi",
                   size: NSSize(width: 640, height: managerHeight), output: output)

        let missingSDK = SDKReadiness(sdkRoot: nil, hasEmulator: false, hasADB: true,
                                      systemImage: nil, pinnedImage: nil)
        let sdkGuide = SDKSetupSheet(readiness: missingSDK, onRecheck: {}, onDismiss: {})
        let sdkSize = NSHostingView(rootView: sdkGuide).fittingSize
        guard sdkSize.width == 520, sdkSize.height > 300, sdkSize.height < 640 else {
            throw PlayerError("Unexpected SDK setup sheet dimensions: \(sdkSize)")
        }
        try render(sdkGuide, name: "sdk-setup", size: sdkSize, output: output)
    }

    private static func render(_ view: some View, name: String, size: NSSize, output: URL) throws {
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        host.safeAreaRegions = []
        let frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSApp.appearance
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.frame = frame
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.12))
        host.displayIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
            throw PlayerError("Unable to capture \(name)")
        }
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let data = rep.representation(using: .png, properties: [:]), data.count > 5_000 else {
            throw PlayerError("Empty preview \(name)")
        }
        try data.write(to: output.appendingPathComponent(name + ".png"), options: .atomic)
        print("Rendered \(name) \(rep.pixelsWide) × \(rep.pixelsHigh)")
        window.close()
    }

    private static func testControllerPersistence() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("nyx-prefs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = PlayerFiles(root: root)
        let player = PlayerController(files: files)
        var draft = player.preferences
        draft.device.name = "未儲存的測試機"
        draft.display.kind = .phone
        draft.performance.muteWhenMinimized = true
        draft.performance.quickBoot = true
        draft.developer.preferADB5555 = false
        draft.global.exitPolicy = .direct
        draft.profile.refreshRate = 90
        guard player.managerName == "我的安卓", !FileManager.default.fileExists(atPath: files.settingsURL.path) else {
            throw PlayerError("The draft was committed before Save")
        }
        draft.device.presetCode = "SM-S9280"
        draft.device.name = "測試平板"
        try player.saveSettings(draft)
        let reloaded = PlayerController(files: files)
        guard player.preferences == draft, reloaded.preferences == draft,
              reloaded.managerName == "測試平板", reloaded.profile.refreshRate == 90,
              try reloaded.preferences.runtimePlan.screen == draft.display.phone,
              try reloaded.preferences.runtimePlan.quickBoot,
              try reloaded.preferences.runtimePlan.handset.name == "Samsung Galaxy S24 Ultra",
              !reloaded.isActive else {
            throw PlayerError("Controller settings round trip failed")
        }
        var invalid = draft
        invalid.device.name = ""
        do {
            try reloaded.saveSettings(invalid)
            throw NSError(domain: "invalid draft accepted", code: 1)
        } catch is PlayerError { }
        guard try files.loadSettings() == draft, reloaded.preferences == draft else {
            throw PlayerError("Rejected save changed the last valid settings")
        }
        let original = PlayerFiles(root: root.appendingPathComponent("Device", isDirectory: true))
        try FileManager.default.createDirectory(at: original.avd, withIntermediateDirectories: true)
        let sentinel = original.avd.appendingPathComponent("userdata-qemu.img")
        try Data("original".utf8).write(to: sentinel)
        try Data("disk.dataPartition.size=16G\n".utf8).write(to: original.avd.appendingPathComponent("config.ini"))
        let controller = PlayerController(files: original)
        guard controller.diskGiB == 16 else { throw PlayerError("Legacy disk not detected") }
        var new = controller.preferences
        new.global.customDirectory = original.largeDevice.path
        try controller.saveSettings(new, storage: .create)
        let selected = PlayerController(files: original)
        guard selected.diskGiB == 64, try selected.deviceFiles().root.path == original.largeDevice.path else {
            throw PlayerError("Fresh storage selection was not persisted")
        }
        let offline = root.appendingPathComponent("Temporarily disconnected")
        try FileManager.default.moveItem(at: original.largeDevice, to: offline)
        let volumeInfo = [NSWorkspace.volumeURLUserInfoKey: original.largeDevice]
        selected.storageVolumeChanged(Notification(name: NSWorkspace.didUnmountNotification, userInfo: volumeInfo))
        guard selected.diskGiB == nil else { throw PlayerError("Disconnected volume not detected") }
        do {
            _ = try selected.deviceFiles()
            throw NSError(domain: "Missing storage silently fell back to default", code: 1)
        } catch is PlayerError { }
        try FileManager.default.moveItem(at: offline, to: original.largeDevice)
        selected.storageVolumeChanged(Notification(name: NSWorkspace.didMountNotification, userInfo: volumeInfo))
        guard selected.diskGiB == 64 else { throw PlayerError("Reconnected volume not detected") }
        new.global.customDirectory = nil
        try selected.saveSettings(new)
        guard selected.diskGiB == 16, try selected.deviceFiles().root.path == original.root.path,
              try Data(contentsOf: sentinel) == Data("original".utf8) else {
            throw PlayerError("Legacy device did not survive switching back")
        }
        // Verify multi-instance creation, shared global settings propagation, rename, and deletion in controller.
        let multi = PlayerController(files: original)
        let game = try multi.createDevice(name: "64G 遊戲機")
        let phone = try multi.createDevice(name: "備用手機", screen: ScreenSpec.phones[1])
        guard multi.instances.count == 3 else { throw PlayerError("Expected 3 instances") }
        var phoneDraft = phone.preferences
        phoneDraft.global.customCursor = true
        phoneDraft.global.preventAppNap = true
        phoneDraft.global.exitPolicy = .direct
        try phone.saveSettings(phoneDraft)
        guard multi.primary.preferences.global.customCursor,
              multi.primary.preferences.global.preventAppNap,
              multi.primary.preferences.global.exitPolicy == .direct,
              game.preferences.global.customCursor,
              game.preferences.global.exitPolicy == .direct else {
            throw PlayerError("Shared global settings did not persist")
        }
        let reloadedMulti = PlayerController(files: original)
        guard reloadedMulti.instances.allSatisfy({
            $0.preferences.global.customCursor && $0.preferences.global.preventAppNap &&
                $0.preferences.global.exitPolicy == .direct
        }) else {
            throw PlayerError("Shared global settings did not propagate on reload")
        }
        try multi.renameDevice(game, newName: "主力遊戲機")
        guard game.managerName == "主力遊戲機" else { throw PlayerError("Rename failed") }
        try multi.deleteDevice(phone)
        try multi.deleteDevice(game)
        guard multi.instances.count == 1 else { throw PlayerError("Deletion failed") }
        print("Verified legacy 16 GiB → new 64 GiB → unavailable location → intact original")
        print("Verified multi-instance create, shared global settings, rename and delete")
        print("Controller draft isolation, persistence, rejection and runtime mapping verified")
    }

    private static func testHostFeatures() throws {
        let visible = CGRect(x: 0, y: 0, width: 1440, height: 850)
        let portrait = PlayerController.windowSize(width: 1080, height: 1920, visible: visible)
        let landscape = PlayerController.windowSize(width: 1920, height: 1080, visible: visible)
        guard portrait.height > portrait.width, landscape.height < landscape.width,
              portrait.height <= visible.height, landscape.width <= visible.width else {
            throw PlayerError("Window rotation exceeded screen bounds")
        }
        let display = AndroidDisplay()
        display.configure(screen: .defaultTablet, showFPS: true, autoRotate: true, enhancedGraphics: false,
                          customCursor: true)
        let labels = display.layer?.sublayers?.compactMap { $0 as? CATextLayer } ?? []
        guard let fps = labels.first(where: { $0.string as? String == "Host — FPS" }), !fps.isHidden else {
            throw PlayerError("FPS layer missing")
        }
        display.setRendererBadge("Apple GPU", isSoftware: false, guestMode: "60.00 Hz")
        guard let badge = labels.first(where: { $0.string as? String == "Apple GPU  ·  Guest 60.00 Hz" }),
              !badge.isHidden else {
            throw PlayerError("Missing guest refresh or hardware badge")
        }
        display.setRendererBadge("CPU 軟體", isSoftware: true)
        guard badge.string as? String == "Software  ·  Guest —" else { throw PlayerError("Software HUD fallback") }
        let cursor = AndroidDisplay.nyxCursor
        guard cursor.hotSpot == NSPoint(x: 12, y: 12),
              cursor.image.representations.contains(where: { $0.pixelsWide == 48 && $0.pixelsHigh == 48 }) else {
            throw PlayerError("Retina cursor missing")
        }
        let image = NSImage(size: NSSize(width: 16, height: 9), flipped: false) { rect in
            NSColor.black.setFill()
            rect.fill()
            return true
        }
        guard let frame = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            throw PlayerError("Test frame missing")
        }
        for _ in 0..<10 {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.09))
            display.update(frame)
        }
        guard let rate = fps.string as? String, rate.hasPrefix("Host "), rate.hasSuffix(" FPS"), rate != "Host 0.0 FPS" else {
            throw PlayerError("FPS count did not follow new frames")
        }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 1.25))
        guard fps.string as? String == "Host 0.0 FPS" else { throw PlayerError("FPS kept stale value") }
        display.configure(screen: .defaultTablet, showFPS: false, autoRotate: false, enhancedGraphics: true,
                          customCursor: false)
        guard fps.isHidden, badge.isHidden else { throw PlayerError("FPS was not hidden") }
        let activity = VMActivity()
        activity.setEnabled(true)
        activity.setEnabled(true)
        activity.setEnabled(false)
        activity.setEnabled(false)
        print("Verified Retina cursor, orientation, hardware/software HUD, guest Hz, host FPS, idle and hide. Exercised App Nap activity lifecycle")

        // Dispatch a private Carbon event directly to this process. Never synthesize a system keypress.
        var calls = 0
        var shortcut: BossKey?
        do { shortcut = try BossKey { calls += 1 } }
        catch { print("Skipped shortcut test because registration is unavailable"); return }
        var event: EventRef?
        guard CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed),
                          0, 0, &event) == noErr, let event else { throw PlayerError("Missing test event") }
        defer { ReleaseEvent(event) }
        var hotkey = EventHotKeyID(signature: 0x4E595850, id: 1)
        guard SetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                MemoryLayout.size(ofValue: hotkey), &hotkey) == noErr else {
            throw PlayerError("Could not configure test event")
        }
        withExtendedLifetime(shortcut) { _ = SendEventToEventTarget(event, GetApplicationEventTarget()) }
        guard calls == 1 else { throw PlayerError("Global shortcut callback failed") }
        shortcut = nil
        _ = SendEventToEventTarget(event, GetApplicationEventTarget())
        guard calls == 1 else { throw PlayerError("Shortcut remained registered after disabling") }
        print("Verified shortcut registration, application event dispatch and unregistration")
    }
}
