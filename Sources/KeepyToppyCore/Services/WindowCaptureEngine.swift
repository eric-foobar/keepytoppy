import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import IOSurface
import ScreenCaptureKit

/// Box wrapping a retained `IOSurface` (or `CGImage`) so it can cross Swift 6 concurrency boundaries safely.
public struct CapturedFrame: @unchecked Sendable {
    /// CoreFoundation `IOSurface` object suitable for direct zero-copy assignment to `CALayer.contents`.
    public let surface: AnyObject
    public let contentSize: CGSize
    public let contentScale: CGFloat

    public init(surface: AnyObject, contentSize: CGSize, contentScale: CGFloat = 2.0) {
        self.surface = surface
        self.contentSize = contentSize
        self.contentScale = contentScale
    }
}

/// Configuration for a live window capture stream.
public struct CaptureStreamConfig: Equatable, Sendable {
    public var displaySize: CGSize
    public var sourceSize: CGSize
    public var backingScaleFactor: CGFloat
    public var frameRate: Int
    public var showsCursor: Bool

    public init(
        displaySize: CGSize,
        sourceSize: CGSize = .zero,
        backingScaleFactor: CGFloat = 2.0,
        frameRate: Int = 60,
        showsCursor: Bool = false
    ) {
        self.displaySize = displaySize
        self.sourceSize = sourceSize
        self.backingScaleFactor = backingScaleFactor
        self.frameRate = frameRate
        self.showsCursor = showsCursor
    }
}

/// Errors emitted by the window capture engine.
public enum WindowCaptureError: LocalizedError, Sendable {
    case permissionDenied
    case windowNotFound(CGWindowID)
    case streamFailed(String)

    public var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "Screen Recording permission is required to capture windows."
        case .windowNotFound:
            return "The target window is no longer available."
        case .streamFailed(let message):
            return message
        }
    }
}

/// Protocol representing a live capture session for a single window (mockable in tests).
@MainActor
public protocol WindowCaptureSession: AnyObject {
    var onFrame: (@MainActor (CapturedFrame) -> Void)? { get set }
    var onStatusChange: (@MainActor (PinCaptureStatus) -> Void)? { get set }
    var onStoppedUnexpectedly: (@MainActor (Error?) -> Void)? { get set }

    func start(config: CaptureStreamConfig) async throws
    func updateConfiguration(_ config: CaptureStreamConfig) async
    func stop() async
}

/// Factory creating capture sessions for target windows.
@MainActor
public protocol WindowCaptureSessionFactory: AnyObject {
    func makeSession(for windowInfo: WindowInfo) -> WindowCaptureSession
}

/// Live ScreenCaptureKit factory.
@MainActor
public final class ScreenCaptureSessionFactory: WindowCaptureSessionFactory {
    public init() {}

    public func makeSession(for windowInfo: WindowInfo) -> WindowCaptureSession {
        SCWindowCaptureSession(windowInfo: windowInfo)
    }
}

/// Parsed metadata extracted from a ScreenCaptureKit `CMSampleBuffer` attachment dictionary.
public struct SCFrameAttachmentMetadata: Equatable, Sendable {
    public let status: SCFrameStatus
    /// Display pixel-to-point scale factor (`SCStreamFrameInfo.scaleFactor`, typically 1.0–4.0).
    public let scaleFactor: CGFloat
    /// Content rect inside the surface (in points), if reported.
    public let contentRect: CGRect?

    public var isRenderable: Bool {
        status == .complete || status == .started
    }
}

