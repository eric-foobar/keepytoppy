import AppKit
import CoreGraphics
import CoreMedia
import Foundation
import ScreenCaptureKit
import Testing
@testable import KeepyToppyCore

@Suite("Capture Parser & UI Layout Tests")
struct CaptureAndUITests {
    private func makeSampleBuffer(
        status: SCFrameStatus,
        scaleFactor: Double = 2.0,
        contentScale: Double = 0.5,
        contentRect: CGRect? = CGRect(x: 0, y: 0, width: 400, height: 300)
    ) throws -> CMSampleBuffer {
        var formatDesc: CMVideoFormatDescription?
        let descStatus = CMVideoFormatDescriptionCreate(
            allocator: nil,
            codecType: kCVPixelFormatType_32BGRA,
            width: 800,
            height: 600,
            extensions: nil,
            formatDescriptionOut: &formatDesc
        )
        #expect(descStatus == noErr)

        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: .zero,
            decodeTimeStamp: .invalid
        )
        var sampleBuffer: CMSampleBuffer?
        let createStatus = CMSampleBufferCreate(
            allocator: nil,
            dataBuffer: nil,
            dataReady: true,
            makeDataReadyCallback: nil,
            refcon: nil,
            formatDescription: formatDesc,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 0,
            sampleSizeArray: nil,
            sampleBufferOut: &sampleBuffer
        )
        #expect(createStatus == noErr)
        let sb = try #require(sampleBuffer)

