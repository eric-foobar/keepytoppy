import Foundation
import ServiceManagement

/// Manages macOS "Launch at Login" registration using `SMAppService.mainApp`.
@MainActor
public final class LaunchAtLoginService {
    public init() {}

    /// Whether the app is currently running inside a signed/packaged `.app` bundle where SMAppService is supported.
    public var isSupported: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
    }

    public var isEnabled: Bool {
        guard isSupported else { return false }
        return SMAppService.mainApp.status == .enabled
    }

    @discardableResult
    public func setEnabled(_ enabled: Bool) -> Bool {
        guard isSupported else { return false }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            return true
        } catch {
            return false
        }
    }
}
