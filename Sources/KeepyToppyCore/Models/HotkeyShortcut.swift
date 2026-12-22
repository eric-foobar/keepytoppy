import Carbon
import Foundation

/// Action identifiers bound to global keyboard shortcuts.
public enum HotkeyAction: String, Codable, CaseIterable, Sendable {
    case pinActiveWindow
    case pickWindowOnScreen
    case toggleClickThrough
    case unpinAllWindows

    public var title: String {
        switch self {
        case .pinActiveWindow: return "Pin / Unpin Active Window"
        case .pickWindowOnScreen: return "Pick Window on Screen"
        case .toggleClickThrough: return "Toggle Click-Through (Ghost Mode)"
        case .unpinAllWindows: return "Unpin All Windows"
        }
    }

    public var carbonID: UInt32 {
        switch self {
        case .pinActiveWindow: return 1
        case .pickWindowOnScreen: return 2
        case .toggleClickThrough: return 3
        case .unpinAllWindows: return 4
        }
    }

    public static func from(carbonID: UInt32) -> HotkeyAction? {
        allCases.first { $0.carbonID == carbonID }
    }
}

/// Modifier flags stored in a platform-neutral bitmask so HotkeyShortcut stays Codable and Sendable.
public struct HotkeyModifiers: OptionSet, Codable, Hashable, Sendable {
    public let rawValue: UInt32

    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    public static let command = HotkeyModifiers(rawValue: 1 << 0)
    public static let option  = HotkeyModifiers(rawValue: 1 << 1)
    public static let control = HotkeyModifiers(rawValue: 1 << 2)
    public static let shift   = HotkeyModifiers(rawValue: 1 << 3)

    /// Converts to Carbon modifier mask expected by `RegisterEventHotKey`.
    public var carbonModifiers: UInt32 {
        var mask: UInt32 = 0
        if contains(.command) { mask |= UInt32(cmdKey) }
        if contains(.option)  { mask |= UInt32(optionKey) }
        if contains(.control) { mask |= UInt32(controlKey) }
        if contains(.shift)   { mask |= UInt32(shiftKey) }
        return mask
    }

    /// Standard macOS glyph order: ⌃ ⌥ ⇧ ⌘
    public var symbolString: String {
        var result = ""
        if contains(.control) { result += "⌃" }
        if contains(.option)  { result += "⌥" }
        if contains(.shift)   { result += "⇧" }
        if contains(.command) { result += "⌘" }
        return result
    }
}

/// Represents a global keyboard shortcut (virtual key code + modifiers).
public struct HotkeyShortcut: Codable, Hashable, Sendable {
    public var keyCode: UInt32
    public var modifiers: HotkeyModifiers

    public init(keyCode: UInt32, modifiers: HotkeyModifiers) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    /// Requires at least one modifier key (Command, Control, or Option) to avoid intercepting regular typing.
    public var isValidGlobalShortcut: Bool {
        !modifiers.intersection([.command, .control, .option]).isEmpty
    }

    /// Human-readable macOS shortcut string (e.g. "⌃⌥P").
    public var displayString: String {
        "\(modifiers.symbolString)\(Self.keyName(for: keyCode))"
    }

    // MARK: - Defaults

    public static let defaultPinActiveWindow = HotkeyShortcut(
        keyCode: UInt32(kVK_ANSI_P),
        modifiers: [.control, .option]
    )

    public static let defaultPickWindow = HotkeyShortcut(
        keyCode: UInt32(kVK_ANSI_W),
        modifiers: [.control, .option]
    )

    public static let defaultToggleClickThrough = HotkeyShortcut(
        keyCode: UInt32(kVK_ANSI_G),
        modifiers: [.control, .option]
    )

    public static let defaultUnpinAll = HotkeyShortcut(
        keyCode: UInt32(kVK_ANSI_P),
        modifiers: [.control, .option, .shift]
    )

    public static func defaultShortcut(for action: HotkeyAction) -> HotkeyShortcut {
        switch action {
        case .pinActiveWindow: return .defaultPinActiveWindow
        case .pickWindowOnScreen: return .defaultPickWindow
        case .toggleClickThrough: return .defaultToggleClickThrough
        case .unpinAllWindows: return .defaultUnpinAll
        }
    }

    /// Maps ANSI virtual key codes to readable display labels.
    public static func keyName(for keyCode: UInt32) -> String {
        switch Int(keyCode) {
        case kVK_ANSI_A: return "A"
        case kVK_ANSI_B: return "B"
        case kVK_ANSI_C: return "C"
        case kVK_ANSI_D: return "D"
        case kVK_ANSI_E: return "E"
        case kVK_ANSI_F: return "F"
        case kVK_ANSI_G: return "G"
        case kVK_ANSI_H: return "H"
        case kVK_ANSI_I: return "I"
        case kVK_ANSI_J: return "J"
        case kVK_ANSI_K: return "K"
        case kVK_ANSI_L: return "L"
        case kVK_ANSI_M: return "M"
        case kVK_ANSI_N: return "N"
        case kVK_ANSI_O: return "O"
        case kVK_ANSI_P: return "P"
        case kVK_ANSI_Q: return "Q"
        case kVK_ANSI_R: return "R"
        case kVK_ANSI_S: return "S"
        case kVK_ANSI_T: return "T"
        case kVK_ANSI_U: return "U"
        case kVK_ANSI_V: return "V"
        case kVK_ANSI_W: return "W"
        case kVK_ANSI_X: return "X"
        case kVK_ANSI_Y: return "Y"
        case kVK_ANSI_Z: return "Z"
        case kVK_ANSI_0: return "0"
        case kVK_ANSI_1: return "1"
        case kVK_ANSI_2: return "2"
        case kVK_ANSI_3: return "3"
        case kVK_ANSI_4: return "4"
        case kVK_ANSI_5: return "5"
        case kVK_ANSI_6: return "6"
        case kVK_ANSI_7: return "7"
        case kVK_ANSI_8: return "8"
        case kVK_ANSI_9: return "9"
        case kVK_ANSI_Minus: return "-"
        case kVK_ANSI_Equal: return "="
        case kVK_ANSI_LeftBracket: return "["
        case kVK_ANSI_RightBracket: return "]"
        case kVK_ANSI_Backslash: return "\\"
        case kVK_ANSI_Semicolon: return ";"
        case kVK_ANSI_Quote: return "'"
        case kVK_ANSI_Comma: return ","
        case kVK_ANSI_Period: return "."
        case kVK_ANSI_Slash: return "/"
        case kVK_ANSI_Grave: return "`"
        case kVK_Space: return "Space"
        case kVK_Return: return "↩"
        case kVK_Tab: return "⇥"
        case kVK_Delete: return "⌫"
        case kVK_ForwardDelete: return "⌦"
        case kVK_Escape: return "⎋"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_UpArrow: return "↑"
        case kVK_DownArrow: return "↓"
        case kVK_F1: return "F1"
        case kVK_F2: return "F2"
        case kVK_F3: return "F3"
        case kVK_F4: return "F4"
        case kVK_F5: return "F5"
        case kVK_F6: return "F6"
        case kVK_F7: return "F7"
        case kVK_F8: return "F8"
        case kVK_F9: return "F9"
        case kVK_F10: return "F10"
        case kVK_F11: return "F11"
        case kVK_F12: return "F12"
        default: return "Key(\(keyCode))"
        }
    }
}