        if let arr = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: true) {
            let cfDict = unsafeBitCast(CFArrayGetValueAtIndex(arr, 0), to: CFMutableDictionary.self)
            let nsDict = cfDict as NSMutableDictionary
            nsDict[SCStreamFrameInfo.status.rawValue] = NSNumber(value: status.rawValue)
            nsDict[SCStreamFrameInfo.scaleFactor.rawValue] = NSNumber(value: scaleFactor)
            nsDict[SCStreamFrameInfo.contentScale.rawValue] = NSNumber(value: contentScale)
            if let contentRect {
                nsDict[SCStreamFrameInfo.contentRect.rawValue] = contentRect.dictionaryRepresentation
            }
        }
        return sb
    }

    @Test("SCFrameParser accepts complete and started frames, rejects idle/blank/suspended, and uses scaleFactor not contentScale")
    func parsesSampleBufferMetadataAccurately() throws {
        let completeSB = try makeSampleBuffer(status: .complete, scaleFactor: 2.0, contentScale: 0.4)
        let completeMeta = try #require(SCFrameParser.parseAttachments(from: completeSB))
        #expect(completeMeta.isRenderable)
        #expect(completeMeta.scaleFactor == 2.0) // Must use scaleFactor (2.0), NOT contentScale (0.4)
        #expect(completeMeta.contentRect == CGRect(x: 0, y: 0, width: 400, height: 300))

        let startedSB = try makeSampleBuffer(status: .started, scaleFactor: 1.0, contentScale: 0.3)
        let startedMeta = try #require(SCFrameParser.parseAttachments(from: startedSB))
        #expect(startedMeta.isRenderable)
        #expect(startedMeta.scaleFactor == 1.0)

        for nonRenderable in [SCFrameStatus.idle, .blank, .suspended, .stopped] {
            let sb = try makeSampleBuffer(status: nonRenderable)
            let meta = try #require(SCFrameParser.parseAttachments(from: sb))
            #expect(!meta.isRenderable)
        }
    }

    @Test("PinSurfaceView fits toolbar and close button inside bounds down to minimumPanelSize (180x110)")
    @MainActor
    func surfaceViewFitsCompactMinimumSize() {
        let windowInfo = WindowInfo(
            windowID: 42,
            title: "Very Long Document Title That Could Overflow A Narrow Toolbar",
            ownerName: "Safari",
            ownerPID: 1234,
            cgBounds: CGRect(x: 0, y: 0, width: 800, height: 600)
        )
        let state = PinnedWindowState(windowInfo: windowInfo, placementMode: .pictureInPicture)
        let surface = PinSurfaceView(initialState: state)

        #expect(surface.mouseDownCanMoveWindow == false)

        for size in [
            WindowGeometry.minimumPanelSize, // 180 x 110
            CGSize(width: 245, height: 150),
            CGSize(width: 310, height: 200),
            CGSize(width: 600, height: 400)
        ] {
            surface.frame = CGRect(origin: .zero, size: size)
            surface.layoutSubtreeIfNeeded()

            #expect(surface.toolbarFrame.minX >= 0)
            #expect(surface.toolbarFrame.maxX <= size.width + 0.5)
            #expect(surface.closeButtonFrameInSurface.maxX <= size.width + 0.5)
            #expect(surface.closeButtonFrameInSurface.width >= 18)
        }
    }

    @Test("SCWindowCaptureSession retains pending update during SCShareableContent resolution (latest wins)")
    @MainActor
    func captureSessionAppliesPendingUpdateDuringResolve() async throws {
        let driver = FakeSCWindowStreamDriver(resolvedSourceSize: CGSize(width: 800, height: 600))
        driver.pauseResolve = true

        let win = WindowInfo(
            windowID: 501,
            title: "Editor",
            ownerName: "Xcode",
            ownerPID: 123,
            cgBounds: CGRect(x: 0, y: 0, width: 800, height: 600)
        )
        let session = SCWindowCaptureSession(windowInfo: win, driver: driver)

        let initialConfig = CaptureStreamConfig(
            displaySize: CGSize(width: 400, height: 300),
            sourceSize: CGSize(width: 800, height: 600),
            backingScaleFactor: 2.0,
            frameRate: 30,
            showsCursor: false
        )
        let midConfig = CaptureStreamConfig(
            displaySize: CGSize(width: 500, height: 375),
            sourceSize: CGSize(width: 800, height: 600),
            backingScaleFactor: 2.0,
            frameRate: 30,
            showsCursor: false
        )
        let latestConfig = CaptureStreamConfig(
            displaySize: CGSize(width: 640, height: 480),
            sourceSize: CGSize(width: 1280, height: 960),
            backingScaleFactor: 2.0,
            frameRate: 60,
            showsCursor: true
        )

        let startTask = Task { @MainActor in
            try await session.start(config: initialConfig)
        }
        await driver.waitUntilResolveEntered()

        await session.updateConfiguration(midConfig)
        await session.updateConfiguration(latestConfig)

        driver.resumeResolve()
        try await startTask.value

        let handle = try #require(driver.createdHandle)
        let expectedPixels = WindowGeometry.capturePixelDimensions(
            displaySize: latestConfig.displaySize,
            sourceSize: latestConfig.sourceSize,
            backingScaleFactor: latestConfig.backingScaleFactor
        )
        #expect(handle.initialSnapshot.width == expectedPixels.width)
        #expect(handle.initialSnapshot.height == expectedPixels.height)
        #expect(handle.initialSnapshot.showsCursor == true)
        #expect(handle.updatedSnapshots.isEmpty)
    }

    @Test("SCWindowCaptureSession retains pending update during startCapture() and applies it once running")
    @MainActor
    func captureSessionAppliesPendingUpdateDuringStartCapture() async throws {
        let driver = FakeSCWindowStreamDriver(resolvedSourceSize: CGSize(width: 800, height: 600))
        driver.pauseStartCapture = true

        let win = WindowInfo(
            windowID: 502,
            title: "Browser",
            ownerName: "Safari",
            ownerPID: 124,
            cgBounds: CGRect(x: 0, y: 0, width: 800, height: 600)
        )
        let session = SCWindowCaptureSession(windowInfo: win, driver: driver)

        let initialConfig = CaptureStreamConfig(
            displaySize: CGSize(width: 400, height: 300),
            sourceSize: CGSize(width: 800, height: 600),
            backingScaleFactor: 2.0,
            frameRate: 30,
            showsCursor: false
        )
        let supersededConfig = CaptureStreamConfig(
            displaySize: CGSize(width: 500, height: 375),
            sourceSize: CGSize(width: 800, height: 600),
            backingScaleFactor: 2.0,
            frameRate: 30,
            showsCursor: false
        )
        let finalConfig = CaptureStreamConfig(
            displaySize: CGSize(width: 720, height: 540),
            sourceSize: CGSize(width: 1440, height: 1080),
            backingScaleFactor: 2.0,
            frameRate: 60,
            showsCursor: true
        )

        let startTask = Task { @MainActor in
            try await session.start(config: initialConfig)
        }
        await driver.waitUntilStartCaptureEntered()

        await session.updateConfiguration(supersededConfig)
        await session.updateConfiguration(finalConfig)

        driver.resumeStartCapture()
        try await startTask.value

        let handle = try #require(driver.createdHandle)
        let expectedInitial = WindowGeometry.capturePixelDimensions(
            displaySize: initialConfig.displaySize,
            sourceSize: initialConfig.sourceSize,
            backingScaleFactor: initialConfig.backingScaleFactor
        )
        let expectedFinal = WindowGeometry.capturePixelDimensions(
            displaySize: finalConfig.displaySize,
            sourceSize: finalConfig.sourceSize,
            backingScaleFactor: finalConfig.backingScaleFactor
        )
        #expect(handle.initialSnapshot.width == expectedInitial.width)
        #expect(handle.initialSnapshot.height == expectedInitial.height)
        #expect(handle.updatedSnapshots.count == 1)
        #expect(handle.updatedSnapshots.first?.width == expectedFinal.width)
        #expect(handle.updatedSnapshots.first?.height == expectedFinal.height)
        #expect(handle.updatedSnapshots.first?.showsCursor == true)

        // Identical subsequent update should be deduplicated
        await session.updateConfiguration(finalConfig)
        #expect(handle.updatedSnapshots.count == 1)
    }

    @Test("SCWindowCaptureSession discards pending update and stops stream when stop() races startCapture()")
    @MainActor
    func captureSessionStopDuringStartCaptureDiscardsPendingUpdate() async throws {
        let driver = FakeSCWindowStreamDriver(resolvedSourceSize: CGSize(width: 800, height: 600))
        driver.pauseStartCapture = true

        let win = WindowInfo(
            windowID: 503,
            title: "Notes",
            ownerName: "Notes",
            ownerPID: 125,
            cgBounds: CGRect(x: 0, y: 0, width: 800, height: 600)
        )
        let session = SCWindowCaptureSession(windowInfo: win, driver: driver)

        let initialConfig = CaptureStreamConfig(
            displaySize: CGSize(width: 400, height: 300),
            sourceSize: CGSize(width: 800, height: 600)
        )
        let pendingConfig = CaptureStreamConfig(
            displaySize: CGSize(width: 700, height: 500),
            sourceSize: CGSize(width: 1400, height: 1000)
        )

        let startTask = Task { @MainActor in
            try await session.start(config: initialConfig)
        }
        await driver.waitUntilStartCaptureEntered()

        await session.updateConfiguration(pendingConfig)
        await session.stop()
        driver.resumeStartCapture()
        try await startTask.value

        let handle = try #require(driver.createdHandle)
        #expect(handle.stopCaptureCount == 1)
        #expect(handle.updatedSnapshots.isEmpty)
    }

    @Test("SCWindowCaptureSession aborts start() immediately when stop() ran beforehand")
    @MainActor
    func captureSessionStopBeforeStartPreventsOrphanedStream() async throws {
        let driver = FakeSCWindowStreamDriver(resolvedSourceSize: CGSize(width: 800, height: 600))
        let win = WindowInfo(
            windowID: 504,
            title: "Terminal",
            ownerName: "Terminal",
            ownerPID: 126,
            cgBounds: CGRect(x: 0, y: 0, width: 800, height: 600)
        )
        let session = SCWindowCaptureSession(windowInfo: win, driver: driver)

        await session.stop()
        try await session.start(config: CaptureStreamConfig(
            displaySize: CGSize(width: 400, height: 300),
            sourceSize: CGSize(width: 800, height: 600)
        ))

        #expect(driver.resolveCallCount == 0)
        #expect(driver.createdHandle == nil)
    }

    @Test("FeedbackToastController creates non-activating click-through HUD pill, coalesces cleanly, and auto-dismisses")
    @MainActor
    func feedbackToastControllerLifecycle() async throws {
        let controller = FeedbackToastController(
            displayDurationNanoseconds: 0,
            fadeInDuration: 0,
            fadeOutDuration: 0
        )
        let twoLine = FeedbackToast(
            symbolName: "pin.fill",
            title: "Pinned Notes",
            subtitle: "Floats on top when you switch windows"
        )
        let oneLine = FeedbackToast(symbolName: "pin.slash", title: "Unpinned Notes")

        controller.show(twoLine)
        #expect(controller.currentToast == twoLine)

        let panel = try #require(controller.panelForTesting)
        #expect(panel.ignoresMouseEvents == true)
        #expect(panel.canBecomeKey == false)
        #expect(panel.canBecomeMain == false)
        #expect(panel.styleMask.contains(.nonactivatingPanel))
        #expect(panel.frame.width >= 180)
        #expect(panel.frame.width <= 380)
        #expect(panel.frame.height == 54)
        #expect(panel.alphaValue == 1.0)

        // Coalesce to 1-line toast -> shrinks pill height to 42 and keeps alpha 1.0
        controller.show(oneLine)
        #expect(controller.currentToast == oneLine)
        #expect(panel.frame.height == 42)
        #expect(panel.alphaValue == 1.0)

        await controller.waitForAutoDismiss()
        #expect(controller.currentToast == nil)
        #expect(!controller.isVisible)

        // Interrupting a fading toast resets alpha to 1.0 and keeps new toast alive
        let fadingController = FeedbackToastController(
            displayDurationNanoseconds: 0,
            fadeInDuration: 0,
            fadeOutDuration: 0.25
        )
        fadingController.show(twoLine)
        await fadingController.waitForAutoDismiss() // Starts 0.25s fade-out animation
        fadingController.show(oneLine)
        let fadingPanel = try #require(fadingController.panelForTesting)
        #expect(fadingController.currentToast == oneLine)
        #expect(fadingPanel.alphaValue == 1.0)
        fadingController.dismiss()
        #expect(fadingController.currentToast == nil)
        #expect(!fadingController.isVisible)
    }
}

