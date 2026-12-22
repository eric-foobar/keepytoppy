import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

/// Snapshot of macOS privacy permissions relevant to KeepyToppy.
public struct PermissionStatus: Equatable, Sendable {
    public let screenRecordingGranted: Bool
    public let accessibilityGranted: Bool

    public init(screenRecordingGranted: Bool, accessibilityGranted: Bool) {
        self.screenRecordingGranted = screenRecordingGranted
        self.accessibilityGranted = accessibilityGranted
    }
}

/// Protocol for checking and requesting macOS permissions (mockable in tests).
@MainActor
public protocol PermissionChecking: AnyObject {
    func currentStatus() -> PermissionStatus
    func requestScreenRecording() -> Bool
    func requestAccessibility() -> Bool
    func openScreenRecordingSettings()
    func openAccessibilitySettings()
}

/// Live macOS TCC permission manager.
@MainActor
public final class PermissionManager: PermissionChecking {
    public init() {}

    public func currentStatus() -> PermissionStatus {
        PermissionStatus(
            screenRecordingGranted: CGPreflightScreenCaptureAccess(),
            accessibilityGranted: AXIsProcessTrusted()
        )
    }

    @discardableResult
    public func requestScreenRecording() -> Bool {
        CGRequestScreenCaptureAccess()
    }

    @discardableResult
    public func requestAccessibility() -> Bool {
        let promptKey = "AXTrustedCheckOptionPrompt" as CFString
        let options = [promptKey: true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    public func openScreenRecordingSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    public func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
}
