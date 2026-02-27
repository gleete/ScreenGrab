import Carbon.HIToolbox

// MARK: - HotkeyManager
//
// Registers ⌃⌥⌘R as a global hotkey using Carbon's RegisterEventHotKey.
// This API fires regardless of which app is frontmost and requires no
// Input Monitoring or Accessibility permission — unlike NSEvent global monitors,
// which silently stop working on macOS 10.15+ without Input Monitoring access.

final class HotkeyManager {
    static let shared = HotkeyManager()

    /// Called on the main thread when ⌃⌥⌘R fires.
    var onToggleRecording: (() -> Void)?

    private var hotKeyRef: EventHotKeyRef?
    private var eventHandler: EventHandlerRef?

    private init() {}

    // MARK: Lifecycle

    func start() {
        guard hotKeyRef == nil else { return }

        // Install a Carbon keyboard event handler. The closure has no captures
        // (self is passed via userData) so Swift can treat it as a C function pointer.
        var spec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind:  UInt32(kEventHotKeyPressed)
        )

        InstallEventHandler(
            GetApplicationEventTarget(),
            { (_, event, userData) -> OSStatus in
                var hkID = EventHotKeyID()
                GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hkID
                )
                // Signature "SCRG" (0x53435247), id 1
                guard hkID.signature == 0x5343_5247, hkID.id == 1 else {
                    return OSStatus(eventNotHandledErr)
                }
                if let ptr = userData {
                    let mgr = Unmanaged<HotkeyManager>.fromOpaque(ptr).takeUnretainedValue()
                    DispatchQueue.main.async { mgr.onToggleRecording?() }
                }
                return noErr
            },
            1, &spec,
            Unmanaged.passUnretained(self).toOpaque(),
            &eventHandler
        )

        // Register ⌃⌥⌘R: kVK_ANSI_R (15), cmdKey | optionKey | controlKey
        let hkID = EventHotKeyID(signature: 0x5343_5247, id: 1)
        RegisterEventHotKey(
            UInt32(kVK_ANSI_R),
            UInt32(cmdKey | optionKey | controlKey),
            hkID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
    }

    func stop() {
        if let ref = hotKeyRef { UnregisterEventHotKey(ref); hotKeyRef = nil }
        if let h = eventHandler { RemoveEventHandler(h); eventHandler = nil }
    }
}
