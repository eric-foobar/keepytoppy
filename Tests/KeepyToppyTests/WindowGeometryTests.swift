import CoreGraphics
import Testing
@testable import KeepyToppyCore

@Suite("WindowGeometry Tests")
struct WindowGeometryTests {
    @Test("CG to AppKit coordinate conversion on primary display")
    func primaryDisplayConversion() {
        let primaryHeight: CGFloat = 1080
        // Window at top-left (100, 50) of size 400x300 in CG coordinates
        let cgRect = CGRect(x: 100, y: 50, width: 400, height: 300)
        let appKitRect = WindowGeometry.cgRectToAppKit(cgRect, primaryScreenHeight: primaryHeight)

        // AppKit Y = 1080 - 50 - 300 = 730
        #expect(appKitRect == CGRect(x: 100, y: 730, width: 400, height: 300))

        let roundTrip = WindowGeometry.appKitRectToCG(appKitRect, primaryScreenHeight: primaryHeight)
        #expect(roundTrip == cgRect)
    }

    @Test("Multi-monitor conversion for display positioned above primary")
    func secondaryDisplayAbovePrimary() {
        let primaryHeight: CGFloat = 1080
        // Display above primary: CG Y is negative (-600), height 400 -> bottom at -200
        let cgRect = CGRect(x: 200, y: -600, width: 800, height: 400)
        let appKitRect = WindowGeometry.cgRectToAppKit(cgRect, primaryScreenHeight: primaryHeight)

        // AppKit Y = 1080 - (-600) - 400 = 1280
        #expect(appKitRect == CGRect(x: 200, y: 1280, width: 800, height: 400))
        #expect(WindowGeometry.appKitRectToCG(appKitRect, primaryScreenHeight: primaryHeight) == cgRect)
    }

    @Test("Multi-monitor conversion for display to the left and below primary")
    func secondaryDisplayLeftAndBelow() {
        let primaryHeight: CGFloat = 900
        let cgRect = CGRect(x: -1440, y: 1100, width: 600, height: 400)
        let appKitRect = WindowGeometry.cgRectToAppKit(cgRect, primaryScreenHeight: primaryHeight)

        // AppKit Y = 900 - 1100 - 400 = -600
        #expect(appKitRect == CGRect(x: -1440, y: -600, width: 600, height: 400))
        #expect(WindowGeometry.appKitRectToCG(appKitRect, primaryScreenHeight: primaryHeight) == cgRect)
    }

    @Test("Point conversion round-trip")
    func pointConversionRoundTrip() {
        let primaryHeight: CGFloat = 1117
        let appKitPoint = CGPoint(x: 412, y: 800)
        let cgPoint = WindowGeometry.appKitPointToCG(appKitPoint, primaryScreenHeight: primaryHeight)
        #expect(cgPoint == CGPoint(x: 412, y: 317))
        #expect(WindowGeometry.cgPointToAppKit(cgPoint, primaryScreenHeight: primaryHeight) == appKitPoint)
    }

    @Test("Aspect fit preserves ratio and respects bounds")
    func aspectFitSizing() {
        // 16:9 large window fits within 520x360 -> 520x292
        let fitted = WindowGeometry.aspectFitSize(
            sourceSize: CGSize(width: 1920, height: 1080),
            maxSize: CGSize(width: 520, height: 360)
        )
        #expect(fitted.width == 520)
        #expect(fitted.height == 292)

        // Small window does not upscale beyond its original size if >= minSize
        let small = WindowGeometry.aspectFitSize(
            sourceSize: CGSize(width: 300, height: 200),
            maxSize: CGSize(width: 520, height: 360)
        )
        #expect(small == CGSize(width: 300, height: 200))

        // Zero source falls back safely to valid dimensions
        let fallback = WindowGeometry.aspectFitSize(
            sourceSize: .zero,
            maxSize: CGSize(width: 520, height: 360)
        )
        #expect(fallback.width >= WindowGeometry.minimumPanelSize.width)
        #expect(fallback.height >= WindowGeometry.minimumPanelSize.height)
    }

