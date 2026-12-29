import CoreGraphics
import Foundation

/// Maps macOS ANSI hardware keyCodes to EmulatorController W3C key strings & short UI labels.
enum PhysicalKeyMap {
    struct Entry: Equatable {
        let w3cKey: String
        let label: String
    }

    static let entries: [UInt16: Entry] = [
        // Letters (US ANSI physical positions)
        0: Entry(w3cKey: "a", label: "A"),
        1: Entry(w3cKey: "s", label: "S"),
        2: Entry(w3cKey: "d", label: "D"),
        3: Entry(w3cKey: "f", label: "F"),
        4: Entry(w3cKey: "h", label: "H"),
        5: Entry(w3cKey: "g", label: "G"),
        6: Entry(w3cKey: "z", label: "Z"),
        7: Entry(w3cKey: "x", label: "X"),
        8: Entry(w3cKey: "c", label: "C"),
        9: Entry(w3cKey: "v", label: "V"),
        11: Entry(w3cKey: "b", label: "B"),
        12: Entry(w3cKey: "q", label: "Q"),
        13: Entry(w3cKey: "w", label: "W"),
        14: Entry(w3cKey: "e", label: "E"),
        15: Entry(w3cKey: "r", label: "R"),
        16: Entry(w3cKey: "y", label: "Y"),
        17: Entry(w3cKey: "t", label: "T"),
        31: Entry(w3cKey: "o", label: "O"),
        32: Entry(w3cKey: "u", label: "U"),
        34: Entry(w3cKey: "i", label: "I"),
        35: Entry(w3cKey: "p", label: "P"),
        37: Entry(w3cKey: "l", label: "L"),
        38: Entry(w3cKey: "j", label: "J"),
        40: Entry(w3cKey: "k", label: "K"),
        45: Entry(w3cKey: "n", label: "N"),
        46: Entry(w3cKey: "m", label: "M"),

        // Number row
        18: Entry(w3cKey: "1", label: "1"),
        19: Entry(w3cKey: "2", label: "2"),
        20: Entry(w3cKey: "3", label: "3"),
        21: Entry(w3cKey: "4", label: "4"),
        23: Entry(w3cKey: "5", label: "5"),
        22: Entry(w3cKey: "6", label: "6"),
        26: Entry(w3cKey: "7", label: "7"),
        28: Entry(w3cKey: "8", label: "8"),
        25: Entry(w3cKey: "9", label: "9"),
        29: Entry(w3cKey: "0", label: "0"),

        // Punctuation
        27: Entry(w3cKey: "-", label: "-"),
        24: Entry(w3cKey: "=", label: "="),
        33: Entry(w3cKey: "[", label: "["),
        30: Entry(w3cKey: "]", label: "]"),
        42: Entry(w3cKey: "\\", label: "\\"),
        41: Entry(w3cKey: ";", label: ";"),
        39: Entry(w3cKey: "'", label: "'"),
        43: Entry(w3cKey: ",", label: ","),
        47: Entry(w3cKey: ".", label: "."),
        44: Entry(w3cKey: "/", label: "/"),
        50: Entry(w3cKey: "`", label: "`"),

        // Editing & Navigation
        36: Entry(w3cKey: "Enter", label: "Enter"),
        48: Entry(w3cKey: "Tab", label: "Tab"),
        49: Entry(w3cKey: " ", label: "Space"),
        51: Entry(w3cKey: "Backspace", label: "⌫"),
        76: Entry(w3cKey: "Enter", label: "Enter"),
        115: Entry(w3cKey: "Home", label: "Home"),
        116: Entry(w3cKey: "PageUp", label: "PgUp"),
        117: Entry(w3cKey: "Delete", label: "Del"),
        119: Entry(w3cKey: "End", label: "End"),
        121: Entry(w3cKey: "PageDown", label: "PgDn"),
        123: Entry(w3cKey: "ArrowLeft", label: "←"),
        124: Entry(w3cKey: "ArrowRight", label: "→"),
        125: Entry(w3cKey: "ArrowDown", label: "↓"),
        126: Entry(w3cKey: "ArrowUp", label: "↑"),

        // Numpad digits
        82: Entry(w3cKey: "0", label: "Num0"),
        83: Entry(w3cKey: "1", label: "Num1"),
        84: Entry(w3cKey: "2", label: "Num2"),
        85: Entry(w3cKey: "3", label: "Num3"),
        86: Entry(w3cKey: "4", label: "Num4"),
        87: Entry(w3cKey: "5", label: "Num5"),
        88: Entry(w3cKey: "6", label: "Num6"),
        89: Entry(w3cKey: "7", label: "Num7"),
        91: Entry(w3cKey: "8", label: "Num8"),
        92: Entry(w3cKey: "9", label: "Num9"),

        // Function keys
        122: Entry(w3cKey: "F1", label: "F1"),
        120: Entry(w3cKey: "F2", label: "F2"),
        99: Entry(w3cKey: "F3", label: "F3"),
        118: Entry(w3cKey: "F4", label: "F4"),
        96: Entry(w3cKey: "F5", label: "F5"),
        97: Entry(w3cKey: "F6", label: "F6"),
        98: Entry(w3cKey: "F7", label: "F7"),
        100: Entry(w3cKey: "F8", label: "F8"),
        101: Entry(w3cKey: "F9", label: "F9"),
        109: Entry(w3cKey: "F10", label: "F10"),
        103: Entry(w3cKey: "F11", label: "F11"),
        111: Entry(w3cKey: "F12", label: "F12")
    ]

