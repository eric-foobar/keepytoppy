import AppKit
import CoreGraphics
import Foundation

/// Pure filter logic for determining which CGWindow entries represent real, pinnable user windows.
/// Kept completely pure so it can be thoroughly unit-tested without calling CoreGraphics.
public enum WindowDiscoveryFilter {
    /// Minimum dimensions (in points) for a window to be considered pinnable.
    public static let minimumWindowDimension: CGFloat = 50

    /// System processes whose windows are chrome/shell components rather than user windows.
    public static let excludedOwnerNames: Set<String> = [
        "Window Server",
        "Dock",
        "Control Center",
        "Notification Center",
        "SystemUIServer",
        "Spotlight",
        "loginwindow",
        "Wallpaper",
        "ScreenSaverEngine",
        "WindowManager",
        "TextInputMenuAgent",
        "AutoFill"
    ]

    /// System bundle identifiers to exclude.
    public static let excludedBundleIdentifiers: Set<String> = [
        "com.apple.dock",
        "com.apple.controlcenter",
        "com.apple.notificationcenterui",
        "com.apple.systemuiserver",
        "com.apple.Spotlight",
        "com.apple.WindowManager"
    ]

    /// Determines whether a candidate window should be offered to the user for pinning.
    public static func isPinnable(
        _ window: WindowInfo,
        excludingPID: pid_t,
        excludingWindowIDs: Set<CGWindowID> = []
    ) -> Bool {
        if window.ownerPID == excludingPID {
            return false
        }
        if excludingWindowIDs.contains(window.windowID) {
            return false
        }
        // Only standard application window layer (layer 0)
        if window.layer != 0 {
            return false
        }
        // Sharing state 0 means kCGWindowSharingNone (cannot be captured)
        if window.sharingState == 0 {
            return false
        }
        // Exclude fully transparent / invisible helper windows (e.g. Chrome/Electron/Finder hidden windows)
        if !window.alpha.isFinite || window.alpha <= 0.01 {
            return false
        }
        // Exclude off-screen untitled ghost/helper windows when listing all spaces/windows
        if !window.isOnScreen && window.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return false
        }
        if excludedOwnerNames.contains(window.ownerName) {
            return false
        }
        if let bundleID = window.bundleIdentifier, excludedBundleIdentifiers.contains(bundleID) {
            return false
        }
        if window.cgBounds.width < minimumWindowDimension || window.cgBounds.height < minimumWindowDimension {
            return false
        }
        if !window.cgBounds.width.isFinite || !window.cgBounds.height.isFinite {
            return false
        }
        return true
    }

    /// Filters a list of raw windows into pinnable windows, preserving front-to-back z-order.
    public static func filterPinnable(
        _ windows: [WindowInfo],
        excludingPID: pid_t,
        excludingWindowIDs: Set<CGWindowID> = []
    ) -> [WindowInfo] {
        var seenIDs = Set<CGWindowID>()
        return windows.filter { window in
            guard seenIDs.insert(window.windowID).inserted else { return false }
            return isPinnable(window, excludingPID: excludingPID, excludingWindowIDs: excludingWindowIDs)
        }
    }

    /// Case-insensitive substring search matching window title or application owner name.
    public static func search(_ windows: [WindowInfo], query: String) -> [WindowInfo] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return windows }
        return windows.filter { window in
            window.title.localizedCaseInsensitiveContains(trimmed)
                || window.ownerName.localizedCaseInsensitiveContains(trimmed)
        }
    }

    /// Returns the frontmost window containing `cgPoint` (since windows are ordered front-to-back).
    public static func topmostWindow(at cgPoint: CGPoint, in orderedWindows: [WindowInfo]) -> WindowInfo? {
        orderedWindows.first { $0.isOnScreen && $0.cgBounds.contains(cgPoint) }
    }
}

/// Protocol for discovering macOS windows (mockable for unit testing).
@MainActor
public protocol WindowDiscovering: AnyObject {
    /// Lists pinnable windows ordered front-to-back.
    func listWindows(onScreenOnly: Bool) -> [WindowInfo]
    /// Returns the currently frontmost pinnable window (excluding KeepyToppy itself).
    func frontmostWindow() -> WindowInfo?
    /// Returns fresh metadata for a specific window ID if it still exists.
    func windowInfo(for windowID: CGWindowID) -> WindowInfo?
    /// Returns the frontmost pinnable window under a CoreGraphics global point.
    func windowAt(cgPoint: CGPoint) -> WindowInfo?
}