/// Pure parser for ScreenCaptureKit sample buffer attachments (extracted for direct unit testing).
public enum SCFrameParser {
    public static func parseAttachments(from sampleBuffer: CMSampleBuffer) -> SCFrameAttachmentMetadata? {
        guard sampleBuffer.isValid,
              let attachmentsArray = CMSampleBufferGetSampleAttachmentsArray(
                  sampleBuffer,
                  createIfNecessary: false
              ) as? [[SCStreamFrameInfo: Any]],
              let attachments = attachmentsArray.first,
              let statusRaw = (attachments[.status] as? NSNumber)?.intValue ?? (attachments[.status] as? Int),
              let status = SCFrameStatus(rawValue: statusRaw) else {
            return nil
        }

        let rawScale = (attachments[.scaleFactor] as? NSNumber)?.doubleValue
            ?? (attachments[.scaleFactor] as? CGFloat).map(Double.init)
            ?? 2.0
        let scaleFactor = CGFloat(rawScale.isFinite && rawScale >= 1.0 ? rawScale : 2.0)

        var parsedRect: CGRect?
        if let rectDict = attachments[.contentRect] as? NSDictionary,
           let rect = CGRect(dictionaryRepresentation: rectDict),
           rect.width > 0, rect.height > 0 {
            parsedRect = rect
        }

        return SCFrameAttachmentMetadata(
            status: status,
            scaleFactor: scaleFactor,
            contentRect: parsedRect
        )
    }
}

/// Internal bridge receiving `SCStreamOutput` & `SCStreamDelegate` callbacks on a dedicated queue.
private final class SCStreamCallbackBridge: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let onFrame: @Sendable (CapturedFrame) -> Void
    let onStreamStopped: @Sendable (Error?) -> Void

    init(
        onFrame: @escaping @Sendable (CapturedFrame) -> Void,
        onStreamStopped: @escaping @Sendable (Error?) -> Void
    ) {
        self.onFrame = onFrame
        self.onStreamStopped = onStreamStopped
    }

    func stream(
        _ stream: SCStream,
        didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of type: SCStreamOutputType
    ) {
        guard type == .screen,
              let metadata = SCFrameParser.parseAttachments(from: sampleBuffer),
              metadata.isRenderable else {
            return
        }

        guard let pixelBuffer = sampleBuffer.imageBuffer,
              let ioSurfaceRef = CVPixelBufferGetIOSurface(pixelBuffer)?.takeUnretainedValue() else {
            return
        }

        let contentSize = metadata.contentRect?.size ?? CGSize(
            width: CVPixelBufferGetWidth(pixelBuffer),
            height: CVPixelBufferGetHeight(pixelBuffer)
        )

        // Retain IOSurface as AnyObject for zero-copy CALayer.contents rendering.
        let frame = CapturedFrame(
            surface: ioSurfaceRef as AnyObject,
            contentSize: contentSize,
            contentScale: metadata.scaleFactor
        )
        onFrame(frame)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        onStreamStopped(error)
    }
}

/// Internal abstraction over a live `SCStream` so lifecycle and pending-config behavior can be unit-tested.
@MainActor
internal protocol SCStreamHandle: AnyObject {
    func startCapture() async throws
    func updateConfiguration(_ configuration: SCStreamConfiguration) async throws
    func stopCapture() async throws
}

internal struct ResolvedSCWindow {
    let sourceSize: CGSize
    let makeHandle: @MainActor (
        SCStreamConfiguration,
        @escaping @Sendable (CapturedFrame) -> Void,
        @escaping @Sendable (Error?) -> Void
    ) throws -> SCStreamHandle
}

@MainActor
internal protocol SCWindowStreamDriver: AnyObject {
    func resolveWindow(windowID: CGWindowID, captureQueue: DispatchQueue) async throws -> ResolvedSCWindow
}

@MainActor
private final class LiveSCStreamHandle: SCStreamHandle {
    private let stream: SCStream
    private let bridge: SCStreamCallbackBridge

    init(stream: SCStream, bridge: SCStreamCallbackBridge) {
        self.stream = stream
        self.bridge = bridge
    }

    func startCapture() async throws {
        try await stream.startCapture()
    }

    func updateConfiguration(_ configuration: SCStreamConfiguration) async throws {
        try await stream.updateConfiguration(configuration)
    }

    func stopCapture() async throws {
        try await stream.stopCapture()
    }
}

