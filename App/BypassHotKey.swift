import Carbon.HIToolbox
import os

/// The global bypass shortcut (REQ-14). The Carbon hot key API gives the key while a different application has the keyboard focus, and it needs no Accessibility or Input Monitoring permission.
@MainActor
final class BypassHotKey {
    /// Design value. The user cannot change it yet.
    static let name = "Control-Option-Command-B"

    /// The signature is "EYLV".
    nonisolated static let identifier = EventHotKeyID(signature: 0x4559_4C56, id: 1)

    private let action: @MainActor () -> Void
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let log = Logger(subsystem: "dev.po4yka.eyelevel", category: "bypass")

    init(action: @escaping @MainActor () -> Void) {
        self.action = action
    }

    /// Returns the status of the system for the registration in this process. A conflict with a different application is not tested.
    /// The object must stay alive after this call: the handler has a pointer to it.
    func register() -> OSStatus {
        guard hotKey == nil else { return noErr }
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        // One handler, also when an earlier registration failed after this step.
        let installed =
            handler != nil
            ? noErr
            : InstallEventHandler(
                GetApplicationEventTarget(),
                { _, event, context in
                    // Only the hot key of this class. A different hot key of the application goes to its own handler.
                    var pressed = EventHotKeyID()
                    let status = GetEventParameter(
                        event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                        MemoryLayout<EventHotKeyID>.size, nil, &pressed)
                    guard let context, status == noErr, pressed.signature == BypassHotKey.identifier.signature,
                        pressed.id == BypassHotKey.identifier.id
                    else { return OSStatus(eventNotHandledErr) }
                    nonisolated(unsafe) let pointer = context
                    // The system sends Carbon events on the main thread.
                    MainActor.assumeIsolated {
                        Unmanaged<BypassHotKey>.fromOpaque(pointer).takeUnretainedValue().pressed()
                    }
                    return noErr
                }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard installed == noErr else { return installed }
        let registered = RegisterEventHotKey(
            UInt32(kVK_ANSI_B), UInt32(cmdKey | optionKey | controlKey), Self.identifier,
            GetApplicationEventTarget(), 0, &hotKey)
        log.notice("The registration of the bypass shortcut has the status \(registered)")
        return registered
    }

    private func pressed() {
        log.notice("The bypass shortcut was pressed")
        action()
    }
}
