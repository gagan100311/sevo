import Carbon.HIToolbox

/// Global shortcut (default Option+Space) via the Carbon hot key API, which needs
/// no Accessibility permission and works in the App Store sandbox. It reports both the press and
/// the release, which push-to-talk needs (M14): a tap opens the panel, a hold talks.
final class HotKey {
    static let shared = HotKey()

    private var ref: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    fileprivate var onPress: (() -> Void)?
    fileprivate var onRelease: (() -> Void)?

    func register(keyCode: UInt32 = UInt32(kVK_Space), modifiers: UInt32 = UInt32(optionKey),
                  onPress: @escaping () -> Void, onRelease: @escaping () -> Void = {}) {
        unregister()
        self.onPress = onPress
        self.onRelease = onRelease
        var specs = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            let released = event.map { GetEventKind($0) == UInt32(kEventHotKeyReleased) } ?? false
            DispatchQueue.main.async {
                if released { HotKey.shared.onRelease?() } else { HotKey.shared.onPress?() }
            }
            return noErr
        }, specs.count, &specs, nil, &handlerRef)
        let id = EventHotKeyID(signature: OSType(0x4F50_484B), id: 1) // "OPHK"
        let status = RegisterEventHotKey(keyCode, modifiers, id, GetApplicationEventTarget(), 0, &ref)
        if status != noErr {
            print("Sevo: could not register the global shortcut (status \(status)); another app may be using it")
        }
    }

    func unregister() {
        if let ref { UnregisterEventHotKey(ref) }
        if let handlerRef { RemoveEventHandler(handlerRef) }
        ref = nil
        handlerRef = nil
    }
}