    static func entry(for keyCode: UInt16) -> Entry? { entries[keyCode] }
}

enum StickDirection: String, CaseIterable {
    case up = "上", left = "左", right = "右", down = "下"

    var key: WritableKeyPath<VirtualJoystickConfig, UInt16> {
        switch self {
        case .up: return \.upKey
        case .down: return \.downKey
        case .left: return \.leftKey
        case .right: return \.rightKey
        }
    }
}

enum KeymapTarget: Equatable {
    case direction(StickDirection)
    case button(UUID)
}

struct VirtualJoystickConfig: Codable, Equatable {
    static let radiusRange = 0.05...0.25
    var centerX: Double = 0.16
    var centerY: Double = 0.74
    var radius: Double = 0.10
    var upKey: UInt16 = 13     // W
    var downKey: UInt16 = 1    // S
    var leftKey: UInt16 = 0    // A
    var rightKey: UInt16 = 2   // D

    func containsKey(_ keyCode: UInt16) -> Bool {
        keyCode == upKey || keyCode == downKey || keyCode == leftKey || keyCode == rightKey
    }
}

struct KeymapButtonConfig: Codable, Equatable, Identifiable {
    var id: UUID = UUID()
    var keyCode: UInt16
    var label: String
    var x: Double
    var y: Double
}

struct KeymapConfig: Codable, Equatable {
    var version: Int = 1
    var enabled: Bool = false
    var showHints: Bool = true
    var joystick: VirtualJoystickConfig? = VirtualJoystickConfig()
    var buttons: [KeymapButtonConfig] = Self.defaultButtons

    static let defaultButtons: [KeymapButtonConfig] = [
        KeymapButtonConfig(keyCode: 49, label: "Space", x: 0.86, y: 0.78),
        KeymapButtonConfig(keyCode: 38, label: "J", x: 0.76, y: 0.80),
        KeymapButtonConfig(keyCode: 40, label: "K", x: 0.82, y: 0.65),
        KeymapButtonConfig(keyCode: 37, label: "L", x: 0.90, y: 0.60),
        KeymapButtonConfig(keyCode: 14, label: "E", x: 0.72, y: 0.66),
        KeymapButtonConfig(keyCode: 46, label: "M", x: 0.93, y: 0.14)
    ]

    static let defaultConfig = KeymapConfig()

    private func owner(of code: UInt16, excluding target: KeymapTarget? = nil) -> String? {
        if let joystick {
            for direction in StickDirection.allCases where target != .direction(direction) {
                if joystick[keyPath: direction.key] == code { return "搖桿「\(direction.rawValue)」" }
            }
        }
        return buttons.contains { $0.keyCode == code && target != .button($0.id) } ? "技能鍵" : nil
    }

