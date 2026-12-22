import Carbon.HIToolbox
import Foundation

/// System-wide ⌥⌘P via Carbon `RegisterEventHotKey`. Unlike event taps, this needs no
/// Accessibility permission. Unregistered when the instance is released.
@MainActor
final class GlobalHotKey {
    static let displayString = "⌥⌘P"
    private static let signature = OSType(0x504C_4252) // "PLBR"
    private static var nextID: UInt32 = 1

    nonisolated(unsafe) private var hotKeyRef: EventHotKeyRef?
    nonisolated(unsafe) private var handlerRef: EventHandlerRef?
    private let hotKeyID: UInt32
    private let action: () -> Void

    init?(keyCode: UInt32 = UInt32(kVK_ANSI_P), modifiers: UInt32 = UInt32(optionKey | cmdKey), action: @escaping () -> Void) {
        self.action = action
        let assignedID = Self.nextID
        Self.nextID &+= 1
        if Self.nextID == 0 { Self.nextID = 1 }
        self.hotKeyID = assignedID

        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let context = Unmanaged.passUnretained(self).toOpaque()
        let installed = InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            guard let event, let userData else {
                return OSStatus(eventNotHandledErr)
            }
            var pressedID = EventHotKeyID()
            let paramStatus = GetEventParameter(
                event,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &pressedID
            )
            let hotKey = Unmanaged<GlobalHotKey>.fromOpaque(userData).takeUnretainedValue()
            guard paramStatus == noErr,
                  pressedID.signature == GlobalHotKey.signature,
                  pressedID.id == hotKey.hotKeyID else {
                return OSStatus(eventNotHandledErr)
            }
            RunLoop.main.perform(inModes: [.common]) { [weak hotKey] in
                MainActor.assumeIsolated {
                    hotKey?.action()
                }
            }
            return noErr
        }, 1, &eventType, context, &handlerRef)
        guard installed == noErr else {
            return nil
        }
        let id = EventHotKeyID(signature: Self.signature, id: assignedID)
        guard RegisterEventHotKey(keyCode, modifiers, id, GetApplicationEventTarget(), 0, &hotKeyRef) == noErr else {
            if let handlerRef {
                RemoveEventHandler(handlerRef)
                self.handlerRef = nil
            }
            return nil
        }
    }

    deinit {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
        }
        if let handlerRef {
            RemoveEventHandler(handlerRef)
        }
    }
}
