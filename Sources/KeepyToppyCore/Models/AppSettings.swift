import Foundation

/// Persisted application preferences for KeepyToppy.
public struct AppSettings: Codable, Equatable, Sendable {
    public var defaultPlacementMode: PinPlacementMode
    public var defaultOpacity: Double
    public var defaultShowOnAllSpaces: Bool
    public var defaultLockAspectRatio: Bool
    public var defaultWindowLevel: PinWindowLevel
    public var autoHideInPlaceWhenSourceFocused: Bool
    public var showCursorInCapture: Bool
    public var captureFrameRate: Int
    public var hotkeys: [HotkeyAction: HotkeyShortcut]

    public init(
        defaultPlacementMode: PinPlacementMode = .inPlace,
        defaultOpacity: Double = 1.0,
        defaultShowOnAllSpaces: Bool = true,
        defaultLockAspectRatio: Bool = true,
        defaultWindowLevel: PinWindowLevel = .floating,
        autoHideInPlaceWhenSourceFocused: Bool = true,
        showCursorInCapture: Bool = false,
        captureFrameRate: Int = 60,
        hotkeys: [HotkeyAction: HotkeyShortcut]? = nil
    ) {
        self.defaultPlacementMode = defaultPlacementMode
        self.defaultOpacity = PinnedWindowState.clampedOpacity(defaultOpacity)
        self.defaultShowOnAllSpaces = defaultShowOnAllSpaces
        self.defaultLockAspectRatio = defaultLockAspectRatio
        self.defaultWindowLevel = defaultWindowLevel
        self.autoHideInPlaceWhenSourceFocused = autoHideInPlaceWhenSourceFocused
        self.showCursorInCapture = showCursorInCapture
        self.captureFrameRate = Self.clampedFrameRate(captureFrameRate)
        self.hotkeys = hotkeys ?? Self.defaultHotkeys
    }

    public static var defaultHotkeys: [HotkeyAction: HotkeyShortcut] {
        var map: [HotkeyAction: HotkeyShortcut] = [:]
        for action in HotkeyAction.allCases {
            map[action] = HotkeyShortcut.defaultShortcut(for: action)
        }
        return map
    }

    public static func clampedFrameRate(_ fps: Int) -> Int {
        switch fps {
        case ..<20: return 15
        case 20..<45: return 30
        default: return 60
        }
    }

    /// Returns a sanitized copy with clamped numeric fields.
    public func sanitized() -> AppSettings {
        var copy = self
        copy.defaultOpacity = PinnedWindowState.clampedOpacity(defaultOpacity)
        copy.captureFrameRate = Self.clampedFrameRate(captureFrameRate)
        return copy
    }
}

/// Protocol for settings persistence so tests can inject an in-memory store.
public protocol SettingsStore: Sendable {
    func load() -> AppSettings
    func save(_ settings: AppSettings)
}

/// UserDefaults-backed settings persistence.
public final class UserDefaultsSettingsStore: SettingsStore, @unchecked Sendable {
    private let defaults: UserDefaults
    private let storageKey: String

    public init(
        defaults: UserDefaults = .standard,
        storageKey: String = "com.keepytoppy.appSettings.v1"
    ) {
        self.defaults = defaults
        self.storageKey = storageKey
    }

    public func load() -> AppSettings {
        guard let data = defaults.data(forKey: storageKey) else {
            return AppSettings()
        }
        do {
            let decoded = try JSONDecoder().decode(AppSettings.self, from: data)
            return decoded.sanitized()
        } catch {
            return AppSettings()
        }
    }

    public func save(_ settings: AppSettings) {
        let sanitized = settings.sanitized()
        if let data = try? JSONEncoder().encode(sanitized) {
            defaults.set(data, forKey: storageKey)
        }
    }
}
