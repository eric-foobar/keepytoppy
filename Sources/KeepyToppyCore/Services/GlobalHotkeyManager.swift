import Carbon
import Foundation

/// Protocol for registering global hotkeys (mockable in tests).
@MainActor
public protocol GlobalHotkeyManaging: AnyObject {
    var onAction: (@MainActor (HotkeyAction) -> Void)? { get set }
    func register(hotkeys: [HotkeyAction: HotkeyShortcut])
    func unregisterAll()
}

/// Global keyboard shortcut manager built on Carbon `RegisterEventHotKey`.
/// Does NOT require Accessibility or Input Monitoring permissions on macOS.
@MainActor
public final class GlobalHotkeyManager: GlobalHotkeyManaging {
    public var onAction: (@MainActor (HotkeyAction) -> Void)?

    private static let signature: OSType = 0x4B545059 // 'KTPY'
    private nonisolated(unsafe) var eventHandlerRef: EventHandlerRef?
    private nonisolated(unsafe) var registeredRefs: [HotkeyAction: EventHotKeyRef] = [:]

    /// Weak reference to active manager for the C event callback bridge.
    private static weak var activeInstance: GlobalHotkeyManager?

    public init() {
        Self.activeInstance = self
        installEventHandler()
    }

    deinit {
        for (_, ref) in registeredRefs {
            UnregisterEventHotKey(ref)
        }
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
        }
    }

    public func register(hotkeys: [HotkeyAction: HotkeyShortcut]) {
        unregisterAll()
        Self.activeInstance = self
        if eventHandlerRef == nil {
            installEventHandler()
        }

        for (action, shortcut) in hotkeys where shortcut.isValidGlobalShortcut {
            var hotKeyRef: EventHotKeyRef?
            let hotKeyID = EventHotKeyID(signature: Self.signature, id: action.carbonID)
            let status = RegisterEventHotKey(
                shortcut.keyCode,
                shortcut.modifiers.carbonModifiers,
                hotKeyID,
                GetApplicationEventTarget(),
                0,
                &hotKeyRef
            )
            if status == noErr, let ref = hotKeyRef {
                registeredRefs[action] = ref
            }
        }
    }

    public func unregisterAll() {
        for (_, ref) in registeredRefs {
            UnregisterEventHotKey(ref)
        }
        registeredRefs.removeAll()
    }

    private func installEventHandler() {
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let callback: EventHandlerUPP = { _, event, _ in
            guard let event else { return OSStatus(eventNotHandledErr) }
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(
                event,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hotKeyID
            )
            guard status == noErr,
                  hotKeyID.signature == GlobalHotkeyManager.signature,
                  let action = HotkeyAction.from(carbonID: hotKeyID.id) else {
                return OSStatus(eventNotHandledErr)
            }

            Task { @MainActor in
                GlobalHotkeyManager.activeInstance?.onAction?(action)
            }
            return noErr
        }

        InstallEventHandler(
            GetApplicationEventTarget(),
            callback,
            1,
            &eventType,
            nil,
            &eventHandlerRef
        )
    }
}
