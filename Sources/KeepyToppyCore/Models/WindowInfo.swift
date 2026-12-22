import CoreGraphics
import Foundation

/// Immutable, Sendable description of a discoverable macOS window.
/// Coordinates in `cgBounds` use CoreGraphics global display coordinates
/// (origin at top-left of the primary display, Y increasing downward).
public struct WindowInfo: Identifiable, Hashable, Sendable {
    public let windowID: CGWindowID
    public let title: String
    public let ownerName: String
    public let ownerPID: pid_t
    public let bundleIdentifier: String?
    public let cgBounds: CGRect
    public let layer: Int
    public let isOnScreen: Bool
    public let sharingState: Int
    public let alpha: Double

    public var id: CGWindowID { windowID }

    public init(
        windowID: CGWindowID,
        title: String,
        ownerName: String,
        ownerPID: pid_t,
        bundleIdentifier: String? = nil,
        cgBounds: CGRect,
        layer: Int = 0,
        isOnScreen: Bool = true,
        sharingState: Int = 1,
        alpha: Double = 1.0
    ) {
        self.windowID = windowID
        self.title = title
        self.ownerName = ownerName
        self.ownerPID = ownerPID
        self.bundleIdentifier = bundleIdentifier
        self.cgBounds = cgBounds
        self.layer = layer
        self.isOnScreen = isOnScreen
        self.sharingState = sharingState
        self.alpha = alpha
    }

    /// Human-readable display title, falling back to owner name if window title is empty.
    public var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? ownerName : trimmed
    }

    /// Combined label suitable for tooltips and accessibility.
    public var fullLabel: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == ownerName {
            return ownerName
        }
        return "\(ownerName) — \(trimmed)"
    }

    /// Aspect ratio (width / height), safely guarded against zero height.
    public var aspectRatio: CGFloat {
        guard cgBounds.height > 0, cgBounds.width > 0 else { return 16.0 / 9.0 }
        return cgBounds.width / cgBounds.height
    }
}