    private func check(_ code: UInt16, for target: KeymapTarget) throws -> String {
        guard let label = PhysicalKeyMap.entry(for: code)?.label else {
            throw PlayerError("不支援此按鍵，請改用單一字母、數字、方向鍵或功能鍵。")
        }
        if let owner = owner(of: code, excluding: target) {
            throw PlayerError("「\(label)」已用於\(owner)，請先改綁或刪除原按鍵。")
        }
        return label
    }

    mutating func rebind(_ target: KeymapTarget, to code: UInt16) throws {
        let label = try check(code, for: target)
        switch target {
        case .direction(let direction):
            joystick?[keyPath: direction.key] = code
        case .button(let id):
            guard let i = buttons.firstIndex(where: { $0.id == id }) else { return }
            buttons[i].keyCode = code
            buttons[i].label = label
        }
    }

    mutating func addButton() throws -> UUID {
        let preferred: [UInt16] = [15, 3, 12, 17, 5, 18, 19, 20, 21, 23]
        guard let code = (preferred + PhysicalKeyMap.entries.keys.sorted()).first(where: { owner(of: $0) == nil }),
              let entry = PhysicalKeyMap.entry(for: code) else { throw PlayerError("沒有可用的按鍵。") }
        var button = KeymapButtonConfig(keyCode: code, label: entry.label, x: 0.5, y: 0.5)
        for i in 0..<25 {
            let x = 0.5 + Double((i + 2) % 5 - 2) * 0.1
            let y = 0.5 + Double((i / 5 + 2) % 5 - 2) * 0.12
            if !buttons.contains(where: { abs($0.x - x) < 0.08 && abs($0.y - y) < 0.10 }) {
                button.x = x
                button.y = y
                break
            }
        }
        buttons.append(button)
        return button.id
    }

    func validate() throws {
        guard version == 1, Set(buttons.map(\.id)).count == buttons.count else {
            throw PlayerError("不支援的鍵位版本或重複的按鍵識別碼。")
        }
        if let joystick {
            guard (0...1).contains(joystick.centerX), (0...1).contains(joystick.centerY),
                  VirtualJoystickConfig.radiusRange.contains(joystick.radius) else {
                throw PlayerError("搖桿的位置或半徑超出範圍。")
            }
            for direction in StickDirection.allCases {
                _ = try check(joystick[keyPath: direction.key], for: .direction(direction))
            }
        }
        for button in buttons {
            guard (0...1).contains(button.x), (0...1).contains(button.y) else {
                throw PlayerError("按鍵位置超出畫面。")
            }
            _ = try check(button.keyCode, for: .button(button.id))
        }
    }
}

struct KeymapEditor {
    private(set) var saved: KeymapConfig
    var draft: KeymapConfig?
    var selection: KeymapTarget?
    private var disabledStick: VirtualJoystickConfig?

    init(_ config: KeymapConfig = .defaultConfig) { saved = config }

    mutating func begin() {
        guard draft == nil else { return }
        draft = saved
        draft?.enabled = true
    }

    mutating func cancel() {
        draft = nil
        selection = nil
        disabledStick = nil
    }

    mutating func setJoystickEnabled(_ enabled: Bool) throws {
        guard var next = draft, enabled != (next.joystick != nil) else { return }
        if enabled {
            next.joystick = disabledStick ?? VirtualJoystickConfig()
            try next.validate()
        } else {
            disabledStick = next.joystick
            next.joystick = nil
        }
        draft = next
        selection = nil
    }

    mutating func reset() {
        guard draft != nil else { return }
        disabledStick = nil
        draft = .defaultConfig
        draft?.enabled = true
        selection = nil
    }

    mutating func commit(to files: PlayerFiles) throws {
        guard let draft else { return }
        try files.saveKeymap(draft)
        saved = draft
        cancel()
    }

    mutating func toggle(_ setting: WritableKeyPath<KeymapConfig, Bool>, in files: PlayerFiles) throws {
        guard draft == nil else { throw PlayerError("請先完成或取消鍵位編輯。") }
        var next = saved
        next[keyPath: setting].toggle()
        try files.saveKeymap(next)
        saved = next
    }
}

struct TouchCommand: Equatable {
    let id: Int
    let x: Int
    let y: Int
    let down: Bool

    var payload: [String: Any] {
        ["type": "touch", "id": id, "x": x, "y": y, "down": down]
    }
}