@MainActor
private final class LiveSCWindowStreamDriver: SCWindowStreamDriver {
    func resolveWindow(windowID: CGWindowID, captureQueue: DispatchQueue) async throws -> ResolvedSCWindow {
        let shareableContent = try await SCShareableContent.excludingDesktopWindows(
            false,
            onScreenWindowsOnly: false
        )
        guard let targetWindow = shareableContent.windows.first(where: { $0.windowID == windowID }) else {
            throw WindowCaptureError.windowNotFound(windowID)
        }
        return ResolvedSCWindow(sourceSize: targetWindow.frame.size) { scConfig, onFrame, onStreamStopped in
            let filter = SCContentFilter(desktopIndependentWindow: targetWindow)
            let bridge = SCStreamCallbackBridge(onFrame: onFrame, onStreamStopped: onStreamStopped)
            let stream = SCStream(filter: filter, configuration: scConfig, delegate: bridge)
            try stream.addStreamOutput(bridge, type: .screen, sampleHandlerQueue: captureQueue)
            return LiveSCStreamHandle(stream: stream, bridge: bridge)
        }
    }
}

/// Live single-window ScreenCaptureKit session using `SCContentFilter(desktopIndependentWindow:)`.
@MainActor
public final class SCWindowCaptureSession: WindowCaptureSession {
    public var onFrame: (@MainActor (CapturedFrame) -> Void)?
    public var onStatusChange: (@MainActor (PinCaptureStatus) -> Void)?
    public var onStoppedUnexpectedly: (@MainActor (Error?) -> Void)?

    private let windowInfo: WindowInfo
    private let captureQueue: DispatchQueue
    private let driver: SCWindowStreamDriver
    private var streamHandle: SCStreamHandle?
    private var isStopping = false
    private var isApplyingConfigUpdate = false
    private var hasReceivedFirstFrame = false
    private var lastAppliedConfig: CaptureStreamConfig?
    private var pendingConfig: CaptureStreamConfig?
    private var latestSourceSize: CGSize

    public convenience init(windowInfo: WindowInfo) {
        self.init(windowInfo: windowInfo, driver: LiveSCWindowStreamDriver())
    }

    internal init(windowInfo: WindowInfo, driver: SCWindowStreamDriver) {
        self.windowInfo = windowInfo
        self.driver = driver
        self.latestSourceSize = windowInfo.cgBounds.size
        self.captureQueue = DispatchQueue(
            label: "com.keepytoppy.capture.\(windowInfo.windowID)",
            qos: .userInteractive
        )
    }

    public func start(config: CaptureStreamConfig) async throws {
        // Once stop() has been called on this session instance (even if stop() raced ahead of start()),
        // abort immediately so we never create or leak an orphaned SCStream.
        guard !isStopping else {
            pendingConfig = nil
            return
        }
        hasReceivedFirstFrame = false
        onStatusChange?(.starting)

        let resolvedWindow: ResolvedSCWindow
        do {
            resolvedWindow = try await driver.resolveWindow(
                windowID: windowInfo.windowID,
                captureQueue: captureQueue
            )
        } catch {
            pendingConfig = nil
            guard !isStopping else { return }
            let captureError = Self.mapError(error)
            onStatusChange?(.failed(captureError.localizedDescription))
            throw captureError
        }

        // Guard against stop() racing while awaiting SCShareableContent.
        guard !isStopping else {
            pendingConfig = nil
            return
        }

        // Consume any newer configuration that arrived while awaiting SCShareableContent.
        let initialRawConfig = pendingConfig ?? config
        pendingConfig = nil

        if initialRawConfig.sourceSize.width > 0 && initialRawConfig.sourceSize.height > 0 {
            latestSourceSize = initialRawConfig.sourceSize
        } else {
            latestSourceSize = resolvedWindow.sourceSize
        }
        let effectiveConfig = normalizeConfig(initialRawConfig)
        let scConfig = makeSCConfiguration(from: effectiveConfig, sourceSize: effectiveConfig.sourceSize)

        let handle: SCStreamHandle
        do {
            handle = try resolvedWindow.makeHandle(
                scConfig,
                { [weak self] frame in
                    Task { @MainActor [weak self] in
                        guard let self, !self.isStopping else { return }
                        if !self.hasReceivedFirstFrame {
                            self.hasReceivedFirstFrame = true
                            self.onStatusChange?(.streaming)
                        }
                        self.onFrame?(frame)
                    }
                },
                { [weak self] error in
                    Task { @MainActor [weak self] in
                        guard let self, !self.isStopping else { return }
                        let message = error?.localizedDescription ?? "Capture stream ended."
                        self.onStatusChange?(.failed(message))
                        self.onStoppedUnexpectedly?(error)
                    }
                }
            )
            try await handle.startCapture()
        } catch {
            pendingConfig = nil
            guard !isStopping else { return }
            let captureError = Self.mapError(error)
            onStatusChange?(.failed(captureError.localizedDescription))
            throw captureError
        }

        // If stop() was invoked while startCapture() was in flight, immediately tear down the stream
        // so we never leak a background ScreenCaptureKit session.
        if isStopping {
            pendingConfig = nil
            try? await handle.stopCapture()
            return
        }

        self.streamHandle = handle
        self.lastAppliedConfig = effectiveConfig

        // Apply any configuration update that arrived while startCapture() was in flight.
        await drainPendingConfigurationUpdates()
    }

