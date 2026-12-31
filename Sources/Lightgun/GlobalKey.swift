import Carbon.HIToolbox
import Foundation

/// The shortcut that turns every gun off or on, whatever app is in front. This older way of asking for one needs no permission.
@MainActor final class GlobalKey {
    static let title = "⌃⌥⌘G"
    private static var action: (() -> Void)?
    private var key: EventHotKeyRef?, handler: EventHandlerRef?
    private(set) var works = false

    init(_ action: @escaping @MainActor () -> Void) {
        Self.action = action
        var kind = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in MainActor.assumeIsolated { GlobalKey.action?() }; return noErr }, 1, &kind, nil, &handler)
        let status = RegisterEventHotKey(UInt32(kVK_ANSI_G), UInt32(controlKey | optionKey | cmdKey), EventHotKeyID(signature: 0x4C47_554E, id: 1), GetApplicationEventTarget(), 0, &key)
        works = status == noErr
        if !works { appLog.error("The shortcut for turning guns off isn’t available: \(status)") }
    }
}