/// Live macOS window discovery using CoreGraphics (`CGWindowListCopyWindowInfo`).
@MainActor
public final class WindowDiscoveryService: WindowDiscovering {
    private let ownPID: pid_t

    public init(ownPID: pid_t = ProcessInfo.processInfo.processIdentifier) {
        self.ownPID = ownPID
    }

    public func listWindows(onScreenOnly: Bool = true) -> [WindowInfo] {
        var options: CGWindowListOption = [.excludeDesktopElements]
        if onScreenOnly {
            options.insert(.optionOnScreenOnly)
        }

        guard let rawList = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }

        var appCache: [pid_t: (bundleID: String?, isProhibited: Bool)] = [:]
        let parsed = rawList.compactMap { dict in
            Self.parseWindowInfo(from: dict, appCache: &appCache, skipProhibitedApps: true)
        }

        return WindowDiscoveryFilter.filterPinnable(parsed, excludingPID: ownPID)
    }

    public func frontmostWindow() -> WindowInfo? {
        let windows = listWindows(onScreenOnly: true)
        if let frontApp = NSWorkspace.shared.frontmostApplication,
           frontApp.processIdentifier != ownPID,
           let match = windows.first(where: { $0.ownerPID == frontApp.processIdentifier }) {
            return match
        }
        return windows.first
    }

    public func windowInfo(for windowID: CGWindowID) -> WindowInfo? {
        guard let rawList = CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]],
              let first = rawList.first else {
            return nil
        }
        var appCache: [pid_t: (bundleID: String?, isProhibited: Bool)] = [:]
        return Self.parseWindowInfo(from: first, appCache: &appCache, skipProhibitedApps: false)
    }

    public func windowAt(cgPoint: CGPoint) -> WindowInfo? {
        let windows = listWindows(onScreenOnly: true)
        return WindowDiscoveryFilter.topmostWindow(at: cgPoint, in: windows)
    }

    private static func parseWindowInfo(
        from dict: [String: Any],
        appCache: inout [pid_t: (bundleID: String?, isProhibited: Bool)],
        skipProhibitedApps: Bool
    ) -> WindowInfo? {
        guard let windowNumber = dict[kCGWindowNumber as String] as? UInt32,
              let ownerPID = dict[kCGWindowOwnerPID as String] as? pid_t,
              let ownerName = dict[kCGWindowOwnerName as String] as? String,
              let boundsDict = dict[kCGWindowBounds as String] as? NSDictionary,
              let bounds = CGRect(dictionaryRepresentation: boundsDict) else {
            return nil
        }

        let title = (dict[kCGWindowName as String] as? String) ?? ""
        let layer = (dict[kCGWindowLayer as String] as? Int) ?? 0
        let isOnScreen = (dict[kCGWindowIsOnscreen as String] as? Bool) ?? false
        let sharingState = (dict[kCGWindowSharingState as String] as? Int) ?? 1
        let alpha = (dict[kCGWindowAlpha as String] as? NSNumber)?.doubleValue
            ?? (dict[kCGWindowAlpha as String] as? Double)
            ?? 1.0

        let appMeta: (bundleID: String?, isProhibited: Bool)
        if let cached = appCache[ownerPID] {
            appMeta = cached
        } else {
            let app = NSRunningApplication(processIdentifier: ownerPID)
            let resolved = (
                bundleID: app?.bundleIdentifier,
                isProhibited: app?.activationPolicy == .prohibited
            )
            appCache[ownerPID] = resolved
            appMeta = resolved
        }

        if skipProhibitedApps && appMeta.isProhibited {
            return nil
        }

        return WindowInfo(
            windowID: windowNumber,
            title: title,
            ownerName: ownerName,
            ownerPID: ownerPID,
            bundleIdentifier: appMeta.bundleID,
            cgBounds: bounds,
            layer: layer,
            isOnScreen: isOnScreen,
            sharingState: sharingState,
            alpha: alpha
        )
    }
}
