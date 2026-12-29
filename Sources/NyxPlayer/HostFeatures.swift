import AppKit
import Carbon.HIToolbox

/// Register only this shortcut. No key logging or Accessibility permission is needed.
final class BossKey {
    private static let signature: OSType = 0x4E595850 // NYXP
    private var key: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let toggle: () -> Void

    init(toggle: @escaping () -> Void) throws {
        self.toggle = toggle
        let target = GetApplicationEventTarget()
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(target, { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                    EventParamType(typeEventHotKeyID), nil, MemoryLayout.size(ofValue: id),
                                    nil, &id) == noErr, id.signature == BossKey.signature, id.id == 1 else {
                return OSStatus(eventNotHandledErr)
            }
            Unmanaged<BossKey>.fromOpaque(context).takeUnretainedValue().toggle()
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard status == noErr else { throw PlayerError("無法安裝 Nyx Player 快捷鍵。") }
        let id = EventHotKeyID(signature: Self.signature, id: 1)
        guard RegisterEventHotKey(UInt32(kVK_ANSI_P), UInt32(controlKey | optionKey),
                                  id, target, 0, &key) == noErr else {
            throw PlayerError("無法註冊 ⌃⌥P。請先檢查其他 App 是否使用這個快捷鍵。")
        }
    }

    deinit {
        if let key { UnregisterEventHotKey(key) }
        if let handler { RemoveEventHandler(handler) }
    }
}

final class VMActivity {
    private var activity: NSObjectProtocol?

    func setEnabled(_ enabled: Bool) {
        let process = ProcessInfo.processInfo
        if enabled, activity == nil {
            activity = process.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                             reason: "Nyx Player Android 裝置正在運行")
        } else if !enabled, let activity {
            process.endActivity(activity)
            self.activity = nil
        }
    }

    deinit { setEnabled(false) }
}
