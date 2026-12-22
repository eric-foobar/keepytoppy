import Carbon
import Foundation
import Testing
@testable import KeepyToppyCore

@Suite("HotkeyShortcut Tests")
struct HotkeyShortcutTests {
    @Test("Display string follows standard macOS modifier symbol order")
    func displayStringOrder() {
        let shortcut = HotkeyShortcut(
            keyCode: UInt32(kVK_ANSI_P),
            modifiers: [.command, .shift, .option, .control]
        )
        #expect(shortcut.displayString == "⌃⌥⇧⌘P")
        #expect(HotkeyShortcut.defaultPinActiveWindow.displayString == "⌃⌥P")
        #expect(HotkeyShortcut.defaultUnpinAll.displayString == "⌃⌥⇧P")
    }

    @Test("Carbon modifier mask maps all modifiers accurately")
    func carbonModifiers() {
        let all: HotkeyModifiers = [.command, .option, .control, .shift]
        let expected = UInt32(cmdKey) | UInt32(optionKey) | UInt32(controlKey) | UInt32(shiftKey)
        #expect(all.carbonModifiers == expected)
    }

    @Test("Global shortcut validation requires Command, Control, or Option")
    func globalShortcutValidation() {
        let bare = HotkeyShortcut(keyCode: UInt32(kVK_ANSI_A), modifiers: [])
        let shiftOnly = HotkeyShortcut(keyCode: UInt32(kVK_ANSI_A), modifiers: [.shift])
        let cmdA = HotkeyShortcut(keyCode: UInt32(kVK_ANSI_A), modifiers: [.command])
        let ctrlOptP = HotkeyShortcut.defaultPinActiveWindow

        #expect(!bare.isValidGlobalShortcut)
        #expect(!shiftOnly.isValidGlobalShortcut)
        #expect(cmdA.isValidGlobalShortcut)
        #expect(ctrlOptP.isValidGlobalShortcut)
    }

    @Test("Codable roundtrip preserves key code and modifiers")
    func codableRoundTrip() throws {
        let original = HotkeyShortcut(keyCode: UInt32(kVK_F5), modifiers: [.command, .option])
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(HotkeyShortcut.self, from: data)
        #expect(decoded == original)
        #expect(decoded.displayString == "⌥⌘F5")
    }

    @Test("HotkeyAction carbon ID roundtrip")
    func actionCarbonIDs() {
        for action in HotkeyAction.allCases {
            #expect(HotkeyAction.from(carbonID: action.carbonID) == action)
        }
        #expect(HotkeyAction.from(carbonID: 999) == nil)
    }
}
