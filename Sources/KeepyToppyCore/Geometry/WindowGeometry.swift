import CoreGraphics
import Foundation

/// Pure coordinate-conversion, sizing, and multi-monitor layout utilities.
public enum WindowGeometry {
    public static let minimumPanelSize = CGSize(width: 180, height: 110)
    public static let defaultPiPMaxWidth: CGFloat = 520
    public static let defaultPiPMaxHeight: CGFloat = 360
    public static let defaultScreenInset: CGFloat = 24
    public static let cascadeOffset: CGFloat = 28

    // MARK: - Coordinate Conversion (CoreGraphics <-> AppKit)

    /// Converts a CoreGraphics global rect (top-left origin on primary display, Y down)
    /// into an AppKit global rect (bottom-left origin on primary display, Y up).
    /// Works across arbitrary multi-monitor arrangements (left, right, above, below primary).
    public static func cgRectToAppKit(_ cgRect: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        let appKitY = primaryScreenHeight - cgRect.origin.y - cgRect.size.height
        return CGRect(x: cgRect.origin.x, y: appKitY, width: cgRect.size.width, height: cgRect.size.height)
    }

    /// Converts an AppKit global rect into a CoreGraphics global rect.
    public static func appKitRectToCG(_ appKitRect: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        let cgY = primaryScreenHeight - appKitRect.origin.y - appKitRect.size.height
        return CGRect(x: appKitRect.origin.x, y: cgY, width: appKitRect.size.width, height: appKitRect.size.height)
    }

    /// Converts an AppKit global point into a CoreGraphics global point.
    public static func appKitPointToCG(_ appKitPoint: CGPoint, primaryScreenHeight: CGFloat) -> CGPoint {
        CGPoint(x: appKitPoint.x, y: primaryScreenHeight - appKitPoint.y)
    }

    /// Converts a CoreGraphics global point into an AppKit global point.
    public static func cgPointToAppKit(_ cgPoint: CGPoint, primaryScreenHeight: CGFloat) -> CGPoint {
        CGPoint(x: cgPoint.x, y: primaryScreenHeight - cgPoint.y)
    }

    // MARK: - Sizing & Aspect Ratio

    /// Scales `sourceSize` to fit within `maxSize` while preserving aspect ratio and respecting `minSize`.
    /// Never upscales a window smaller than `maxSize` unless it is smaller than `minSize`.
    public static func aspectFitSize(
        sourceSize: CGSize,
        maxSize: CGSize,
        minSize: CGSize = minimumPanelSize
    ) -> CGSize {
        guard sourceSize.width > 0, sourceSize.height > 0,
              maxSize.width > 0, maxSize.height > 0 else {
            return CGSize(
                width: max(minSize.width, min(defaultPiPMaxWidth, maxSize.width)),
                height: max(minSize.height, min(defaultPiPMaxHeight, maxSize.height))
            )
        }

        let scaleX = maxSize.width / sourceSize.width
        let scaleY = maxSize.height / sourceSize.height
        let scale = min(1.0, min(scaleX, scaleY))

        var fitted = CGSize(
            width: floor(sourceSize.width * scale),
            height: floor(sourceSize.height * scale)
        )

        // Enforce minimum panel size without exceeding maxSize
        if fitted.width < minSize.width {
            let ratio = sourceSize.height / sourceSize.width
            fitted.width = min(minSize.width, maxSize.width)
            fitted.height = min(max(floor(fitted.width * ratio), minSize.height), maxSize.height)
        }
        if fitted.height < minSize.height {
            let ratio = sourceSize.width / sourceSize.height
            fitted.height = min(minSize.height, maxSize.height)
            fitted.width = min(max(floor(fitted.height * ratio), minSize.width), maxSize.width)
        }

        return fitted
    }

