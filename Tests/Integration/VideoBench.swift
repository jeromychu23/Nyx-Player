import AppKit
import QuartzCore

// AppKit has no public event factory for trackpad magnification.
private final class MagnifyEvent: NSEvent {
    var step: NSEvent.Phase = .began
    var delta: CGFloat = 0
    var point: NSPoint = .zero
    override var phase: NSEvent.Phase { step }
    override var magnification: CGFloat { delta }
    override var locationInWindow: NSPoint { point }
}

// Instrumented QA build only. Count unique presented frames, not redraws or just gRPC callbacks.
@main enum VideoBench {
    private static let lock = NSLock()
    private static var frames = 0, draws = 0, lastDrawn = 0, slots = 0
    private static var sampleColors = Set<UInt32>()
    private static var resumeAfter = Int.max, resumedAt = 0.0, restored = 0.0
    static var received: Int { lock.withLock { frames } }
    static func receivedFrame() { lock.withLock { frames += 1 } }
    static func allocatedSlot() { lock.withLock { slots += 1 } }
    static func copiedPixel(_ pixel: UInt32) {
        // HomeActivity changes red and blue on each VSync, leaving green at 128.
        if (pixel >> 8) & 255 == 128 { lock.withLock { _ = sampleColors.insert(pixel) } }
    }
    static func presented(_ frame: Int, at time: CFTimeInterval) {
        lock.withLock {
            guard frame > lastDrawn else { return }
            lastDrawn = frame
            draws += 1
            if frame > resumeAfter && resumedAt == 0 { resumedAt = time }
        }
    }

    @MainActor static func main() throws {
        signal(SIGPIPE, SIG_IGN)
        let app = NSApplication.shared
        let files = PlayerFiles.local
        guard Bundle.main.bundleIdentifier == "local.nyx.player.qa",
              files.root.path.hasPrefix(NSTemporaryDirectory()),
              !FileManager.default.fileExists(atPath: files.root.path) else {
            throw PlayerError("Expected a new temporary QA device")
        }
        var settings = PlayerSettings()
        settings.developer.preferADB5555 = false
        try files.saveSettings(settings, imei: "")
        let controller = PlayerController(files: files, pasteboard: NSPasteboard.withUniqueName())
        app.setActivationPolicy(.regular)
        app.delegate = controller
        // The manager must exist before we invoke its default start action.
        let launch = NotificationCenter.default.addObserver(forName: NSApplication.didFinishLaunchingNotification,
                                                             object: app, queue: .main) { _ in
            DispatchQueue.main.async { (NSApp.delegate as? PlayerController)?.navigate() }
        }
        defer { NotificationCenter.default.removeObserver(launch) }
        Task { @MainActor in
            var status: Int32 = 0
            do {
                try await run(controller)
            } catch {
                print("VIDEO_BENCH_FAIL:", error.localizedDescription)
                status = 1
            }
            controller.pasteboard.releaseGlobally()
            controller.stop()
            for _ in 0..<300 where controller.isActive { try? await Task.sleep(for: .milliseconds(100)) }
            exit(controller.isActive ? 1 : status)
        }
        app.run()
    }

    private static func command(_ tool: String, _ args: [String]) throws -> String {
        try Child.capture(URL(fileURLWithPath: tool), args, env: ["PATH": "/usr/bin:/bin"], timeout: 15)
    }

    private static func cpuSeconds(_ pid: String) throws -> Double {
        let time = try command("/bin/ps", ["-p", pid, "-o", "time="])
        let fields = time.split(separator: ":").compactMap { Double($0) }
        guard fields.count == 2 else { throw PlayerError("Invalid CPU time: \(time)") }
        return fields[0] * 60 + fields[1]
    }

    private static func memory(_ pid: String) throws {
        let summary = try command("/usr/bin/vmmap", ["-summary", pid])
        let rows = summary.split(separator: "\n").filter {
            $0.contains("Physical footprint:") || $0.hasPrefix("MALLOC_LARGE ") || $0.hasPrefix("IOKit ")
        }
        guard !rows.isEmpty else { throw PlayerError("vmmap summary unavailable") }
        print(pid, rows.joined(separator: " | "))
    }

