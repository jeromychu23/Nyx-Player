import Foundation
import Darwin

struct RendererClassification: Equatable {
    let label: String
    let shortLabel: String
    let isSoftware: Bool

    static func classify(glesLine: String, gpuMode: String? = nil) -> Self {
        let lowerGLES = glesLine.lowercased()
        let lowerMode = gpuMode?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""

        let isLavapipe = lowerGLES.contains("llvmpipe") || lowerGLES.contains("lavapipe") || lowerMode == "lavapipe"
        let isSwiftShader = lowerGLES.contains("swiftshader") || lowerMode == "swiftshader" || lowerMode == "swangle"

        if isLavapipe && isSwiftShader {
            return Self(label: "Lavapipe / SwiftShader（CPU 軟體渲染）", shortLabel: "CPU 軟體", isSoftware: true)
        }
        if isLavapipe {
            return Self(label: "Lavapipe（CPU 軟體渲染）", shortLabel: "CPU 軟體", isSoftware: true)
        }
        if isSwiftShader {
            return Self(label: "ANGLE / SwiftShader（CPU 軟體渲染）", shortLabel: "CPU 軟體", isSoftware: true)
        }
        if lowerMode == "software" {
            return Self(label: "CPU 軟體渲染", shortLabel: "CPU 軟體", isSoftware: true)
        }

        if lowerGLES.contains("kosmickrisp") {
            return Self(label: "Apple GPU (Metal / KosmicKrisp)", shortLabel: "Apple GPU", isSoftware: false)
        }
        if lowerGLES.contains("moltenvk") {
            return Self(label: "Apple GPU (Metal / MoltenVK)", shortLabel: "Apple GPU", isSoftware: false)
        }
        if lowerGLES.contains("apple") || lowerGLES.contains("metal") {
            return Self(label: "Apple GPU (Metal)", shortLabel: "Apple GPU", isSoftware: false)
        }
        return Self(label: "Android Emulator", shortLabel: "Emulator", isSoftware: false)
    }

    static func parseGPUMode(from hardwareINI: String) -> String? {
        for rawLine in hardwareINI.split(whereSeparator: \.isNewline) {
            let parts = rawLine.split(separator: "=", maxSplits: 1)
            guard parts.count == 2 else { continue }
            if parts[0].trimmingCharacters(in: .whitespaces) == "hw.gpu.mode" {
                let value = parts[1].trimmingCharacters(in: .whitespaces)
                return value.isEmpty ? nil : value
            }
        }
        return nil
    }
}

struct GuestFeaturePlan: Equatable {
    let phoneNumber: String?
    let cutout: DeveloperPreferences.Cutout
    let muteWhenMinimized: Bool
    let fastGPU: Bool
    let gpuBackend: PerformancePreferences.GPUBackend
    let moltenAppCompatibility: Bool

    init(phoneNumber: String, cutout: DeveloperPreferences.Cutout,
         muteWhenMinimized: Bool, fastGPU: Bool,
         gpuBackend: PerformancePreferences.GPUBackend = .metalGame,
         moltenAppCompatibility: Bool = false) throws {
        self.phoneNumber = try Self.normalizePhoneNumber(phoneNumber)
        self.cutout = cutout
        self.muteWhenMinimized = muteWhenMinimized
        self.fastGPU = fastGPU
        self.gpuBackend = gpuBackend
        self.moltenAppCompatibility = fastGPU && gpuBackend == .metalMoltenAngle && moltenAppCompatibility
    }

    var emulatorGPU: String { fastGPU ? "host" : "lavapipe" }

    static func normalizePhoneNumber(_ input: String) throws -> String? {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty { return nil }
        let allowed = CharacterSet(charactersIn: "+-() 0123456789")
        guard value.unicodeScalars.allSatisfy(allowed.contains),
              value.dropFirst().allSatisfy({ $0 != "+" }) else {
            throw PlayerError("手機號碼只能包含數字，以及開頭的 +、空格、括號或連字號。")
        }
        let digits = value.filter(\.isNumber)
        guard (1...15).contains(digits.count), digits.unicodeScalars.allSatisfy({ (48...57).contains($0.value) }) else {
            throw PlayerError("手機號碼需包含 1 至 15 位 ASCII 數字。")
        }
        return digits
    }