    @Test("Capture pixel dimensions are even, Retina-scaled, and capped")
    func capturePixelDimensions() {
        let normal = WindowGeometry.capturePixelDimensions(
            displaySize: CGSize(width: 500, height: 300),
            sourceSize: CGSize(width: 1000, height: 600),
            backingScaleFactor: 2.0
        )
        #expect(normal.width % 2 == 0)
        #expect(normal.height % 2 == 0)
        #expect(normal.width >= 1000)
        #expect(normal.height >= 600)

        // Extremely large sizes clamp safely to maxPixelDimension
        let huge = WindowGeometry.capturePixelDimensions(
            displaySize: CGSize(width: 6000, height: 4000),
            sourceSize: CGSize(width: 6000, height: 4000),
            backingScaleFactor: 2.0,
            maxPixelDimension: 4096
        )
        #expect(huge.width <= 4096)
        #expect(huge.height <= 4096)
        #expect(huge.width % 2 == 0)
        #expect(huge.height % 2 == 0)

        // Non-finite scale or zero sizes do not crash
        let safe = WindowGeometry.capturePixelDimensions(
            displaySize: .zero,
            sourceSize: .zero,
            backingScaleFactor: .nan
        )
        #expect(safe.width >= 64)
        #expect(safe.height >= 64)

        // Mismatched display aspect ratio preserves source aspect ratio (prevents SCStream black bars)
        let mismatched = WindowGeometry.capturePixelDimensions(
            displaySize: CGSize(width: 300, height: 400),
            sourceSize: CGSize(width: 1200, height: 800),
            backingScaleFactor: 2.0
        )
        let ratio = Double(mismatched.width) / Double(mismatched.height)
        #expect(abs(ratio - 1.5) < 0.02)
        #expect(mismatched.width % 2 == 0)
        #expect(mismatched.height % 2 == 0)
    }

    @Test("Initial placement for in-place and cascaded PiP")
    func initialPlacementModes() {
        let visible = CGRect(x: 0, y: 0, width: 1440, height: 875)
        let cgBounds = CGRect(x: 100, y: 100, width: 800, height: 600)

        let inPlace = WindowGeometry.initialPanelFrame(
            sourceCGBounds: cgBounds,
            mode: .inPlace,
            primaryScreenHeight: 900,
            targetVisibleScreenFrame: visible
        )
        #expect(inPlace == CGRect(x: 100, y: 200, width: 800, height: 600))

        let pip0 = WindowGeometry.initialPanelFrame(
            sourceCGBounds: cgBounds,
            mode: .pictureInPicture,
            primaryScreenHeight: 900,
            targetVisibleScreenFrame: visible,
            existingPinCount: 0
        )
        let pip1 = WindowGeometry.initialPanelFrame(
            sourceCGBounds: cgBounds,
            mode: .pictureInPicture,
            primaryScreenHeight: 900,
            targetVisibleScreenFrame: visible,
            existingPinCount: 1
        )
        #expect(visible.contains(pip0))
        #expect(visible.contains(pip1))
        #expect(pip1.origin.x < pip0.origin.x)
        #expect(pip1.origin.y < pip0.origin.y)
    }

    @Test("Frame clamping keeps panels inside visible screen bounds")
    func frameClamping() {
        let visible = CGRect(x: 0, y: 40, width: 1440, height: 835)
        let offscreen = CGRect(x: 2000, y: -500, width: 400, height: 300)
        let clamped = WindowGeometry.clampFrame(offscreen, toVisibleFrame: visible)

        #expect(clamped.maxX <= visible.maxX)
        #expect(clamped.minY >= visible.minY)
        #expect(clamped.width == 400)
        #expect(clamped.height == 300)
    }

    @Test("Best screen frame picks display with largest overlap")
    func bestScreenSelection() {
        let left = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let right = CGRect(x: 1440, y: 0, width: 1920, height: 1080)
        let mostlyRight = CGRect(x: 1380, y: 100, width: 600, height: 400)

        let picked = WindowGeometry.bestScreenFrame(for: mostlyRight, screenFrames: [left, right])
        #expect(picked == right)
        #expect(WindowGeometry.bestScreenFrame(for: mostlyRight, screenFrames: []) == nil)
    }
}