/// Mouse and joystick use IDs 0 and 1. Pinching borrows both, leaving skills on IDs 2...9.
final class KeymapTouchEngine {
    private static let joystickTouchID = 1
    private static let buttonSlots = 2...9

    var config: KeymapConfig
    private var keyboardKeys = Set<UInt16>()
    private var gamepadKeys = Set<UInt16>()
    private var suppressedGamepadKeys = Set<UInt16>()
    private var pinching = false
    private var joystickActive = false
    private var lastJoystickPoint: (x: Int, y: Int)?
    private var activeButtons = [UInt16: (slot: Int, x: Int, y: Int)]()

    init(config: KeymapConfig = .defaultConfig) {
        self.config = config
    }

    func handleKeyDown(_ keyCode: UInt16, isRepeat: Bool, guestSize: CGSize) -> [TouchCommand]? {
        guard config.enabled, guestSize.width > 0, guestSize.height > 0 else { return nil }
        guard config.joystick?.containsKey(keyCode) == true ||
              config.buttons.contains(where: { $0.keyCode == keyCode }) else { return nil }
        guard !isRepeat, keyboardKeys.insert(keyCode).inserted, !gamepadKeys.contains(keyCode) else { return [] }
        return press(keyCode, guestSize: guestSize)
    }

    func handleKeyUp(_ keyCode: UInt16, guestSize: CGSize) -> [TouchCommand]? {
        guard keyboardKeys.remove(keyCode) != nil else { return nil }
        return gamepadKeys.contains(keyCode) ? [] : lift(keyCode, guestSize: guestSize)
    }

    func updateGamepad(_ state: GamepadState, focused: Bool, guestSize: CGSize) -> [TouchCommand] {
        let keys = state.mappedKeys(in: config)
        if focused { suppressedGamepadKeys.formIntersection(keys) }
        else { suppressedGamepadKeys = keys }
        let next = keys.subtracting(suppressedGamepadKeys)
        guard next != gamepadKeys else { return [] }
        let previous = gamepadKeys
        gamepadKeys = next
        var commands = [TouchCommand]()
        for key in previous.subtracting(next).subtracting(keyboardKeys).sorted() {
            commands += lift(key, guestSize: guestSize)
        }
        for key in next.subtracting(previous).subtracting(keyboardKeys).sorted() {
            commands += press(key, guestSize: guestSize)
        }
        return commands
    }

    func setPinching(_ active: Bool, guestSize: CGSize) -> [TouchCommand] {
        guard pinching != active else { return [] }
        pinching = active
        guard let stick = config.joystick else { return [] }
        return updateJoystick(stick, guestSize: guestSize)
    }

    private func press(_ keyCode: UInt16, guestSize: CGSize) -> [TouchCommand] {
        if let stick = config.joystick, stick.containsKey(keyCode) {
            return updateJoystick(stick, guestSize: guestSize)
        }

        if let button = config.buttons.first(where: { $0.keyCode == keyCode }) {
            guard let slot = nextFreeSlot() else { return [] }
            let pt = guestPoint(nx: button.x, ny: button.y, guestSize: guestSize)
            activeButtons[keyCode] = (slot, pt.x, pt.y)
            return [TouchCommand(id: slot, x: pt.x, y: pt.y, down: true)]
        }

        return []
    }

    private func lift(_ keyCode: UInt16, guestSize: CGSize) -> [TouchCommand] {
        if let stick = config.joystick, stick.containsKey(keyCode) {
            return updateJoystick(stick, guestSize: guestSize)
        }

        if let active = activeButtons.removeValue(forKey: keyCode) {
            return [TouchCommand(id: active.slot, x: active.x, y: active.y, down: false)]
        }

        return []
    }

    func releaseAll() -> [TouchCommand] {
        var commands = [TouchCommand]()
        if joystickActive, let last = lastJoystickPoint {
            commands.append(TouchCommand(id: Self.joystickTouchID, x: last.x, y: last.y, down: false))
        }
        keyboardKeys.removeAll()
        suppressedGamepadKeys.formUnion(gamepadKeys)
        gamepadKeys.removeAll()
        pinching = false
        joystickActive = false
        lastJoystickPoint = nil

        for (_, active) in activeButtons.sorted(by: { $0.value.slot < $1.value.slot }) {
            commands.append(TouchCommand(id: active.slot, x: active.x, y: active.y, down: false))
        }
        activeButtons.removeAll()
        return commands
    }