    func applyAfterBoot(runADB: ([String]) throws -> String,
                        runConsole: (String) throws -> String) throws {
        try GuestCutoutController.apply(cutout, runADB: runADB)
        if let phoneNumber {
            let response = try runConsole("phonenumber \(phoneNumber)")
            guard EmulatorConsoleClient.commandSucceeded(response) else {
                throw PlayerError("Android 模擬器未接受手機號碼設定。")
            }
        }
    }
}

// Native Metal exposes ES 3.0. Route only Google Play Services onto ANGLE so Sign-In WebView
// avoids EGL_BAD_CONFIG without forcing Chrome (GPU crash loop) or Play Store (inverted UI) onto MoltenVK ANGLE.
enum GuestLoginGraphics {
    private static let packages = "angle_gl_driver_selection_pkgs"
    private static let drivers = "angle_gl_driver_selection_values"
    static let targets = "com.google.android.gms"
    static let targetValues = "angle"
    private static let legacySelections: [(apps: String, values: String)] = [
        ("com.google.android.gms,com.android.vending,com.android.chrome,com.android.webview", "angle,angle,angle,angle"),
        ("com.google.android.gms,com.android.vending", "angle,angle"),
    ]
    private static let marker = "nyx_managed_login_angle"

    private static func isOwnedSelection(apps: String, values: String) -> Bool {
        (apps == targets && values == targetValues) ||
            legacySelections.contains { $0.apps == apps && $0.values == values }
    }

    // Reconcile at boot: Android may still have pending settings writes when QEMU exits.
    static func apply(_ plan: GuestFeaturePlan, shell: ([String]) throws -> String) throws {
        let needsANGLE = plan.fastGPU && plan.gpuBackend == .metalGame
        let managed = try shell(["settings", "get", "global", marker]) == "1"
        guard managed || needsANGLE else { return }
        let apps = try shell(["settings", "get", "global", packages])
        let values = try shell(["settings", "get", "global", drivers])
        if managed {
            guard isOwnedSelection(apps: apps, values: values) else {
                _ = try shell(["settings", "delete", "global", marker])
                return
            }
            if !needsANGLE {
                for key in [packages, drivers, marker] {
                    _ = try shell(["settings", "delete", "global", key])
                }
            } else if apps != targets || values != targetValues {
                try writeSelection(shell: shell)
                for pkg in ["com.google.android.gms", "com.android.vending", "com.android.chrome"] {
                    _ = try? shell(["am", "force-stop", pkg])
                }
            }
        } else if apps == "null", values == "null" {
            try writeSelection(shell: shell)
            // Restart pre-warmed Play Services UI so Sign-In WebView picks up ANGLE instead of ES 3.0.
            _ = try? shell(["am", "force-stop", "com.google.android.gms"])
        }
    }

    private static func writeSelection(shell: ([String]) throws -> String) throws {
        _ = try shell(["settings", "put", "global", packages, targets])
        do {
            _ = try shell(["settings", "put", "global", drivers, targetValues])
            _ = try shell(["settings", "put", "global", marker, "1"])
        } catch {
            for (key, value) in [(packages, targets), (drivers, targetValues)] {
                if (try? shell(["settings", "get", "global", key])) == value {
                    _ = try? shell(["settings", "delete", "global", key])
                }
            }
            throw error
        }
    }
}

enum GuestDisplayReconciler {
    static func signature(for screen: ScreenSpec) -> String {
        "\(screen.width)x\(screen.height)@\(screen.dpi)"
    }

    static func reconcile(screen: ScreenSpec, files: PlayerFiles, shell: ([String]) throws -> String) throws {
        try files.rejectSymlink(files.root)
        try files.rejectSymlink(files.displaySpec)
        let expected = signature(for: screen)
        let previous = try? String(contentsOf: files.displaySpec, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if previous == expected { return }
        _ = try shell(["wm", "size", "reset"])
        _ = try shell(["wm", "density", "reset"])
        try files.prepare()
        try PlayerFiles.privateWrite(Data(expected.utf8), to: files.displaySpec)
    }
}

enum GuestRadioController {
    static func disableUnusedRadios(shell: ([String]) throws -> String) {
        _ = try? shell(["settings", "put", "global", "ble_scan_always_enabled", "0"])
        _ = try? shell(["settings", "put", "global", "wifi_scan_always_enabled", "0"])
        _ = try? shell(["cmd", "bluetooth_manager", "disable"])
    }
}

final class GuestPowerController {
    private let lock = NSLock()
    private var sleeping = false
    private var loweredRefreshRate = false