    /// Computes even pixel dimensions suitable for `SCStreamConfiguration` given a display point size and backing scale.
    /// Always preserves `sourceSize`'s aspect ratio so ScreenCaptureKit fills the IOSurface without black letterbox padding.
    public static func capturePixelDimensions(
        displaySize: CGSize,
        sourceSize: CGSize,
        backingScaleFactor: CGFloat,
        maxPixelDimension: Int = 4096
    ) -> (width: Int, height: Int) {
        let scale = max(1.0, backingScaleFactor.isFinite ? backingScaleFactor : 2.0)

        var rawW: CGFloat
        var rawH: CGFloat

        let hasValidSource = sourceSize.width.isFinite && sourceSize.height.isFinite
            && sourceSize.width > 0 && sourceSize.height > 0
        let hasValidDisplay = displaySize.width.isFinite && displaySize.height.isFinite
            && displaySize.width > 0 && displaySize.height > 0

        if hasValidSource {
            let logicalScale: CGFloat
            if hasValidDisplay {
                let fitScale = min(displaySize.width / sourceSize.width, displaySize.height / sourceSize.height)
                // Capture crisp detail (up to 1.5x downscaled display size, without exceeding 1x native unless enlarged)
                logicalScale = max(fitScale, min(1.0, fitScale * 1.5))
            } else {
                logicalScale = 1.0
            }
            rawW = sourceSize.width * logicalScale * scale
            rawH = sourceSize.height * logicalScale * scale
        } else if hasValidDisplay {
            rawW = displaySize.width * scale
            rawH = displaySize.height * scale
        } else {
            rawW = 320
            rawH = 200
        }

        if !rawW.isFinite || !rawH.isFinite || rawW < 64 || rawH < 64 {
            if rawW.isFinite && rawH.isFinite && rawW > 0 && rawH > 0 {
                let upscale = max(64 / rawW, 64 / rawH)
                rawW *= upscale
                rawH *= upscale
            } else {
                rawW = 320
                rawH = 200
            }
        }

        let maxDim = CGFloat(max(64, maxPixelDimension))
        if rawW > maxDim || rawH > maxDim {
            let downscale = min(maxDim / rawW, maxDim / rawH)
            rawW *= downscale
            rawH *= downscale
        }

        // Round to even integers (preferred by CoreVideo / Metal IOSurface encoders)
        let cappedMaxEven = max(64, maxPixelDimension & ~1)
        let evenW = min(cappedMaxEven, max(64, Int(rawW.rounded()) & ~1))
        let evenH = min(cappedMaxEven, max(64, Int(rawH.rounded()) & ~1))
        return (evenW, evenH)
    }

    // MARK: - Initial Panel Placement & Screen Clamping

    /// Calculates the initial AppKit frame for a newly pinned window.
    public static func initialPanelFrame(
        sourceCGBounds: CGRect,
        mode: PinPlacementMode,
        primaryScreenHeight: CGFloat,
        targetVisibleScreenFrame: CGRect,
        existingPinCount: Int = 0
    ) -> CGRect {
        let sourceAppKitFrame = cgRectToAppKit(sourceCGBounds, primaryScreenHeight: primaryScreenHeight)

        switch mode {
        case .inPlace:
            let width = max(minimumPanelSize.width, min(sourceAppKitFrame.width, targetVisibleScreenFrame.width))
            let height = max(minimumPanelSize.height, min(sourceAppKitFrame.height, targetVisibleScreenFrame.height))
            let candidate = CGRect(origin: sourceAppKitFrame.origin, size: CGSize(width: width, height: height))
            return clampFrame(candidate, toVisibleFrame: targetVisibleScreenFrame)

        case .pictureInPicture:
            let maxW = min(defaultPiPMaxWidth, targetVisibleScreenFrame.width - defaultScreenInset * 2)
            let maxH = min(defaultPiPMaxHeight, targetVisibleScreenFrame.height - defaultScreenInset * 2)
            let size = aspectFitSize(
                sourceSize: sourceCGBounds.size,
                maxSize: CGSize(width: max(minimumPanelSize.width, maxW), height: max(minimumPanelSize.height, maxH))
            )

            // Place in the top-right area of the visible screen with gentle cascade for multiple pins
            let step = CGFloat(existingPinCount % 6) * cascadeOffset
            let originX = targetVisibleScreenFrame.maxX - size.width - defaultScreenInset - step
            let originY = targetVisibleScreenFrame.maxY - size.height - defaultScreenInset - step

            let candidate = CGRect(origin: CGPoint(x: originX, y: originY), size: size)
            return clampFrame(candidate, toVisibleFrame: targetVisibleScreenFrame)
        }
    }

    /// Clamps a panel frame so it remains fully inside `visibleFrame` (or centered if larger).
    public static func clampFrame(_ frame: CGRect, toVisibleFrame visibleFrame: CGRect) -> CGRect {
        guard visibleFrame.width > 0, visibleFrame.height > 0 else { return frame }

        let width = min(max(frame.width, minimumPanelSize.width), visibleFrame.width)
        let height = min(max(frame.height, minimumPanelSize.height), visibleFrame.height)

        let minX = visibleFrame.minX
        let maxX = visibleFrame.maxX - width
        let minY = visibleFrame.minY
        let maxY = visibleFrame.maxY - height

        let clampedX = min(max(frame.origin.x, minX), max(minX, maxX))
        let clampedY = min(max(frame.origin.y, minY), max(minY, maxY))

        return CGRect(x: clampedX, y: clampedY, width: width, height: height)
    }

    /// Picks the screen whose frame has the largest intersection with `rect`,
    /// falling back to the first screen in `screenFrames`.
    public static func bestScreenFrame(for rect: CGRect, screenFrames: [CGRect]) -> CGRect? {
        guard !screenFrames.isEmpty else { return nil }

        var bestScreen = screenFrames[0]
        var bestArea: CGFloat = -1

        for screen in screenFrames {
            let intersection = rect.intersection(screen)
            let area = intersection.isNull ? 0 : (intersection.width * intersection.height)
            if area > bestArea {
                bestArea = area
                bestScreen = screen
            }
        }
        return bestScreen
    }
}