    public func updateConfiguration(_ config: CaptureStreamConfig) async {
        guard !isStopping else { return }

        // If the stream has not finished starting yet, retain the latest configuration
        // so start() applies it as soon as the stream is running.
        pendingConfig = config
        guard streamHandle != nil else { return }

        await drainPendingConfigurationUpdates()
    }

    public func stop() async {
        isStopping = true
        pendingConfig = nil
        let activeHandle = streamHandle
        streamHandle = nil
        lastAppliedConfig = nil

        if let activeHandle {
            try? await activeHandle.stopCapture()
        }
    }

    private func normalizeConfig(_ config: CaptureStreamConfig) -> CaptureStreamConfig {
        var effective = config
        if effective.sourceSize.width > 0 && effective.sourceSize.height > 0 {
            latestSourceSize = effective.sourceSize
        } else {
            effective.sourceSize = latestSourceSize
        }
        return effective
    }

    private func drainPendingConfigurationUpdates() async {
        guard !isApplyingConfigUpdate else { return }
        isApplyingConfigUpdate = true
        defer { isApplyingConfigUpdate = false }

        while !isStopping, let handle = streamHandle, let nextConfig = pendingConfig {
            pendingConfig = nil
            let effectiveConfig = normalizeConfig(nextConfig)
            if lastAppliedConfig == effectiveConfig { continue }

            let scConfig = makeSCConfiguration(from: effectiveConfig, sourceSize: effectiveConfig.sourceSize)
            do {
                try await handle.updateConfiguration(scConfig)
                guard !isStopping else { return }
                lastAppliedConfig = effectiveConfig
            } catch {
                // Non-fatal: stream continues with previous resolution
            }
        }
    }

    private func makeSCConfiguration(
        from config: CaptureStreamConfig,
        sourceSize: CGSize
    ) -> SCStreamConfiguration {
        let scConfig = SCStreamConfiguration()
        let pixels = WindowGeometry.capturePixelDimensions(
            displaySize: config.displaySize,
            sourceSize: sourceSize,
            backingScaleFactor: config.backingScaleFactor
        )
        scConfig.width = pixels.width
        scConfig.height = pixels.height
        scConfig.pixelFormat = kCVPixelFormatType_32BGRA
        scConfig.showsCursor = config.showsCursor
        scConfig.scalesToFit = true
        scConfig.preservesAspectRatio = true
        scConfig.captureResolution = .best
        scConfig.queueDepth = 3
        scConfig.ignoreShadowsSingleWindow = true

        let fps = max(15, min(60, config.frameRate))
        scConfig.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
        return scConfig
    }

    private static func mapError(_ error: Error) -> WindowCaptureError {
        if let captureError = error as? WindowCaptureError {
            return captureError
        }
        let nsError = error as NSError
        // SCStreamErrorCode.userDeclined = -3801
        if nsError.domain == SCStreamErrorDomain && nsError.code == -3801 {
            return .permissionDenied
        }
        return .streamFailed(error.localizedDescription)
    }
}