// MARK: - Capture Session Test Doubles

private struct SCConfigSnapshot: Equatable {
    let width: Int
    let height: Int
    let showsCursor: Bool

    init(_ config: SCStreamConfiguration) {
        self.width = config.width
        self.height = config.height
        self.showsCursor = config.showsCursor
    }
}

@MainActor
private final class FakeSCStreamHandle: SCStreamHandle {
    let initialSnapshot: SCConfigSnapshot
    var updatedSnapshots: [SCConfigSnapshot] = []
    var stopCaptureCount = 0

    private let pauseStartCapture: Bool
    private var startEntered = false
    private var startEnteredWaiters: [CheckedContinuation<Void, Never>] = []
    private var startResumeContinuation: CheckedContinuation<Void, Error>?

    init(initialConfig: SCStreamConfiguration, pauseStartCapture: Bool) {
        self.initialSnapshot = SCConfigSnapshot(initialConfig)
        self.pauseStartCapture = pauseStartCapture
    }

    func waitUntilStartCaptureEntered() async {
        if startEntered { return }
        await withCheckedContinuation { continuation in
            startEnteredWaiters.append(continuation)
        }
    }

    func resumeStartCapture() {
        startResumeContinuation?.resume()
        startResumeContinuation = nil
    }

    func startCapture() async throws {
        startEntered = true
        let waiters = startEnteredWaiters
        startEnteredWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }

        if pauseStartCapture {
            try await withCheckedThrowingContinuation { continuation in
                startResumeContinuation = continuation
            }
        }
    }

    func updateConfiguration(_ configuration: SCStreamConfiguration) async throws {
        updatedSnapshots.append(SCConfigSnapshot(configuration))
    }

    func stopCapture() async throws {
        stopCaptureCount += 1
    }
}

@MainActor
private final class FakeSCWindowStreamDriver: SCWindowStreamDriver {
    let resolvedSourceSize: CGSize
    var pauseResolve = false
    var pauseStartCapture = false
    var createdHandle: FakeSCStreamHandle?
    var resolveCallCount = 0

    private var resolveEntered = false
    private var resolveEnteredWaiters: [CheckedContinuation<Void, Never>] = []
    private var resolveResumeContinuation: CheckedContinuation<Void, Error>?
    private var handleCreatedWaiters: [CheckedContinuation<FakeSCStreamHandle, Never>] = []

    init(resolvedSourceSize: CGSize) {
        self.resolvedSourceSize = resolvedSourceSize
    }

    func waitUntilResolveEntered() async {
        if resolveEntered { return }
        await withCheckedContinuation { continuation in
            resolveEnteredWaiters.append(continuation)
        }
    }

    func resumeResolve() {
        resolveResumeContinuation?.resume()
        resolveResumeContinuation = nil
    }

    func waitUntilStartCaptureEntered() async {
        let handle: FakeSCStreamHandle
        if let existing = createdHandle {
            handle = existing
        } else {
            handle = await withCheckedContinuation { continuation in
                handleCreatedWaiters.append(continuation)
            }
        }
        await handle.waitUntilStartCaptureEntered()
    }

    func resumeStartCapture() {
        createdHandle?.resumeStartCapture()
    }

    func resolveWindow(windowID: CGWindowID, captureQueue: DispatchQueue) async throws -> ResolvedSCWindow {
        resolveCallCount += 1
        resolveEntered = true
        let waiters = resolveEnteredWaiters
        resolveEnteredWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }

        if pauseResolve {
            try await withCheckedThrowingContinuation { continuation in
                resolveResumeContinuation = continuation
            }
        }

        return ResolvedSCWindow(sourceSize: resolvedSourceSize) { [weak self] scConfig, _, _ in
            guard let self else {
                return FakeSCStreamHandle(initialConfig: scConfig, pauseStartCapture: false)
            }
            let handle = FakeSCStreamHandle(
                initialConfig: scConfig,
                pauseStartCapture: self.pauseStartCapture
            )
            self.createdHandle = handle
            let waiters = self.handleCreatedWaiters
            self.handleCreatedWaiters.removeAll()
            for waiter in waiters {
                waiter.resume(returning: handle)
            }
            return handle
        }
    }
}