    // --game-input also covers Option dragging and the magnify responder.
    @MainActor private static func keymap(_ player: PlayerController, _ runtime: Runtime, _ window: NSWindow) async throws {
        func adb(_ args: [String]) throws -> String {
            let env = runtime.ports.environment(files: runtime.files, sdk: runtime.sdk, cores: runtime.profile.cores,
                                                fastGPU: runtime.plan.guest.fastGPU, gpuBackend: runtime.plan.guest.gpuBackend)
            return try Child.capture(runtime.sdk.adb, runtime.ports.adbTarget + args, env: env, timeout: 8)
        }
        func key(_ code: UInt16, flags: NSEvent.ModifierFlags = []) {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                        context: nil, characters: "x", charactersIgnoringModifiers: "x",
                                        isARepeat: false, keyCode: code)!
            NSApp.sendEvent(event)
        }
        player.beginKeymapEditing()
        try await Task.sleep(for: .milliseconds(300))
        let display = player.display
        let rect = DisplayGeometry(surface: display.bounds.size, guest: display.currentGuestSize).contentRect
        let up = CGPoint(x: rect.minX + rect.width * 0.16,
                         y: rect.minY + rect.height * 0.74 - max(24, min(rect.width, rect.height) * 0.1 - 12))
        func mouse(_ type: NSEvent.EventType, _ point: CGPoint, flags: NSEvent.ModifierFlags = []) {
            let event = NSEvent.mouseEvent(with: type, location: display.convert(point, to: nil),
                                           modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                                           clickCount: 1, pressure: 1)!
            NSApp.sendEvent(event)
        }
        mouse(.leftMouseDown, up)
        mouse(.leftMouseUp, up)
        try await Task.sleep(for: .milliseconds(150))
        guard player.keymaps.selection == .direction(.up) else { throw PlayerError("Cannot select up") }
        key(40, flags: .option)
        guard player.keymap.joystick?.upKey == 13 else { throw PlayerError("Accepted shortcut") }
        key(126)
        guard player.keymap.joystick?.upKey == 126 else { throw PlayerError("Capture failed") }
        key(53)
        guard !player.editingKeymap, player.keymap.joystick?.upKey == 13 else { throw PlayerError("Esc failed") }
        player.beginKeymapEditing()
        for (direction, code) in [(StickDirection.up, UInt16(126)), (.down, 125), (.left, 123), (.right, 124)] {
            player.selectKeymapTarget(.direction(direction))
            key(code)
        }
        // Replace J with a newly dragged F and check the result on the Android side.
        player.removeKeymapButton(player.keymap.buttons[1].id)
        player.addKeymapButton()
        key(3)
        try await Task.sleep(for: .milliseconds(300))
        let destination = CGPoint(x: rect.minX + rect.width * 0.76, y: rect.minY + rect.height * 0.80)
        mouse(.leftMouseDown, CGPoint(x: rect.midX, y: rect.midY))
        mouse(.leftMouseDragged, destination)
        mouse(.leftMouseUp, destination)
        try await Task.sleep(for: .milliseconds(150))
        guard let added = player.keymap.buttons.last, added.keyCode == 3,
              abs(added.x - 0.76) < 0.005, abs(added.y - 0.80) < 0.005 else {
            throw PlayerError("Skill drag or binding failed: \(String(describing: player.keymap.buttons.last))")
        }
        player.finishKeymapEditing()
        guard player.keymap.enabled, player.files.loadKeymap() == player.keymap else { throw PlayerError("Save failed") }
        for portrait in [false, true] {
            if portrait {
                _ = try adb(["shell", "settings", "put", "system", "accelerometer_rotation", "1"])
                _ = try adb(["emu", "rotate", "right"])
                for _ in 0..<80 where player.display.currentGuestSize.width > player.display.currentGuestSize.height {
                    try await Task.sleep(for: .milliseconds(100))
                }
            }
            window.setContentSize(CGSize(width: 850, height: 620))
            try await Task.sleep(for: .seconds(2))
            let size = player.display.currentGuestSize
            guard (size.height > size.width) == portrait else { throw PlayerError("Rotation failed") }
            _ = try adb(["logcat", "-c"])
            key(126)
            if !portrait { player.toggleKeymapHints() }
            guard !player.files.loadKeymap().showHints, player.keymap.enabled else {
                throw PlayerError("Hiding hints changed the mapping or did not persist")
            }
            key(49); key(3)
            try await Task.sleep(for: .milliseconds(500))
            let other = NSWindow(contentRect: .init(x: 0, y: 0, width: 100, height: 100),
                                 styleMask: [.titled], backing: .buffered, defer: false)
            other.makeKeyAndOrderFront(nil)
            try await Task.sleep(for: .milliseconds(500))
            guard other.isKeyWindow else { throw PlayerError("Focus did not switch") }
            window.makeKeyAndOrderFront(nil)
            other.orderOut(nil)
            let log = try adb(["logcat", "-d", "-s", "REAInput:I", "-v", "raw"])
            print(size, log)
            guard log.contains(portrait ? "portrait hit" : "landscape hit"), log.hasSuffix("released") else {
                throw PlayerError("Missing Android combo or final touch up")
            }
            if CommandLine.arguments.contains("--game-input") {
                try await Task.sleep(for: .milliseconds(250))
                _ = try adb(["logcat", "-c"])
                let center = CGPoint(x: display.bounds.midX, y: display.bounds.midY)
                mouse(.leftMouseDown, center, flags: .option)
                for offset in [80.0, -80.0] {
                    try await Task.sleep(for: .milliseconds(150))
                    mouse(.leftMouseDragged, CGPoint(x: center.x + offset, y: center.y), flags: .option)
                }
                try await Task.sleep(for: .milliseconds(150))
                mouse(.leftMouseUp, center, flags: .option)
                try await Task.sleep(for: .milliseconds(400))
                let pinch = try adb(["logcat", "-d", "-s", "REAInput:I", "-v", "raw"])
                print("option drag", size, pinch)
                guard pinch.contains("expanded"), pinch.contains("contracted"), pinch.hasSuffix("released") else {
                    throw PlayerError("Missing Android pinch or final touch up")
                }
                _ = try adb(["logcat", "-c"])
                let gesture = MagnifyEvent()
                gesture.point = display.convert(center, to: nil)
                for (phase, delta) in [(NSEvent.Phase.began, CGFloat(0)), (.changed, 0.5),
                                       (.changed, -1), (.ended, 0)] {
                    gesture.step = phase
                    gesture.delta = delta
                    display.magnify(with: gesture)
                    try await Task.sleep(for: .milliseconds(150))
                }
                let trackpad = try adb(["logcat", "-d", "-s", "REAInput:I", "-v", "raw"])
                print("magnify", size, trackpad)
                guard trackpad.contains("expanded"), trackpad.contains("contracted"), trackpad.hasSuffix("released") else {
                    throw PlayerError("Missing Android magnification or final touch up")
                }
            }
        }
        player.toggleKeymapHints()
        guard player.keymap.showHints, player.keymap.enabled else { throw PlayerError("Cannot restore hints") }
        print("KEYMAP_OK")
    }

    // Exercise the input models, Bridge and Android MotionEvent without sending host UI events.
    // --game-input separately verifies AppKit routing and focus loss on an unlocked Mac.
    @MainActor private static func checkDirectTouch(_ player: PlayerController, _ runtime: Runtime) async throws {
        let env = runtime.ports.environment(files: runtime.files, sdk: runtime.sdk, cores: runtime.profile.cores,
                                            fastGPU: runtime.plan.guest.fastGPU, gpuBackend: runtime.plan.guest.gpuBackend)
        func adb(_ args: [String]) throws -> String {
            try Child.capture(runtime.sdk.adb, runtime.ports.adbTarget + args, env: env, timeout: 8)
        }
        func send(_ updates: [TouchCommand]) {
            for update in updates { runtime.input(update.payload) }
        }
        func batch(_ updates: [TouchCommand]) {
            runtime.input(["type": "touch", "touches": updates.map(\.payload)])
        }

        // Video metadata carries the panel rotation even when the test window is hidden.
        runtime.setVideoMode(.active)
        var config = KeymapConfig(enabled: true)
        try config.rebind(.direction(.up), to: 126)
        try config.rebind(.button(config.buttons[1].id), to: 3)
        let engine = KeymapTouchEngine(config: config)
        enum Input: CaseIterable { case keyboard, gamepad, drag, magnify }
        for portrait in [false, true] {
            if portrait {
                _ = try adb(["shell", "settings", "put", "system", "accelerometer_rotation", "1"])
                _ = try adb(["emu", "rotate", "right"])
                for _ in 0..<80 where player.display.currentGuestSize.width > player.display.currentGuestSize.height {
                    try await Task.sleep(for: .milliseconds(100))
                }
            }
            try await Task.sleep(for: .seconds(2))
            let size = player.display.currentGuestSize
            guard (size.height > size.width) == portrait else { throw PlayerError("Rotation failed") }
            for mode in Input.allCases {
                _ = try adb(["logcat", "-c"])
                let expected: [String]
                switch mode {
                case .keyboard, .gamepad:
                    expected = [portrait ? "portrait hit" : "landscape hit"]
                    if mode == .keyboard {
                        for code: UInt16 in [126, 49, 3] {
                            send(engine.handleKeyDown(code, isRepeat: false, guestSize: size) ?? [])
                        }
                    } else {
                        send(engine.updateGamepad(GamepadState(vertical: 1), focused: true, guestSize: size))
                        let combo = GamepadState(vertical: 1, buttons: [true, true])
                        send(engine.updateGamepad(combo, focused: true, guestSize: size))
                    }
                    try await Task.sleep(for: .milliseconds(250))
                    if mode == .keyboard { send(engine.releaseAll()) }
                    else { send(engine.updateGamepad(GamepadState(), focused: true, guestSize: size)) }
                case .drag, .magnify:
                    expected = ["expanded", "contracted"]
                    let source: PinchGesture.Source = mode == .drag ? .optionDrag(origin: .zero) : .trackpad
                    let center = (Int(size.width / 2), Int(size.height / 2))
                    guard var gesture = PinchGesture(source: source, anchor: center, guest: size) else {
                        throw PlayerError("Invalid screen for pinch")
                    }
                    batch(gesture.contacts(down: true))
                    try await Task.sleep(for: .milliseconds(150))
                    batch(mode == .drag ? gesture.drag(to: CGPoint(x: 80, y: 0)) : gesture.magnify(by: 0.5))
                    try await Task.sleep(for: .milliseconds(150))
                    batch(mode == .drag ? gesture.drag(to: CGPoint(x: -80, y: 0)) : gesture.magnify(by: -1))
                    try await Task.sleep(for: .milliseconds(150))
                    batch(gesture.contacts(down: false))
                }
                try await Task.sleep(for: .milliseconds(400))
                let log = try adb(["logcat", "-d", "-s", "REAInput:I", "-v", "raw"])
                print(mode, size, log)
                guard expected.allSatisfy({ log.contains($0) }), log.hasSuffix("released") else {
                    throw PlayerError("Missing Android input or touch up for \(mode)")
                }
            }
        }
        print("TOUCH_DIRECT_OK")
    }

    // Uses a private Mac pasteboard and a local EditText, with no account or network required.
    @MainActor private static func checkTextInput(_ player: PlayerController, _ runtime: Runtime) async throws {
        func shell(_ command: String) throws -> String {
            let env = runtime.ports.environment(files: runtime.files, sdk: runtime.sdk)
            return try Child.capture(runtime.sdk.adb, runtime.ports.adbTarget + ["shell", command], env: env, timeout: 12)
        }
        _ = try shell("am start -W -a android.settings.SETTINGS")
        let dump = "uiautomator dump /data/local/tmp/nyx-input.xml >/dev/null && cat /data/local/tmp/nyx-input.xml"
        // UIAutomator may encode non-BMP characters as numeric XML references.
        func searchNodes() throws -> (field: XMLElement?, bar: XMLElement?) {
            let document = try XMLDocument(xmlString: shell(dump), options: [])
            let field = try document.nodes(forXPath: "//node[contains(@resource-id,'open_search_view_edit_text')]").first
            let bar = try document.nodes(forXPath: "//node[@resource-id='com.android.settings:id/search_action_bar']").first
            return (field as? XMLElement, bar as? XMLElement)
        }
        // Initial Settings launch can still be rendering after am start -W.
        // Wait for the actual search bar, then verify the focused EditText.
        var focused = false
        for _ in 0..<5 {
            try await Task.sleep(for: .milliseconds(350))
            let nodes = try searchNodes()
            if nodes.field?.attribute(forName: "focused")?.stringValue == "true" {
                focused = true
                break
            }
            if let bounds = nodes.bar?.attribute(forName: "bounds")?.stringValue {
                let xy = bounds.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
                if xy.count == 4 { _ = try shell("input tap \((xy[0]+xy[2])/2) \((xy[1]+xy[3])/2)") }
            }
        }
        guard focused else { throw PlayerError("No focused Settings search field") }
        let direct = CommandLine.arguments.contains("--text-direct")
        let display = player.display
        var expected = "繁體中文第一二三四五"
        func verifyText(_ expected: String) async throws {
            try await Task.sleep(for: .seconds(2))
            guard let actual = try searchNodes().field?.attribute(forName: "text")?.stringValue else {
                throw PlayerError("Settings search field disappeared")
            }
            guard actual == expected else {
                throw PlayerError("Unexpected guest text: \(actual)")
            }
        }
        if direct {
            for round in 1...5 {
                if round > 1 {
                    _ = try shell("input keycombination 113 29")
                    try await Task.sleep(for: .milliseconds(300))
                }
                let parts = ["繁體中文REA\(round)🌟"] + "第一二三四五".map(String.init)
                expected = parts.joined()
                for text in parts {
                    runtime.input(["type": "paste", "text": text])
                }
                try await verifyText(expected)
                print("PASTE_BURST_OK", round)
            }
        } else {
            let missing = NSRange(location: NSNotFound, length: 0)
            display.setMarkedText("取消", selectedRange: NSRange(location: 2, length: 0), replacementRange: missing)
            guard display.hasMarkedText() else { throw PlayerError("IME composition did not start") }
            guard let window = display.window, let escape = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
                charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53
            ) else { throw PlayerError("Cannot create Esc event") }
            NSApp.sendEvent(escape)
            guard !display.hasMarkedText() else { throw PlayerError("Esc did not cancel composition") }
            display.setMarkedText("失焦", selectedRange: NSRange(location: 2, length: 0), replacementRange: missing)
            guard display.hasMarkedText(), window.makeFirstResponder(nil), !display.hasMarkedText() else {
                throw PlayerError("Composition survived focus loss")
            }
            display.insertText("忽略", replacementRange: missing)
            guard window.makeFirstResponder(display) else { throw PlayerError("Cannot restore input focus") }
            print("IME_CANCEL_FOCUS_OK")
            player.pasteboard.setString("繁體中文", forType: .string)
            display.paste(nil)
            for letter in "第一二三四五" {
                display.setMarkedText("注音", selectedRange: NSRange(location: 2, length: 0), replacementRange: missing)
                display.insertText(String(letter), replacementRange: missing)
                guard !display.hasMarkedText() else { throw PlayerError("Marked text survived commit") }
            }
            try await verifyText(expected)
        }
        _ = try shell("input keycombination 113 29")
        try await Task.sleep(for: .milliseconds(300))
        if direct {
            let result = await withCheckedContinuation { continuation in
                runtime.copySelection { continuation.resume(returning: $0) }
            }
            guard result == expected else { throw PlayerError("Runtime clipboard mismatch") }
            print("TEXT_DIRECT_OK")
            return
        }
        display.copy(nil)
        for _ in 0..<25 where player.pasteboard.string(forType: .string) != expected {
            try await Task.sleep(for: .milliseconds(100))
        }
        guard player.pasteboard.string(forType: .string) == expected else { throw PlayerError("Copy back failed") }
        print("TEXT_INPUT_OK")
    }

    @MainActor private static func run(_ controller: PlayerController) async throws {
        for _ in 0..<1800 where !controller.ready { try await Task.sleep(for: .milliseconds(100)) }
        guard controller.ready, let runtime = controller.benchmarkSession,
              let window = controller.display.window else { throw PlayerError("Device not ready") }
        let focusLine = try command(runtime.sdk.adb.path, runtime.ports.adbTarget + ["shell", "dumpsys window | grep mCurrentFocus"])
        guard focusLine.contains("com.nyx.launcher/") else { throw PlayerError("Default launch did not reach Nyx home") }
        print("DEFAULT_HOME_OK")
        if CommandLine.arguments.contains("--text-direct") {
            try await checkTextInput(controller, runtime)
            guard CommandLine.arguments.contains("--touch-direct") else { return }
            controller.navigate(.home)
            try await Task.sleep(for: .seconds(2))
        }
        if CommandLine.arguments.contains("--touch-direct") {
            return try await checkDirectTouch(controller, runtime)
        }
        func focus() async throws {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            try await Task.sleep(for: .seconds(1))
            if CommandLine.arguments.contains("--game-input") || CommandLine.arguments.contains("--text-input") {
                for _ in 0..<4 where !window.isKeyWindow || !NSApp.isActive {
                    NSRunningApplication.current.activate(options: [.activateAllWindows])
                    window.makeKeyAndOrderFront(nil)
                    try await Task.sleep(for: .milliseconds(500))
                }
            }
            guard window.isKeyWindow, NSApp.isActive else { throw PlayerError("Benchmark needs foreground focus") }
        }
        if CommandLine.arguments.contains("--text-input") {
            try await focus()
            try await checkTextInput(controller, runtime)
            guard CommandLine.arguments.contains("--game-input") else { return }
            controller.navigate(.home)
            try await Task.sleep(for: .seconds(2))
        }
        if CommandLine.arguments.contains("--keymap") || CommandLine.arguments.contains("--game-input") {
            try await focus()
            return try await keymap(controller, runtime, window)
        }
        let player = String(getpid())
        let bridge = try command("/usr/bin/pgrep", ["-P", player, "-x", "Nyx-Bridge"])
        // Let first-boot package compilation finish before measuring steady-state video.
        try await Task.sleep(for: .seconds(50))
        try await focus()
        guard runtime.usingMMAP else { throw PlayerError("MMAP not active") }
        try memory(player); try memory(bridge)
        try await Task.sleep(for: .seconds(10))
        try memory(player); try memory(bridge)
        guard window.isKeyWindow else { throw PlayerError("Lost foreground focus during warmup") }
        guard lock.withLock({ sampleColors.count > 1 }) else { throw PlayerError("No changing pixels in Metal snapshots") }
        let initial = lock.withLock { (frames, draws, slots) }
        let start = CACurrentMediaTime()
        let cpu = try cpuSeconds(player), bridgeCPU = try cpuSeconds(bridge)
        try await Task.sleep(for: .seconds(30))
        let elapsed = CACurrentMediaTime() - start
        let final = lock.withLock { (frames, draws, slots) }
        let playerLoad = try 100 * (cpuSeconds(player) - cpu) / elapsed
        let bridgeLoad = try 100 * (cpuSeconds(bridge) - bridgeCPU) / elapsed
        let fps = Double(final.1 - initial.1) / elapsed
        print(String(format: "MMAP %.2f received/s, %.2f presented/s; CPU player %.2f%% + bridge %.2f%% = %.2f%%; slots %d -> %d",
                     Double(final.0 - initial.0) / elapsed, fps, playerLoad, bridgeLoad,
                     playerLoad + bridgeLoad, initial.2, final.2))
        try memory(player); try memory(bridge)
        guard runtime.usingMMAP, window.isKeyWindow else { throw PlayerError("Lost MMAP or focus") }
        let minimize = CACurrentMediaTime()
        window.miniaturize(nil)
        try await Task.sleep(for: .seconds(max(0, 2 - (CACurrentMediaTime() - minimize))))
        let paused = received
        try await Task.sleep(for: .seconds(1))
        guard window.isMiniaturized, paused == received else { throw PlayerError("Frames while minimized") }
        lock.withLock { resumeAfter = frames }
        let restore = CACurrentMediaTime()
        let observer = NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification,
                                                              object: window, queue: .main) { _ in
            guard window.occlusionState.contains(.visible) else { return }
            lock.withLock { if Self.restored == 0 { Self.restored = CACurrentMediaTime() } }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        window.deminiaturize(nil)
        window.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .seconds(1))
        let (first, restored) = lock.withLock { (resumedAt, Self.restored) }
        let latency = first - restored
        print(String(format: "Paused: 0 frames at 2–3s; AppKit restore %.1f ms, first fresh presentation after restore %.1f ms, total %.1f ms",
                     (restored - restore) * 1000, latency * 1000, (restored - restore + latency) * 1000))
        guard window.isKeyWindow, !window.isMiniaturized, window.firstResponder === controller.display,
              controller.ready, runtime.usingMMAP, restored >= restore, first >= restored, first - restore <= 0.2,
              fps >= 59, playerLoad + bridgeLoad < 3,
              initial.2 == final.2, (1...3).contains(final.2) else { throw PlayerError("Video thresholds not met") }
        print("VIDEO_BENCH_OK")
    }
}
