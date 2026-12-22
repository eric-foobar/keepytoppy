import AppKit
import ApplicationServices
import CoreGraphics
import Darwin
import Foundation

/// Protocol for focusing/raising a source window and querying the active application.
@MainActor
public protocol WindowFocusing: AnyObject {
    /// Brings the target application and specific window to the front.
    @discardableResult
    func focusWindow(_ windowInfo: WindowInfo) -> Bool
    /// Returns the PID of the currently active frontmost application, if any.
    func activeApplicationPID() -> pid_t?
}

/// Live implementation using `NSRunningApplication` + Accessibility API (`AXUIElement`)
/// with dynamic lookup of `_AXUIElementGetWindow` for exact `CGWindowID` matching.
@MainActor
public final class WindowFocusService: WindowFocusing {
    private typealias AXUIElementGetWindowFn = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError

    private static let axGetWindow: AXUIElementGetWindowFn? = {
        guard let handle = dlopen(nil, RTLD_LAZY) else { return nil }
        defer { dlclose(handle) }
        guard let sym = dlsym(handle, "_AXUIElementGetWindow") else {
            return nil
        }
        return unsafeBitCast(sym, to: AXUIElementGetWindowFn.self)
    }()

    public init() {}

    public func activeApplicationPID() -> pid_t? {
        NSWorkspace.shared.frontmostApplication?.processIdentifier
    }

    @discardableResult
    public func focusWindow(_ windowInfo: WindowInfo) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: windowInfo.ownerPID) else {
            return false
        }

        // Un-hide the app if hidden
        if app.isHidden {
            app.unhide()
        }

        // Activate only the target application without pulling all of its unrelated windows forward
        let activated = app.activate()

        // Raise and un-minimize the exact target window after activation so it becomes the key/front window
        if AXIsProcessTrusted() {
            raiseSpecificWindow(windowInfo)
        }

        return activated
    }

    private func raiseSpecificWindow(_ info: WindowInfo) {
        let appElement = AXUIElementCreateApplication(info.ownerPID)
        var windowsRef: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &windowsRef)
        guard result == .success, let axWindows = windowsRef as? [AXUIElement], !axWindows.isEmpty else {
            return
        }

        // 1. Exact CGWindowID match via _AXUIElementGetWindow
        if let getWindow = Self.axGetWindow {
            for axWin in axWindows {
                var wid: CGWindowID = 0
                if getWindow(axWin, &wid) == .success, wid == info.windowID {
                    unminimizeAndRaise(axWin)
                    return
                }
            }
        }

        // 2. Fallback: match by title + approximate frame
        var bestMatch: AXUIElement?
        var bestScore = Int.min

        for axWin in axWindows {
            var score = 0
            if let title = copyStringAttribute(axWin, kAXTitleAttribute as CFString),
               !info.title.isEmpty,
               title == info.title {
                score += 100
            }
            if let pos = copyPointAttribute(axWin, kAXPositionAttribute as CFString),
               let size = copySizeAttribute(axWin, kAXSizeAttribute as CFString) {
                let dx = abs(pos.x - info.cgBounds.origin.x)
                let dy = abs(pos.y - info.cgBounds.origin.y)
                let dw = abs(size.width - info.cgBounds.width)
                let dh = abs(size.height - info.cgBounds.height)
                if dx + dy + dw + dh < 20 {
                    score += 50
                }
            }
            if score > bestScore {
                bestScore = score
                bestMatch = axWin
            }
        }

        if let match = bestMatch, bestScore > 0 {
            unminimizeAndRaise(match)
        }
    }

    private func unminimizeAndRaise(_ axWindow: AXUIElement) {
        var minimizedRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(axWindow, kAXMinimizedAttribute as CFString, &minimizedRef) == .success,
           let isMinimized = minimizedRef as? Bool, isMinimized {
            AXUIElementSetAttributeValue(axWindow, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }
        AXUIElementSetAttributeValue(axWindow, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(axWindow, kAXRaiseAction as CFString)
    }

    private func copyStringAttribute(_ element: AXUIElement, _ attr: CFString) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attr, &ref) == .success else { return nil }
        return ref as? String
    }

    private func copyPointAttribute(_ element: AXUIElement, _ attr: CFString) -> CGPoint? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attr, &ref) == .success,
              let val = ref, CFGetTypeID(val) == AXValueGetTypeID() else { return nil }
        var pt = CGPoint.zero
        return AXValueGetValue(val as! AXValue, .cgPoint, &pt) ? pt : nil
    }

    private func copySizeAttribute(_ element: AXUIElement, _ attr: CFString) -> CGSize? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attr, &ref) == .success,
              let val = ref, CFGetTypeID(val) == AXValueGetTypeID() else { return nil }
        var sz = CGSize.zero
        return AXValueGetValue(val as! AXValue, .cgSize, &sz) ? sz : nil
    }
}