    var isSleeping: Bool {
        lock.withLock { sleeping }
    }

    @discardableResult
    func setPaused(_ paused: Bool, effectiveRefreshRate: Int, shell: ([String]) throws -> String) -> Bool {
        for _ in 0..<2 {
            applyPause(paused, effectiveRefreshRate: effectiveRefreshRate, shell: shell)
            if lock.withLock({ sleeping == paused && (paused || !loweredRefreshRate) }) { return true }
        }
        return false
    }

    private func applyPause(_ paused: Bool, effectiveRefreshRate: Int, shell: ([String]) throws -> String) {
        lock.withLock {
            if paused, !sleeping {
                guard (try? shell(["input", "keyevent", "KEYCODE_SLEEP"])) != nil else { return }
                if effectiveRefreshRate > 30,
                   (try? shell(["settings", "put", "system", "peak_refresh_rate", "30.0"])) != nil {
                    loweredRefreshRate = true
                }
                sleeping = true
            } else if !paused {
                if loweredRefreshRate,
                   (try? shell(["settings", "put", "system", "peak_refresh_rate", "\(effectiveRefreshRate).0"])) != nil {
                    loweredRefreshRate = false
                }
                guard sleeping else { return }
                let woke = (try? shell(["input", "keyevent", "KEYCODE_WAKEUP"])) != nil
                _ = try? shell(["wm", "dismiss-keyguard"])
                if woke {
                    sleeping = false
                }
            }
        }
    }

