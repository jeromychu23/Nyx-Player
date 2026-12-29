import Combine
import Foundation
import GameController

/// Gestures use the guest's oriented pixel coordinates. The bridge rotates both points together.
struct PinchGesture {
    enum Source: Equatable {
        case trackpad
        case optionDrag(origin: CGPoint)
    }

    let source: Source
    private let center: CGPoint
    private let initialRadius: CGFloat
    private let maxRadius: CGFloat
    private var scale: CGFloat = 1
    private var radius: CGFloat

    init?(source: Source, anchor: (x: Int, y: Int), guest: CGSize) {
        guard guest.width >= 16, guest.height >= 16 else { return nil }
        self.source = source
        initialRadius = (min(guest.width, guest.height) * 0.12).rounded()
        radius = initialRadius
        // Keep a fixed midpoint, even when the mouse is near a screen edge.
        let inset = 2 * initialRadius
        let x = min(guest.width - 1 - inset, max(inset, CGFloat(anchor.x)))
        center = CGPoint(x: x, y: min(guest.height - 1, max(0, CGFloat(anchor.y))))
        maxRadius = min(x, guest.width - 1 - x)
    }

    mutating func magnify(by delta: CGFloat) -> [TouchCommand] {
        guard source == .trackpad else { return [] }
        return resize(to: scale + delta)
    }

    mutating func drag(to point: CGPoint) -> [TouchCommand] {
        guard case let .optionDrag(origin) = source else { return [] }
        // AppKit window coordinates increase upwards. Drag right or up to zoom in.
        return resize(to: 1 + ((point.x - origin.x) + (point.y - origin.y)) / 160)
    }

    private mutating func resize(to value: CGFloat) -> [TouchCommand] {
        guard value.isFinite else { return [] }
        scale = max(1 / initialRadius, min(maxRadius / initialRadius, value))
        let next = (initialRadius * scale).rounded()
        guard next != radius else { return [] }
        radius = next
        return contacts(down: true)
    }

    func contacts(down: Bool) -> [TouchCommand] {
        [TouchCommand(id: 0, x: Int(center.x - radius), y: Int(center.y), down: down),
         TouchCommand(id: 1, x: Int(center.x + radius), y: Int(center.y), down: down)]
    }
}

struct GamepadState {
    var horizontal: Float = 0
    var vertical: Float = 0
    var buttons: [Bool] = []

    static func read(_ pad: GCExtendedGamepad) -> GamepadState {
        let dpad = pad.dpad
        let direction = dpad.xAxis.value != 0 || dpad.yAxis.value != 0 ? dpad : pad.leftThumbstick
        let buttons = [pad.buttonA, pad.buttonB, pad.buttonX, pad.buttonY, pad.leftShoulder,
                       pad.rightShoulder, pad.leftTrigger, pad.rightTrigger]
        return GamepadState(horizontal: direction.xAxis.value, vertical: direction.yAxis.value,
                            buttons: buttons.map(\.isPressed))
    }

    func mappedKeys(in config: KeymapConfig) -> Set<UInt16> {
        guard config.enabled else { return [] }
        var keys = Set<UInt16>()
        if let stick = config.joystick {
            // Digital directions share the user's WASD mapping and ignore stick drift.
            if horizontal < -0.4 { keys.insert(stick.leftKey) }
            if horizontal > 0.4 { keys.insert(stick.rightKey) }
            if vertical < -0.4 { keys.insert(stick.downKey) }
            if vertical > 0.4 { keys.insert(stick.upKey) }
        }
        for (button, pressed) in zip(config.buttons, buttons) where pressed {
            keys.insert(button.keyCode)
        }
        return keys
    }
}

/// A controller has one valueChangedHandler, shared by all mapped windows.
final class GamepadMonitor {
    static let shared = GamepadMonitor(controllers: GCController.controllers)
    private let controllers: () -> [GCController]
    private let states = PassthroughSubject<GamepadState, Never>()
    private var observers = [NSObjectProtocol]()
    private var selected: GCController?

    func observe(_ receive: @escaping (GamepadState) -> Void) -> AnyCancellable {
        states.sink(receiveValue: receive)
    }

    init(controllers: @escaping () -> [GCController]) {
        self.controllers = controllers
        for name in [Notification.Name.GCControllerDidConnect, .GCControllerDidDisconnect] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) {
                [weak self] event in
                self?.refresh(excluding: event.name == .GCControllerDidDisconnect ? event.object as? GCController : nil)
            })
        }
        refresh()
    }

    deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        selected?.extendedGamepad?.valueChangedHandler = nil
    }

    private func refresh(excluding disconnected: GCController? = nil) {
        if let selected, selected !== disconnected { return }
        if let selected {
            selected.extendedGamepad?.valueChangedHandler = nil
            states.send(GamepadState())
        }
        selected = controllers().first { $0 !== disconnected && $0.extendedGamepad != nil }
        // GameController delivers changes on the main queue by default.
        selected?.extendedGamepad?.valueChangedHandler = { [weak self] pad, _ in
            guard let self, self.selected?.extendedGamepad === pad else { return }
            self.states.send(.read(pad))
        }
    }
}
