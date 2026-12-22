import Foundation
import Testing
@testable import KeepyToppyCore

@Suite("AppSettings Tests")
struct AppSettingsTests {
    @Test("Sanitization clamps opacity and snaps frame rates")
    func sanitizationClamping() {
        let low = AppSettings(defaultOpacity: -0.5, captureFrameRate: 5)
        #expect(low.defaultOpacity == PinnedWindowState.minOpacity)
        #expect(low.captureFrameRate == 15)

        let mid = AppSettings(defaultOpacity: 0.75, captureFrameRate: 30)
        #expect(mid.defaultOpacity == 0.75)
        #expect(mid.captureFrameRate == 30)

        let high = AppSettings(defaultOpacity: 5.0, captureFrameRate: 240)
        #expect(high.defaultOpacity == PinnedWindowState.maxOpacity)
        #expect(high.captureFrameRate == 60)

        let nanOpacity = PinnedWindowState.clampedOpacity(.nan)
        #expect(nanOpacity == 1.0)
    }

    @Test("UserDefaultsSettingsStore persists and restores settings")
    func userDefaultsRoundTrip() {
        let suiteName = "com.keepytoppy.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = UserDefaultsSettingsStore(defaults: defaults, storageKey: "testSettings")
        // Fresh store returns defaults
        let initial = store.load()
        #expect(initial == AppSettings())

        var modified = AppSettings()
        modified.defaultPlacementMode = .pictureInPicture
        modified.defaultOpacity = 0.65
        modified.defaultShowOnAllSpaces = false
        modified.captureFrameRate = 30
        modified.showCursorInCapture = true
        store.save(modified)

        let reloaded = store.load()
        #expect(reloaded == modified)
    }

    @Test("Corrupt UserDefaults payload falls back safely to defaults")
    func corruptDataFallback() {
        let suiteName = "com.keepytoppy.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set(Data("not valid json".utf8), forKey: "corruptKey")
        let store = UserDefaultsSettingsStore(defaults: defaults, storageKey: "corruptKey")
        #expect(store.load() == AppSettings())
    }
}