    func restoreBeforeShutdown(effectiveRefreshRate: Int, shell: ([String]) throws -> String) {
        setPaused(false, effectiveRefreshRate: effectiveRefreshRate, shell: shell)
    }
}

/// Keep the trigger in the guest. A round trip through the host can miss EGL initialization.
/// Only the session's verified ADB transport runs this script. Closing its PTY stops logcat.
enum GuestAppGraphics {
    static let script = #"""
    set -eu
    dumpsys -t 3 SurfaceFlinger | grep -q '^GLES:.*ANGLE.*MoltenVK' || exit 1
    angle=debug.angle.feature_overrides_enabled
    hwui=debug.hwui.renderer
    target=exposeES32ForTesting
    restore() {
        if [ "$chrome" = 1 ] && [ "$(getprop "$angle")" = "$target" ]; then
            setprop "$angle" ""
        fi
        if [ "$previous" = skiagl ] && [ "$(getprop "$hwui")" = skiavk ]; then
            setprop "$hwui" skiagl
        fi
    }
    logcat -b events -v epoch -v threadtime -T "$(date '+%m-%d %H:%M:%S.%3N')" \
        -e ',com[.]android[.](chrome(:privileged_process[0-9]+)?|vending),' -s am_proc_start:I |
    while read -r stamp server thread level tag event; do
        [ "$tag" = 'am_proc_start:' ] || continue
        case "$event" in
            "[0,"*",com.android.chrome,"*activity,*|"[0,"*",com.android.chrome:privileged_process"[0-9]*,*) chrome=1 ;;
            "[0,"*",com.android.vending,"*activity,*) chrome=0 ;;
            *) continue ;;
        esac
        # Ignore stale starts, including a GPU process already covered by a Chrome launch.
        ms=${stamp%.*}${stamp#*.}
        case "$ms" in ''|*[!0-9]*) continue ;; esac
        age=$(( $(date +%s%3N) - ms ))
        [ "$age" -ge 0 ] && [ "$age" -lt 250 ] || continue
        [ -z "$(getprop "$angle")" ] || continue
        previous=$(getprop "$hwui")
        case "$previous" in skiagl|skiavk) ;; *) continue ;; esac
        # Both properties are guest-wide. Only undo our own writes, including on disconnect.
        trap restore EXIT
        trap 'exit 0' HUP INT TERM
        if [ "$chrome" = 1 ]; then setprop "$angle" "$target"; fi
        if [ "$previous" = skiagl ]; then setprop "$hwui" skiavk; fi
        sleep 0.6
        restore
        trap - EXIT INT TERM HUP
    done
    """#
}
enum GuestCutoutController {
    private static let prefix = "com.android.internal.display.cutout.emulation."
    private static let supported = [prefix + "corner", prefix + "tall"]

    static func apply(_ requested: DeveloperPreferences.Cutout,
                      runADB: ([String]) throws -> String) throws {
        let before = try readState(runADB)
        let available = Set(before.map(\.package))
        let target: String?
        switch requested {
        case .none: target = nil
        case .corner: target = prefix + "corner"
        case .centered: target = prefix + "tall"
        }

        if let target {
            guard available.contains(target) else {
                throw PlayerError("此 Android 映像沒有設定中選取的瀏海樣式。")
            }
            if !before.contains(where: { $0.enabled && $0.package == target }) {
                _ = try runADB(["shell", "cmd", "overlay", "enable-exclusive", "--category",
                                "--user", "0", target])
            }
        } else {
            for item in before where item.enabled && supported.contains(item.package) {
                _ = try runADB(["shell", "cmd", "overlay", "disable", "--user", "0", item.package])
            }
        }

        let after = try readState(runADB)
        let active = Set(after.filter(\.enabled).map(\.package))
        if let target {
            guard active.contains(target) else { throw PlayerError("Android 瀏海樣式未能套用。") }
        } else if !active.isDisjoint(with: supported) {
            throw PlayerError("Android 瀏海樣式未能還原。")
        }
    }

    private static func readState(_ runADB: ([String]) throws -> String) throws
        -> [(package: String, enabled: Bool)] {
        var lastError: Error?
        for attempt in 0..<12 {
            do {
                let state = parse(try runADB(["shell", "cmd", "overlay", "list", "--user", "0"]))
                if !state.isEmpty { return state }
                lastError = PlayerError("Android 尚未回報瀏海樣式。")
            } catch {
                lastError = error
                if attempt < 11 { Thread.sleep(forTimeInterval: 0.25) }
            }
        }
        throw lastError ?? PlayerError("無法讀取 Android 瀏海樣式。")
    }

    static func parse(_ output: String) -> [(package: String, enabled: Bool)] {
        output.split(whereSeparator: \.isNewline).compactMap { raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.count > 4, line.first == "[",
                  let close = line.firstIndex(of: "]") else { return nil }
            let flag = line[line.index(after: line.startIndex)..<close]
            let package = line[line.index(after: close)...].trimmingCharacters(in: .whitespaces)
            guard package.hasPrefix(prefix) else { return nil }
            return (package, flag.lowercased() == "x")
        }
    }
}

struct EmulatorConsoleClient {
    let port: Int
    let tokenFile: URL
    var timeout: TimeInterval = 3

    func send(_ command: String) throws -> String {
        guard (5554...5682).contains(port), port.isMultiple(of: 2),
              !command.isEmpty, command.utf8.count <= 80,
              command.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value < 127 }) else {
            throw PlayerError("模擬器控制指令無效。")
        }
        let token = try String(contentsOf: tokenFile, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty, token.utf8.count <= 1024,
              token.unicodeScalars.allSatisfy({ $0.value >= 33 && $0.value < 127 }) else {
            throw PlayerError("無法讀取此裝置的本機控制憑證。")
        }

        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw PlayerError("無法建立本機裝置控制連線。") }
        defer { close(fd) }
        var noSignal: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout.size(ofValue: noSignal)))
        var interval = timeval(tv_sec: Int(timeout), tv_usec: Int32((timeout.truncatingRemainder(dividingBy: 1)) * 1_000_000))
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &interval, socklen_t(MemoryLayout.size(ofValue: interval)))
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &interval, socklen_t(MemoryLayout.size(ofValue: interval)))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = UInt16(port).bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else { throw PlayerError("無法連上這台 Android 的本機控制埠。") }

        _ = try readResponse(fd)
        try write("auth \(token)\n", to: fd)
        guard Self.commandSucceeded(try readResponse(fd)) else {
            throw PlayerError("Android 模擬器拒絕本機控制憑證。")
        }
        try write(command + "\n", to: fd)
        return try readResponse(fd)
    }

    static func commandSucceeded(_ response: String) -> Bool {
        response.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .contains("OK") && !response.contains("KO:")
    }

    private func write(_ value: String, to fd: Int32) throws {
        let data = Array(value.utf8)
        var written = 0
        while written < data.count {
            let count = data.withUnsafeBytes { bytes in
                Darwin.write(fd, bytes.baseAddress!.advanced(by: written), data.count - written)
            }
            guard count > 0 else { throw PlayerError("本機裝置控制指令未能送出。") }
            written += count
        }
    }

    private func readResponse(_ fd: Int32) throws -> String {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while data.count < 16_384 {
            let count = Darwin.read(fd, &buffer, buffer.count)
            guard count > 0 else { throw PlayerError("本機裝置控制連線未回應。") }
            data.append(contentsOf: buffer.prefix(count))
            let text = String(decoding: data, as: UTF8.self)
            if text.split(whereSeparator: \.isNewline).contains(where: {
                let line = $0.trimmingCharacters(in: .whitespacesAndNewlines)
                return line == "OK" || line.hasPrefix("KO:")
            }) { return text }
        }
        throw PlayerError("本機裝置控制回應過長。")
    }
}

final class GuestAudioSilencer {
    struct MusicState: Equatable {
        let muted: Bool
        let volume: Int?
        var isSilent: Bool { muted || volume == 0 }
    }

    private enum RestorePlan {
        case noChange
        case muteKey(previousVolume: Int?)
        case stepUp(Int)
    }

    private let enabled: Bool
    private let lock = NSLock()
    private var minimizedRestore: RestorePlan?
    private var lastAudibleVolume: Int?
    private static let defaultAudibleVolume = 5
    private static let maxVolumeSteps = 16

    init(enabled: Bool) { self.enabled = enabled }

    func toggleMute(runADB: ([String]) throws -> String) throws {
        try lock.withLock {
            minimizedRestore = nil
            let before = try readMusicState(runADB)
            if !before.isSilent {
                let saved = (before.volume ?? 0) > 0 ? before.volume! : (lastAudibleVolume ?? Self.defaultAudibleVolume)
                _ = try muteMedia(previousVolume: before.volume, runADB: runADB)
                lastAudibleVolume = saved
            } else {
                let target = lastAudibleVolume ?? Self.defaultAudibleVolume
                try unmuteMedia(targetVolume: target, preferStepUp: before.volume == 0 && !before.muted,
                                hasVolume: before.volume != nil, runADB: runADB)
            }
        }
    }

    func setMinimized(_ minimized: Bool, runADB: ([String]) throws -> String) throws {
        guard enabled else { return }
        try lock.withLock {
            if minimized {
                guard minimizedRestore == nil else { return }
                let before = try readMusicState(runADB)
                if before.isSilent {
                    minimizedRestore = .noChange
                    return
                }
                let plan = try muteMedia(previousVolume: before.volume, runADB: runADB)
                if let volume = before.volume, volume > 0 { lastAudibleVolume = volume }
                minimizedRestore = plan
            } else if let plan = minimizedRestore {
                minimizedRestore = nil
                switch plan {
                case .noChange:
                    return
                case .muteKey(let previousVolume):
                    let current = try readMusicState(runADB)
                    guard current.isSilent else { return }
                    let target = previousVolume ?? lastAudibleVolume ?? Self.defaultAudibleVolume
                    try unmuteMedia(targetVolume: target, preferStepUp: false,
                                    hasVolume: current.volume != nil, runADB: runADB)
                case .stepUp(let target):
                    let current = try readMusicState(runADB)
                    guard current.isSilent else { return }
                    try unmuteMedia(targetVolume: target, preferStepUp: true,
                                    hasVolume: current.volume != nil, runADB: runADB)
                }
            }
        }
    }

    func relinquishAutomaticRestore() { lock.withLock { minimizedRestore = nil } }

    func reset() {
        lock.withLock {
            minimizedRestore = nil
            lastAudibleVolume = nil
        }
    }

    static func parseMusicMuted(_ output: String) -> Bool? {
        let expression = try! NSRegularExpression(
            pattern: #"(?m)^- STREAM_MUSIC:[ \t]*\r?\n(?:[ \t]+[^\r\n]*\r?\n)*?[ \t]+Muted:[ \t]*(true|false)[ \t]*\r?$"#,
            options: [.caseInsensitive])
        let range = NSRange(output.startIndex..., in: output)
        guard let match = expression.firstMatch(in: output, range: range),
              let valueRange = Range(match.range(at: 1), in: output) else { return nil }
        return output[valueRange].lowercased() == "true"
    }

    static func parseMusicVolume(_ output: String) -> Int? {
        let expression = try! NSRegularExpression(
            pattern: #"(?m)^- STREAM_MUSIC:[ \t]*\r?\n(?:[ \t]+[^\r\n]*\r?\n)*?[ \t]+streamVolume:[ \t]*([0-9]+)[ \t]*\r?$"#,
            options: [.caseInsensitive])
        let range = NSRange(output.startIndex..., in: output)
        guard let match = expression.firstMatch(in: output, range: range),
              let valueRange = Range(match.range(at: 1), in: output) else { return nil }
        return Int(output[valueRange])
    }

    private func readMusicState(_ runADB: ([String]) throws -> String) throws -> MusicState {
        let output = try runADB(["shell", "dumpsys audio | sed -n '/^- STREAM_MUSIC:$/,/^- /p'"])
        guard let muted = Self.parseMusicMuted(output) else {
            throw PlayerError("無法讀取 Android 媒體靜音狀態。")
        }
        return MusicState(muted: muted, volume: Self.parseMusicVolume(output))
    }

    private func waitForSilent(_ expected: Bool, attempts: Int = 10,
                               _ runADB: ([String]) throws -> String) throws -> MusicState? {
        for attempt in 0..<attempts {
            let state = try readMusicState(runADB)
            if state.isSilent == expected { return state }
            if attempt + 1 < attempts { Thread.sleep(forTimeInterval: 0.1) }
        }
        return nil
    }

    private func muteMedia(previousVolume: Int?, runADB: ([String]) throws -> String) throws -> RestorePlan {
        do {
            _ = try runADB(Self.muteKeyCommand)
            // Fast path: KEYCODE_VOLUME_MUTE succeeds on standard apps; Unity/native games may swallow it.
            let pollAttempts = previousVolume != nil ? 3 : 10
            if try waitForSilent(true, attempts: pollAttempts, runADB) != nil {
                return .muteKey(previousVolume: previousVolume)
            }
        } catch {
            if (try? readMusicState(runADB).isSilent) == true { _ = try? runADB(Self.muteKeyCommand) }
            throw error
        }

        // Foreground game swallowed KEYCODE_VOLUME_MUTE; step down via KEYCODE_VOLUME_DOWN,
        // which PhoneWindowManager always routes to MediaSessionService / AudioService.
        guard let initial = previousVolume, initial > 0 else {
            throw PlayerError("Android 音量未能靜音。")
        }
        var stepped = 0
        do {
            while stepped < Self.maxVolumeSteps {
                _ = try runADB(Self.volumeDownCommand)
                stepped += 1
                let state = try readMusicState(runADB)
                if state.isSilent { return .stepUp(initial) }
            }
            throw PlayerError("Android 音量未能靜音。")
        } catch {
            if stepped > 0, let current = try? readMusicState(runADB).volume, current < initial {
                let delta = min(Self.maxVolumeSteps, initial - current)
                for _ in 0..<delta { _ = try? runADB(Self.volumeUpCommand) }
            }
            throw error
        }
    }

    private func unmuteMedia(targetVolume: Int, preferStepUp: Bool, hasVolume: Bool,
                             runADB: ([String]) throws -> String) throws {
        let clampedTarget = max(1, min(Self.maxVolumeSteps, targetVolume))
        if !preferStepUp {
            _ = try runADB(Self.muteKeyCommand)
            if try waitForSilent(false, attempts: hasVolume ? 3 : 10, runADB) != nil { return }
        }
        var steps = 0
        while steps < Self.maxVolumeSteps {
            _ = try runADB(Self.volumeUpCommand)
            steps += 1
            let state = try readMusicState(runADB)
            if !state.isSilent {
                if let volume = state.volume {
                    if volume >= clampedTarget { return }
                } else {
                    return
                }
            }
        }
        guard try !readMusicState(runADB).isSilent else {
            throw PlayerError("Android 靜音狀態未能恢復。")
        }
    }

    private static let muteKeyCommand = ["shell", "input", "keyevent", "KEYCODE_VOLUME_MUTE"]
    private static let volumeDownCommand = ["shell", "input", "keyevent", "KEYCODE_VOLUME_DOWN"]
    private static let volumeUpCommand = ["shell", "input", "keyevent", "KEYCODE_VOLUME_UP"]
}