    private func updateJoystick(_ stick: VirtualJoystickConfig, guestSize: CGSize) -> [TouchCommand] {
        let heldJoystickKeys = pinching ? [] : keyboardKeys.union(gamepadKeys)
        var dx = 0.0
        var dy = 0.0
        if heldJoystickKeys.contains(stick.leftKey) { dx -= 1 }
        if heldJoystickKeys.contains(stick.rightKey) { dx += 1 }
        if heldJoystickKeys.contains(stick.upKey) { dy -= 1 }
        if heldJoystickKeys.contains(stick.downKey) { dy += 1 }

        if dx == 0 && dy == 0 {
            guard joystickActive, let last = lastJoystickPoint else { return [] }
            joystickActive = false
            lastJoystickPoint = nil
            return [TouchCommand(id: Self.joystickTouchID, x: last.x, y: last.y, down: false)]
        }

        let length = hypot(dx, dy)
        let ux = dx / length
        let uy = dy / length
        // Keep joystick movement circular in pixel space rather than stretched by aspect ratio.
        let radiusPx = stick.radius * Double(min(guestSize.width, guestSize.height))
        let center = guestPoint(nx: stick.centerX, ny: stick.centerY, guestSize: guestSize)
        let targetX = clampInt(Double(center.x) + ux * radiusPx, maxVal: Int(guestSize.width) - 1)
        let targetY = clampInt(Double(center.y) + uy * radiusPx, maxVal: Int(guestSize.height) - 1)
        if let lastJoystickPoint, lastJoystickPoint == (targetX, targetY) { return [] }

        var out = [TouchCommand]()
        if !joystickActive {
            // Touch down at center first so virtual joysticks detect drag origin cleanly.
            out.append(TouchCommand(id: Self.joystickTouchID, x: center.x, y: center.y, down: true))
            joystickActive = true
        }
        out.append(TouchCommand(id: Self.joystickTouchID, x: targetX, y: targetY, down: true))
        lastJoystickPoint = (targetX, targetY)
        return out
    }

    private func nextFreeSlot() -> Int? {
        let used = Set(activeButtons.values.map(\.slot))
        return Self.buttonSlots.first { !used.contains($0) }
    }

    private func guestPoint(nx: Double, ny: Double, guestSize: CGSize) -> (x: Int, y: Int) {
        let x = clampInt(nx * Double(guestSize.width), maxVal: Int(guestSize.width) - 1)
        let y = clampInt(ny * Double(guestSize.height), maxVal: Int(guestSize.height) - 1)
        return (x, y)
    }

    private func clampInt(_ value: Double, maxVal: Int) -> Int {
        max(0, min(maxVal, Int(value.rounded())))
    }
}

extension PlayerFiles {
    var keymapURL: URL { root.appendingPathComponent("keymap.json") }

    func loadKeymap() -> KeymapConfig {
        guard (try? rejectSymlink(keymapURL)) != nil,
              let data = try? Data(contentsOf: keymapURL),
              let config = try? JSONDecoder().decode(KeymapConfig.self, from: data),
              config.version == 1 else {
            return .defaultConfig
        }
        guard (try? config.validate()) != nil else { return .defaultConfig }
        return config
    }

    func saveKeymap(_ config: KeymapConfig) throws {
        try config.validate()
        try prepare()
        try rejectSymlink(keymapURL)
        if FileManager.default.fileExists(atPath: keymapURL.path) {
            let existing = try JSONDecoder().decode(KeymapConfig.self, from: Data(contentsOf: keymapURL))
            guard existing.version == 1 else { throw PlayerError("已有較新版本的鍵位設定，未覆寫原檔。") }
        }
        // Set permissions before replacing the last working configuration.
        let pending = root.appendingPathComponent(".keymap-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: pending) }
        try Self.privateWrite(JSONEncoder().encode(config), to: pending)
        guard rename(pending.path, keymapURL.path) == 0 else {
            throw PlayerError("鍵位儲存失敗，已保留原設定，請重試。")
        }
    }
}
