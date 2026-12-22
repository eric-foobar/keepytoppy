import CoreGraphics
import Foundation

/// How the floating pinned window is initially placed and interacts with source focus.
public enum PinPlacementMode: String, Codable, CaseIterable, Sendable {
    /// Places the pinned overlay at the exact frame of the source window.
    /// When `autoHideWhenSourceFocused` is enabled, clicking the source window lets you
    /// interact directly with it, and the overlay reappears the moment another app activates.
    case inPlace

    /// Places the pinned window as a compact, freely movable Picture-in-Picture panel.
    case pictureInPicture

    public var displayName: String {
        switch self {
        case .inPlace: return "Pin in Place"
        case .pictureInPicture: return "Floating PiP"
        }
    }
}

/// Window z-order level for pinned panels.
public enum PinWindowLevel: String, Codable, CaseIterable, Sendable {
    /// Standard floating utility level (above all normal application windows).
    case floating
    /// Elevated level (stays above most floating panels and HUDs).
    case aboveAll

    public var displayName: String {
        switch self {
        case .floating: return "Floating"
        case .aboveAll: return "Above All"
        }
    }
}

/// Current live stream status of a pinned window.
public enum PinCaptureStatus: Equatable, Sendable {
    case starting
    case streaming
    case pausedSourceFocused
    case sourceMinimizedOrHidden
    case failed(String)

    public var isHealthy: Bool {
        switch self {
        case .starting, .streaming, .pausedSourceFocused:
            return true
        case .sourceMinimizedOrHidden, .failed:
            return false
        }
    }
}

/// Complete observable state for a single pinned window.
public struct PinnedWindowState: Identifiable, Equatable, Sendable {
    public static let minOpacity: Double = 0.2
    public static let maxOpacity: Double = 1.0

    public var windowInfo: WindowInfo
    public var opacity: Double
    public var isClickThrough: Bool
    public var showOnAllSpaces: Bool
    public var lockAspectRatio: Bool
    public var placementMode: PinPlacementMode
    public var windowLevel: PinWindowLevel
    public var autoHideWhenSourceFocused: Bool
    public var isTemporarilyHiddenForSourceFocus: Bool
    public var captureStatus: PinCaptureStatus
    public var currentAppKitFrame: CGRect
    public var pinnedAt: Date

    public var id: CGWindowID { windowInfo.windowID }

    public init(
        windowInfo: WindowInfo,
        opacity: Double = 1.0,
        isClickThrough: Bool = false,
        showOnAllSpaces: Bool = true,
        lockAspectRatio: Bool = true,
        placementMode: PinPlacementMode = .pictureInPicture,
        windowLevel: PinWindowLevel = .floating,
        autoHideWhenSourceFocused: Bool = false,
        isTemporarilyHiddenForSourceFocus: Bool = false,
        captureStatus: PinCaptureStatus = .starting,
        currentAppKitFrame: CGRect = .zero,
        pinnedAt: Date = Date()
    ) {
        self.windowInfo = windowInfo
        self.opacity = Self.clampedOpacity(opacity)
        self.isClickThrough = isClickThrough
        self.showOnAllSpaces = showOnAllSpaces
        self.lockAspectRatio = lockAspectRatio
        self.placementMode = placementMode
        self.windowLevel = windowLevel
        self.autoHideWhenSourceFocused = autoHideWhenSourceFocused
        self.isTemporarilyHiddenForSourceFocus = isTemporarilyHiddenForSourceFocus
        self.captureStatus = captureStatus
        self.currentAppKitFrame = currentAppKitFrame
        self.pinnedAt = pinnedAt
    }

    public static func clampedOpacity(_ value: Double) -> Double {
        guard value.isFinite else { return 1.0 }
        return min(max(value, minOpacity), maxOpacity)
    }
}
