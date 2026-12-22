import AppKit
import Combine
import CoreGraphics
import Foundation
import Testing
@testable import KeepyToppyCore

// MARK: - Mocks

@MainActor
private final class MockWindowDiscovery: WindowDiscovering {
    var windows: [WindowInfo] = []
    var frontmost: WindowInfo?

    func listWindows(onScreenOnly: Bool) -> [WindowInfo] {
        onScreenOnly ? windows.filter(\.isOnScreen) : windows
    }

    func frontmostWindow() -> WindowInfo? {
        frontmost ?? windows.first
    }

    func windowInfo(for windowID: CGWindowID) -> WindowInfo? {
        windows.first { $0.windowID == windowID }
    }

    func windowAt(cgPoint: CGPoint) -> WindowInfo? {
        WindowDiscoveryFilter.topmostWindow(at: cgPoint, in: windows)
    }
}

@MainActor
private final class MockCaptureSession: WindowCaptureSession {
    var onFrame: (@MainActor (CapturedFrame) -> Void)?
    var onStatusChange: (@MainActor (PinCaptureStatus) -> Void)?
    var onStoppedUnexpectedly: (@MainActor (Error?) -> Void)?

    var startCalls: [CaptureStreamConfig] = []
    var updateCalls: [CaptureStreamConfig] = []
    var stopCallCount = 0
    var startError: Error?

    func start(config: CaptureStreamConfig) async throws {
        startCalls.append(config)
        if let startError {
            onStatusChange?(.failed(startError.localizedDescription))
            throw startError
        }
        onStatusChange?(.streaming)
    }

    func updateConfiguration(_ config: CaptureStreamConfig) async {
        updateCalls.append(config)
    }

    func stop() async {
        stopCallCount += 1
    }
}

@MainActor
private final class MockCaptureFactory: WindowCaptureSessionFactory {
    var sessionsByWindowID: [CGWindowID: MockCaptureSession] = [:]
    var nextStartError: Error?

    func makeSession(for windowInfo: WindowInfo) -> WindowCaptureSession {
        let session = MockCaptureSession()
        session.startError = nextStartError
        sessionsByWindowID[windowInfo.windowID] = session
        return session
    }
}

@MainActor
private final class MockPinPanel: PinPanelPresenting {
    let windowID: CGWindowID
    weak var panelDelegate: PinPanelDelegate?

    var appliedStates: [PinnedWindowState] = []
    var renderedFrameCount = 0
    var showCount = 0
    var hideTemporarilyCount = 0
    var revealCount = 0
    var orderFrontCount = 0
    var closeCount = 0
    var lastSetFrame: CGRect?

    init(initialState: PinnedWindowState) {
        self.windowID = initialState.windowInfo.windowID
    }

    func apply(state: PinnedWindowState) {
        appliedStates.append(state)
    }

    func renderFrame(_ frame: CapturedFrame) {
        renderedFrameCount += 1
    }

    func show() {
        showCount += 1
    }

    func hideTemporarily() {
        hideTemporarilyCount += 1
    }

    func revealFromTemporaryHide() {
        revealCount += 1
    }

    func orderFront() {
        orderFrontCount += 1
    }

    func setFrame(_ appKitFrame: CGRect, animate: Bool) {
        lastSetFrame = appKitFrame
    }

    func closePanel() {
        closeCount += 1
    }
}

@MainActor
private final class MockPinPanelFactory: PinPanelFactory {
    var panelsByWindowID: [CGWindowID: MockPinPanel] = [:]

    func makePanel(initialState: PinnedWindowState) -> PinPanelPresenting {
        let panel = MockPinPanel(initialState: initialState)
        panelsByWindowID[initialState.windowInfo.windowID] = panel
        return panel
    }
}

@MainActor
private final class MockWindowFocus: WindowFocusing {
    var focusedWindows: [WindowInfo] = []
    var activePID: pid_t?
    var nextFocusResult: Bool = true

    func focusWindow(_ windowInfo: WindowInfo) -> Bool {
        focusedWindows.append(windowInfo)
        return nextFocusResult
    }

    func activeApplicationPID() -> pid_t? {
        activePID
    }
}

@MainActor
private final class MockPermissions: PermissionChecking {
    var status: PermissionStatus
    var requestScreenRecordingCount = 0
    var requestAccessibilityCount = 0

    init(screenRecording: Bool = true, accessibility: Bool = true) {
        self.status = PermissionStatus(
            screenRecordingGranted: screenRecording,
            accessibilityGranted: accessibility
        )
    }

    func currentStatus() -> PermissionStatus { status }

    func requestScreenRecording() -> Bool {
        requestScreenRecordingCount += 1
        return status.screenRecordingGranted
    }

    func requestAccessibility() -> Bool {
        requestAccessibilityCount += 1
        return status.accessibilityGranted
    }

    func openScreenRecordingSettings() {}
    func openAccessibilitySettings() {}
}

@MainActor
private final class MockHotkeys: GlobalHotkeyManaging {
    var onAction: (@MainActor (HotkeyAction) -> Void)?
    var registeredHistory: [[HotkeyAction: HotkeyShortcut]] = []
    var unregisterCount = 0

    func register(hotkeys: [HotkeyAction: HotkeyShortcut]) {
        registeredHistory.append(hotkeys)
    }

    func unregisterAll() {
        unregisterCount += 1
    }
}

private final class InMemorySettingsStore: SettingsStore, @unchecked Sendable {
    var stored: AppSettings

    init(_ initial: AppSettings = AppSettings()) {
        self.stored = initial
    }

    func load() -> AppSettings { stored }
    func save(_ settings: AppSettings) { stored = settings }
}

@MainActor
private final class MockScreenMetrics: ScreenMetricsProviding {
    var primaryScreenHeight: CGFloat = 900
    var visibleScreenFrames: [CGRect] = [CGRect(x: 0, y: 0, width: 1440, height: 875)]
    var scaleProvider: ((CGRect) -> CGFloat)?

    func backingScaleFactor(for frame: CGRect) -> CGFloat {
        scaleProvider?(frame) ?? 2.0
    }
}

@MainActor
private final class MockFeedbackToastPresenter: FeedbackToastPresenting {
    var shownToasts: [FeedbackToast] = []
    var dismissCount = 0

    func show(_ toast: FeedbackToast) {
        shownToasts.append(toast)
    }

    func dismiss() {
        dismissCount += 1
    }
}

// MARK: - Tests

@Suite("PinManager Tests")
@MainActor
struct PinManagerTests {
    private func makeFixture(
        screenRecordingGranted: Bool = true,
        settings: AppSettings = AppSettings(),
        captureConfigDebounceNanoseconds: UInt64 = 0
    ) -> (
        manager: PinManager,
        discovery: MockWindowDiscovery,
        captureFactory: MockCaptureFactory,
        panelFactory: MockPinPanelFactory,
        focus: MockWindowFocus,
        permissions: MockPermissions,
        hotkeys: MockHotkeys,
        store: InMemorySettingsStore,
        metrics: MockScreenMetrics,
        toasts: MockFeedbackToastPresenter
    ) {
        let discovery = MockWindowDiscovery()
        let captureFactory = MockCaptureFactory()
        let panelFactory = MockPinPanelFactory()
        let focus = MockWindowFocus()
        let permissions = MockPermissions(screenRecording: screenRecordingGranted)
        let hotkeys = MockHotkeys()
        let store = InMemorySettingsStore(settings)
        let metrics = MockScreenMetrics()
        let toasts = MockFeedbackToastPresenter()

        let manager = PinManager(
            discovery: discovery,
            captureFactory: captureFactory,
            panelFactory: panelFactory,
            focusService: focus,
            permissionChecker: permissions,
            hotkeyManager: hotkeys,
            settingsStore: store,
            screenMetrics: metrics,
            toastPresenter: toasts,
            captureConfigDebounceNanoseconds: captureConfigDebounceNanoseconds,
            enableSystemObservers: false
        )

        return (manager, discovery, captureFactory, panelFactory, focus, permissions, hotkeys, store, metrics, toasts)
    }

    private func sampleWindow(
        id: CGWindowID = 42,
        title: String = "Notes",
        owner: String = "Notes",
        pid: pid_t = 500,
        bounds: CGRect = CGRect(x: 100, y: 100, width: 600, height: 400)
    ) -> WindowInfo {
        WindowInfo(windowID: id, title: title, ownerName: owner, ownerPID: pid, cgBounds: bounds)
    }

    @Test("Blocks pinning and requests Screen Recording when permission is missing")
    func blocksWithoutPermission() {
        let fx = makeFixture(screenRecordingGranted: false)
        let win = sampleWindow()

        let success = fx.manager.pin(window: win)
        #expect(!success)
        #expect(fx.manager.pinnedWindows.isEmpty)
        #expect(fx.permissions.requestScreenRecordingCount == 1)
        #expect(fx.manager.lastNotice != nil)
    }

    @Test("Pin creates panel, starts capture, avoids duplicate pins, and unpins cleanly")
    func pinLifecycleAndDeduplication() async {
        let fx = makeFixture()
        let win = sampleWindow(id: 101)
        fx.discovery.windows = [win]

        #expect(fx.manager.pin(window: win))
        #expect(fx.manager.isPinned(101))
        #expect(fx.manager.pinnedWindows.count == 1)

        let panel = fx.panelFactory.panelsByWindowID[101]
        #expect(panel?.showCount == 1)

        // Deterministically wait for the tracked start task
        await fx.manager.waitForPendingLifecycleTasks()
        let session = fx.captureFactory.sessionsByWindowID[101]
        #expect(session?.startCalls.count == 1)

        // Pinning the same window again orders front instead of duplicating
        #expect(fx.manager.pin(window: win))
        #expect(fx.manager.pinnedWindows.count == 1)
        #expect(panel?.orderFrontCount == 1)

        // Frame callback routes through to panel
        session?.onFrame?(CapturedFrame(surface: NSObject(), contentSize: CGSize(width: 600, height: 400)))
        #expect(panel?.renderedFrameCount == 1)

        // Unpin closes panel and stops capture session
        fx.manager.unpin(windowID: 101)
        #expect(!fx.manager.isPinned(101))
        #expect(fx.manager.pinnedWindows.isEmpty)
        #expect(panel?.closeCount == 1)

        await fx.manager.waitForPendingLifecycleTasks()
        #expect(session?.stopCallCount == 1)
    }

    @Test("Opacity, Ghost Mode (click-through), All Spaces, and Level mutations propagate to panel")
    func perPinMutations() {
        let fx = makeFixture()
        let w1 = sampleWindow(id: 1)
        let w2 = sampleWindow(id: 2)
        fx.manager.pin(window: w1)
        fx.manager.pin(window: w2)

        fx.manager.setOpacity(0.05, for: 1) // Should clamp to minOpacity (0.2)
        #expect(fx.manager.pinnedWindows.first(where: { $0.id == 1 })?.opacity == PinnedWindowState.minOpacity)

        fx.manager.setOpacity(0.7, for: 1)
        #expect(fx.manager.pinnedWindows.first(where: { $0.id == 1 })?.opacity == 0.7)

        // Toggle click-through across all: both off -> both on
        fx.manager.toggleClickThroughForAll()
        #expect(fx.manager.pinnedWindows.allSatisfy { $0.isClickThrough })

        // Turn one off, then toggle all: any on -> all off
        fx.manager.setClickThrough(false, for: 2)
        fx.manager.toggleClickThroughForAll()
        #expect(fx.manager.pinnedWindows.allSatisfy { !$0.isClickThrough })

        fx.manager.setShowOnAllSpaces(false, for: 1)
        fx.manager.setWindowLevel(.aboveAll, for: 1)
        fx.manager.setLockAspectRatio(false, for: 1)

        let updated1 = fx.manager.pinnedWindows.first(where: { $0.id == 1 })
        #expect(updated1?.showOnAllSpaces == false)
        #expect(updated1?.windowLevel == .aboveAll)
        #expect(updated1?.lockAspectRatio == false)
    }

    @Test("In-place auto-hide hides when source app activates and syncs frame when switching away")
    func inPlaceAutoHideAndFrameSync() {
        var settings = AppSettings()
        settings.defaultPlacementMode = .inPlace
        settings.autoHideInPlaceWhenSourceFocused = true

        let fx = makeFixture(settings: settings)
        let initialBounds = CGRect(x: 100, y: 100, width: 600, height: 400)
        let win = sampleWindow(id: 77, pid: 500, bounds: initialBounds)
        fx.discovery.windows = [win]

        fx.manager.pin(window: win, placementMode: .inPlace)
        let panel = fx.panelFactory.panelsByWindowID[77]!

        // Activate source app -> hides temporarily
        fx.manager.handleActiveApplicationChanged(activePID: 500)
        #expect(panel.hideTemporarilyCount == 1)
        #expect(fx.manager.pinnedWindows.first?.isTemporarilyHiddenForSourceFocus == true)

        // User moves real window while interacting with it
        let movedBounds = CGRect(x: 300, y: 150, width: 650, height: 420)
        fx.discovery.windows = [sampleWindow(id: 77, pid: 500, bounds: movedBounds)]

        // Switch to another app -> overlay reappears at updated frame!
        fx.manager.handleActiveApplicationChanged(activePID: 999)
        #expect(panel.revealCount == 1)
        #expect(fx.manager.pinnedWindows.first?.isTemporarilyHiddenForSourceFocus == false)

        let expectedAppKit = WindowGeometry.cgRectToAppKit(movedBounds, primaryScreenHeight: 900)
        #expect(panel.lastSetFrame == expectedAppKit)
    }

    @Test("Dragging an in-place panel switches it to Picture-in-Picture and disables auto-hide")
    func manualDragDetachesFromInPlace() {
        let fx = makeFixture()
        let win = sampleWindow(id: 88, pid: 500)
        fx.manager.pin(window: win, placementMode: .inPlace)

        let draggedFrame = CGRect(x: 500, y: 400, width: 600, height: 400)
        fx.manager.panelDidResizeOrMove(88, appKitFrame: draggedFrame, userInitiatedMove: true)

        let state = fx.manager.pinnedWindows.first
        #expect(state?.placementMode == .pictureInPicture)
        #expect(state?.autoHideWhenSourceFocused == false)
        #expect(state?.currentAppKitFrame == draggedFrame)
    }

    @Test("Terminating an app or closing a window automatically cleans up its pin")
    func cleanupOnTerminationAndClose() {
        let fx = makeFixture()
        let w1 = sampleWindow(id: 10, pid: 111)
        let w2 = sampleWindow(id: 20, pid: 222)
        fx.discovery.windows = [w1, w2]

        fx.manager.pin(window: w1)
        fx.manager.pin(window: w2)
        #expect(fx.manager.pinnedWindows.count == 2)

        // Terminate PID 111 -> only w1 removed
        fx.manager.handleApplicationTerminated(pid: 111)
        #expect(fx.manager.pinnedWindows.map(\.id) == [20])

        // Close window 20 -> liveness check unpins it
        fx.discovery.windows = []
        fx.manager.checkPinnedWindowsLiveness()
        #expect(fx.manager.pinnedWindows.isEmpty)
    }

    @Test("Global hotkeys toggle frontmost window, trigger picker, toggle ghost mode, and unpin all")
    func hotkeyActions() {
        let fx = makeFixture()
        let win = sampleWindow(id: 55)
        fx.discovery.windows = [win]
        fx.discovery.frontmost = win

        var pickerRequested = false
        fx.manager.onRequestInteractivePicker = { pickerRequested = true }

        // Pin frontmost via hotkey
        fx.hotkeys.onAction?(.pinActiveWindow)
        #expect(fx.manager.isPinned(55))

        // Toggle ghost mode via hotkey
        fx.hotkeys.onAction?(.toggleClickThrough)
        #expect(fx.manager.pinnedWindows.first?.isClickThrough == true)

        // Trigger picker via hotkey
        fx.hotkeys.onAction?(.pickWindowOnScreen)
        #expect(pickerRequested)

        // Toggle frontmost again -> unpins!
        fx.hotkeys.onAction?(.pinActiveWindow)
        #expect(!fx.manager.isPinned(55))

        // Pin again then Unpin All hotkey
        fx.hotkeys.onAction?(.pinActiveWindow)
        #expect(fx.manager.pinnedWindows.count == 1)
        fx.hotkeys.onAction?(.unpinAllWindows)
        #expect(fx.manager.pinnedWindows.isEmpty)
    }

    @Test("Focus source window hides in-place overlay and invokes focus service")
    func focusSourceWindow() {
        let fx = makeFixture()
        let win = sampleWindow(id: 33, pid: 700)
        fx.manager.pin(window: win, placementMode: .inPlace)

        fx.manager.focusSourceWindow(for: 33)
        #expect(fx.focus.focusedWindows == [win])
        #expect(fx.panelFactory.panelsByWindowID[33]?.hideTemporarilyCount == 1)
    }

    @Test("In-place auto-hide keeps pin visible when another window of the same app is frontmost")
    func sameAppDifferentWindowStaysVisible() {
        let fx = makeFixture()
        let pinnedWin = sampleWindow(id: 1, title: "Pinned Tab", owner: "Safari", pid: 500)
        let otherWin = sampleWindow(id: 2, title: "Other Tab", owner: "Safari", pid: 500)

        // otherWin is frontmost for PID 500
        fx.discovery.windows = [otherWin, pinnedWin]
        fx.manager.pin(window: pinnedWin, placementMode: .inPlace)
        let panel = fx.panelFactory.panelsByWindowID[1]!

        fx.manager.handleActiveApplicationChanged(activePID: 500)
        #expect(panel.hideTemporarilyCount == 0)
        #expect(fx.manager.pinnedWindows.first?.isTemporarilyHiddenForSourceFocus == false)
    }

    @Test("Capture start failure records error status, user notice, and warning HUD toast")
    func captureStartFailureHandling() async {
        let fx = makeFixture()
        fx.captureFactory.nextStartError = WindowCaptureError.windowNotFound(99)
        let win = sampleWindow(id: 99)

        #expect(fx.manager.pin(window: win))
        await fx.manager.waitForPendingLifecycleTasks()

        if case .failed(let message) = fx.manager.pinnedWindows.first?.captureStatus {
            #expect(!message.isEmpty)
        } else {
            Issue.record("Expected failed captureStatus")
        }
        #expect(fx.manager.lastNotice != nil)
        #expect(fx.toasts.shownToasts.last?.style == .warning)
        #expect(fx.toasts.shownToasts.last?.title == "Capture Failed")
    }

    @Test("Unexpected stream stop auto-unpins when source window has disappeared")
    func unexpectedStreamStopUnpinsClosedWindow() {
        let fx = makeFixture()
        let win = sampleWindow(id: 64)
        fx.discovery.windows = [win]
        fx.manager.pin(window: win)

        // Simulate source window closed before stream stop callback arrives
        fx.discovery.windows = []
        fx.captureFactory.sessionsByWindowID[64]?.onStoppedUnexpectedly?(nil)

        #expect(fx.manager.pinnedWindows.isEmpty)
    }

    @Test("Switching from temporarily hidden in-place pin to PiP reveals the panel")
    func switchingHiddenInPlaceToPiPRevealsPanel() {
        let fx = makeFixture()
        let win = sampleWindow(id: 71, pid: 500)
        fx.discovery.windows = [win]
        fx.manager.pin(window: win, placementMode: .inPlace)
        let panel = fx.panelFactory.panelsByWindowID[71]!

        fx.manager.handleActiveApplicationChanged(activePID: 500)
        #expect(fx.manager.pinnedWindows.first?.isTemporarilyHiddenForSourceFocus == true)

        fx.manager.setPlacementMode(.pictureInPicture, for: 71)
        #expect(panel.revealCount == 1)
        #expect(fx.manager.pinnedWindows.first?.placementMode == .pictureInPicture)
        #expect(fx.manager.pinnedWindows.first?.isTemporarilyHiddenForSourceFocus == false)
        #expect(fx.manager.pinnedWindows.first?.autoHideWhenSourceFocused == false)
    }

    @Test("Updating settings persists to store and re-registers hotkeys")
    func settingsUpdatePersistsAndReRegistersHotkeys() {
        let fx = makeFixture()
        #expect(fx.hotkeys.registeredHistory.count == 1)

        var updated = fx.manager.settings
        updated.defaultOpacity = 0.8
        updated.hotkeys[.unpinAllWindows] = nil
        fx.manager.updateSettings(updated)

        #expect(fx.store.stored.defaultOpacity == 0.8)
        #expect(fx.store.stored.hotkeys[.unpinAllWindows] == nil)
        #expect(fx.hotkeys.registeredHistory.count == 2)
    }

    @Test("Pinning an already-frontmost window in-place starts auto-hidden and reveals when switching away")
    func pinningAlreadyFrontmostInPlaceStartsHidden() {
        var settings = AppSettings()
        settings.defaultPlacementMode = .inPlace
        settings.autoHideInPlaceWhenSourceFocused = true

        let fx = makeFixture(settings: settings)
        let win = sampleWindow(id: 120, title: "Safari Docs", owner: "Safari", pid: 500)
        fx.discovery.windows = [win]
        fx.focus.activePID = 500

        #expect(fx.manager.pin(window: win, placementMode: .inPlace))
        let panel = fx.panelFactory.panelsByWindowID[120]!
        #expect(panel.showCount == 0)
        #expect(fx.manager.pinnedWindows.first?.isTemporarilyHiddenForSourceFocus == true)
        #expect(fx.manager.pinnedWindows.first?.captureStatus == .pausedSourceFocused)
        #expect(fx.manager.lastNotice != nil)

        // Switching to another app immediately reveals the floating pin
        fx.manager.handleActiveApplicationChanged(activePID: 999)
        #expect(panel.revealCount == 1)
        #expect(fx.manager.pinnedWindows.first?.isTemporarilyHiddenForSourceFocus == false)
        #expect(fx.manager.pinnedWindows.first?.captureStatus == .streaming)
    }

    @Test("Reconciling focus catches switching between two windows of the same app")
    func sameAppWindowSwitchReconcilesAutoHide() {
        let fx = makeFixture()
        let winA = sampleWindow(id: 1, title: "Tab A", owner: "Safari", pid: 500)
        let winB = sampleWindow(id: 2, title: "Tab B", owner: "Safari", pid: 500)

        // Start with winA focused when pinning
        fx.discovery.windows = [winA, winB]
        fx.focus.activePID = 500
        fx.manager.pin(window: winA, placementMode: .inPlace)
        let panelA = fx.panelFactory.panelsByWindowID[1]!
        #expect(fx.manager.pinnedWindows.first?.isTemporarilyHiddenForSourceFocus == true)

        // User switches to winB of the SAME app (Safari stays active, z-order changes)
        fx.discovery.windows = [winB, winA]
        fx.manager.reconcileInPlaceFocus()
        #expect(panelA.revealCount == 1)
        #expect(fx.manager.pinnedWindows.first?.isTemporarilyHiddenForSourceFocus == false)

        // User switches back to winA of the SAME app
        fx.discovery.windows = [winA, winB]
        fx.manager.reconcileInPlaceFocus()
        #expect(panelA.hideTemporarilyCount == 1)
        #expect(fx.manager.pinnedWindows.first?.isTemporarilyHiddenForSourceFocus == true)
    }

    @Test("Minimized window recovers to streaming when bounds restore or a new frame arrives")
    func minimizedWindowRecoversAutomatically() {
        let fx = makeFixture()
        let normal = sampleWindow(id: 201, bounds: CGRect(x: 100, y: 100, width: 600, height: 400))
        fx.discovery.windows = [normal]
        fx.manager.pin(window: normal, placementMode: .pictureInPicture)

        // Simulate minimized tiny bounds
        let minimized = sampleWindow(id: 201, bounds: CGRect(x: 0, y: 0, width: 2, height: 2))
        fx.discovery.windows = [minimized]
        fx.manager.checkPinnedWindowsLiveness()
        #expect(fx.manager.pinnedWindows.first?.captureStatus == .sourceMinimizedOrHidden)

        // Restoring bounds recovers status automatically
        fx.discovery.windows = [normal]
        fx.manager.checkPinnedWindowsLiveness()
        #expect(fx.manager.pinnedWindows.first?.captureStatus == .streaming)

        // Also test recovery directly via incoming frame
        fx.discovery.windows = [minimized]
        fx.manager.checkPinnedWindowsLiveness()
        #expect(fx.manager.pinnedWindows.first?.captureStatus == .sourceMinimizedOrHidden)

        fx.captureFactory.sessionsByWindowID[201]?.onFrame?(
            CapturedFrame(surface: NSObject(), contentSize: CGSize(width: 600, height: 400))
        )
        #expect(fx.manager.pinnedWindows.first?.captureStatus == .streaming)
    }

    @Test("Liveness check updates live window title and reconfigures capture when source resizes")
    func livenessUpdatesTitleAndReconfiguresOnSourceResize() async {
        let fx = makeFixture()
        let initial = sampleWindow(id: 301, title: "Page 1", bounds: CGRect(x: 100, y: 100, width: 600, height: 400))
        fx.discovery.windows = [initial]
        fx.manager.pin(window: initial, placementMode: .pictureInPicture)

        let resized = sampleWindow(id: 301, title: "Page 2", bounds: CGRect(x: 100, y: 100, width: 1200, height: 500))
        fx.discovery.windows = [resized]
        fx.manager.checkPinnedWindowsLiveness()

        #expect(fx.manager.pinnedWindows.first?.windowInfo.title == "Page 2")
        #expect(fx.manager.pinnedWindows.first?.windowInfo.cgBounds.size == CGSize(width: 1200, height: 500))

        await fx.manager.waitForPendingCaptureConfigUpdates()
        let session = fx.captureFactory.sessionsByWindowID[301]!
        #expect(session.updateCalls.last?.sourceSize == CGSize(width: 1200, height: 500))
    }

    @Test("Sub-threshold origin jitter does not detach in-place pin into PiP")
    func minorOriginJitterPreservesInPlaceMode() {
        let fx = makeFixture()
        let win = sampleWindow(id: 401, bounds: CGRect(x: 100, y: 100, width: 600, height: 400))
        fx.discovery.windows = [win]
        fx.manager.pin(window: win, placementMode: .inPlace)

        let initialFrame = fx.manager.pinnedWindows.first!.currentAppKitFrame
        let jittered = CGRect(
            x: initialFrame.origin.x + 1,
            y: initialFrame.origin.y + 1,
            width: initialFrame.width,
            height: initialFrame.height
        )
        fx.manager.panelDidResizeOrMove(401, appKitFrame: jittered, userInitiatedMove: true)
        #expect(fx.manager.pinnedWindows.first?.placementMode == .inPlace)
        #expect(fx.manager.pinnedWindows.first?.autoHideWhenSourceFocused == true)
    }

    @Test("Suspending hotkeys unregisters during recording and assignHotkey deduplicates conflicts")
    func hotkeySuspensionAndConflictDeduplication() {
        let fx = makeFixture()
        let initialRegCount = fx.hotkeys.registeredHistory.count

        // Suspend while recording
        fx.manager.setHotkeysSuspended(true)
        #expect(fx.hotkeys.unregisterCount == 1)

        // Assign pinActiveWindow's existing shortcut to pickWindowOnScreen while suspended
        let conflictShortcut = HotkeyShortcut.defaultPinActiveWindow
        fx.manager.assignHotkey(conflictShortcut, for: .pickWindowOnScreen)

        #expect(fx.manager.settings.hotkeys[.pickWindowOnScreen] == conflictShortcut)
        #expect(fx.manager.settings.hotkeys[.pinActiveWindow] == nil)
        // Must NOT re-register while suspended
        #expect(fx.hotkeys.registeredHistory.count == initialRegCount)

        // Resuming re-registers with deduplicated hotkeys
        fx.manager.setHotkeysSuspended(false)
        #expect(fx.hotkeys.registeredHistory.count == initialRegCount + 1)
        #expect(fx.hotkeys.registeredHistory.last?[.pickWindowOnScreen] == conflictShortcut)
        #expect(fx.hotkeys.registeredHistory.last?[.pinActiveWindow] == nil)
    }

    @Test("Disabling autoHideInPlaceWhenSourceFocused in settings reveals already-hidden in-place pins")
    func disablingAutoHideSettingRevealsHiddenInPlacePin() {
        let fx = makeFixture()
        let win = sampleWindow(id: 501, pid: 500)
        fx.discovery.windows = [win]
        fx.focus.activePID = 500
        fx.manager.pin(window: win, placementMode: .inPlace)
        let panel = fx.panelFactory.panelsByWindowID[501]!
        #expect(fx.manager.pinnedWindows.first?.isTemporarilyHiddenForSourceFocus == true)

        var updated = fx.manager.settings
        updated.autoHideInPlaceWhenSourceFocused = false
        fx.manager.updateSettings(updated)

        #expect(panel.revealCount == 1)
        #expect(fx.manager.pinnedWindows.first?.autoHideWhenSourceFocused == false)
        #expect(fx.manager.pinnedWindows.first?.isTemporarilyHiddenForSourceFocus == false)
    }

    @Test("Focusing a vanished source window auto-unpins cleanly")
    func focusVanishedWindowUnpins() {
        let fx = makeFixture()
        let win = sampleWindow(id: 601, pid: 700)
        fx.discovery.windows = [win]
        fx.manager.pin(window: win, placementMode: .inPlace)

        fx.discovery.windows = []
        fx.focus.nextFocusResult = false
        fx.manager.focusSourceWindow(for: 601)

        #expect(fx.manager.pinnedWindows.isEmpty)
    }

    @Test("Liveness check syncs visible in-place panel frame (clamped to screen) on source move and resize")
    func livenessSyncsVisibleInPlaceFrameAndClamps() async {
        let fx = makeFixture()
        let inPlaceWin = sampleWindow(id: 701, title: "Docs", pid: 500, bounds: CGRect(x: 100, y: 100, width: 600, height: 400))
        let pipWin = sampleWindow(id: 702, title: "Video", pid: 600, bounds: CGRect(x: 120, y: 120, width: 800, height: 500))
        fx.discovery.windows = [inPlaceWin, pipWin]
        fx.focus.activePID = 999 // Neither source app is focused so in-place pin stays visible

        fx.manager.pin(window: inPlaceWin, placementMode: .inPlace)
        fx.manager.pin(window: pipWin, placementMode: .pictureInPicture)

        let inPlacePanel = fx.panelFactory.panelsByWindowID[701]!
        let pipPanel = fx.panelFactory.panelsByWindowID[702]!
        let initialPipFrame = fx.manager.pinnedWindows.first(where: { $0.id == 702 })!.currentAppKitFrame

        // 1. Move in-place window without resizing -> updates panel frame without reconfiguring capture
        let movedBounds = CGRect(x: 240, y: 160, width: 600, height: 400)
        fx.discovery.windows = [
            sampleWindow(id: 701, title: "Docs", pid: 500, bounds: movedBounds),
            pipWin
        ]
        fx.manager.checkPinnedWindowsLiveness()
        await fx.manager.waitForPendingCaptureConfigUpdates()

        let expectedMovedFrame = WindowGeometry.cgRectToAppKit(movedBounds, primaryScreenHeight: 900)
        #expect(inPlacePanel.lastSetFrame == expectedMovedFrame)
        #expect(fx.manager.pinnedWindows.first(where: { $0.id == 701 })?.currentAppKitFrame == expectedMovedFrame)
        #expect(fx.captureFactory.sessionsByWindowID[701]!.updateCalls.isEmpty)

        // 2. Move & resize in-place window past right edge of 1440x875 visible screen, and resize PiP source
        let oversizedAndOffscreen = CGRect(x: 1100, y: 80, width: 700, height: 460)
        let resizedPipSource = sampleWindow(id: 702, title: "Video", pid: 600, bounds: CGRect(x: 120, y: 120, width: 1000, height: 600))
        fx.discovery.windows = [
            sampleWindow(id: 701, title: "Docs", pid: 500, bounds: oversizedAndOffscreen),
            resizedPipSource
        ]
        fx.manager.checkPinnedWindowsLiveness()
        await fx.manager.waitForPendingCaptureConfigUpdates()

        let visibleScreen = CGRect(x: 0, y: 0, width: 1440, height: 875)
        let expectedClamped = WindowGeometry.initialPanelFrame(
            sourceCGBounds: oversizedAndOffscreen,
            mode: .inPlace,
            primaryScreenHeight: 900,
            targetVisibleScreenFrame: visibleScreen,
            existingPinCount: 0
        )
        #expect(expectedClamped.maxX <= visibleScreen.maxX)
        #expect(inPlacePanel.lastSetFrame == expectedClamped)
        #expect(fx.manager.pinnedWindows.first(where: { $0.id == 701 })?.currentAppKitFrame == expectedClamped)

        let inPlaceUpdate = fx.captureFactory.sessionsByWindowID[701]!.updateCalls.last
        #expect(inPlaceUpdate?.sourceSize == oversizedAndOffscreen.size)
        #expect(inPlaceUpdate?.displaySize == expectedClamped.size)

        // PiP panel must NOT move or resize when its source window changes bounds, though capture reconfigures
        #expect(pipPanel.lastSetFrame == initialPipFrame)
        #expect(fx.manager.pinnedWindows.first(where: { $0.id == 702 })?.currentAppKitFrame == initialPipFrame)
        #expect(fx.captureFactory.sessionsByWindowID[702]!.updateCalls.last?.sourceSize == CGSize(width: 1000, height: 600))
    }

    @Test("Capture config debounce defaults to 120ms and rapid updates coalesce to latest")
    func debounceDefaultsAndCoalesces() async {
        // Default production debounce is 120ms
        let defaultManager = PinManager(
            discovery: MockWindowDiscovery(),
            captureFactory: MockCaptureFactory(),
            panelFactory: MockPinPanelFactory(),
            focusService: MockWindowFocus(),
            permissionChecker: MockPermissions(),
            hotkeyManager: MockHotkeys(),
            settingsStore: InMemorySettingsStore(),
            screenMetrics: MockScreenMetrics(),
            enableSystemObservers: false
        )
        #expect(defaultManager.captureConfigDebounceNanoseconds == 120_000_000)

        // Rapid consecutive updates cancel earlier pending task and only deliver the latest config
        let fx = makeFixture(captureConfigDebounceNanoseconds: 25_000_000)
        let win = sampleWindow(id: 750, bounds: CGRect(x: 100, y: 100, width: 600, height: 400))
        fx.discovery.windows = [win]
        fx.manager.pin(window: win, placementMode: .pictureInPicture)

        fx.manager.panelDidResizeOrMove(750, appKitFrame: CGRect(x: 100, y: 100, width: 500, height: 320), userInitiatedMove: false)
        fx.manager.panelDidResizeOrMove(750, appKitFrame: CGRect(x: 100, y: 100, width: 720, height: 480), userInitiatedMove: false)

        await fx.manager.waitForPendingCaptureConfigUpdates()
        let session = fx.captureFactory.sessionsByWindowID[750]!
        #expect(session.updateCalls.count == 1)
        #expect(session.updateCalls.first?.displaySize == CGSize(width: 720, height: 480))
    }

    @Test("HUD feedback toasts fire for pin, unpin, Ghost Mode, and permission errors, but not silent cleanup")
    func hudFeedbackToasts() {
        // Permission denied toast
        let deniedFx = makeFixture(screenRecordingGranted: false)
        let win = sampleWindow(id: 801, title: "Terminal", owner: "Terminal", pid: 500)
        #expect(!deniedFx.manager.pin(window: win))
        #expect(deniedFx.toasts.shownToasts.last?.style == .warning)
        #expect(deniedFx.toasts.shownToasts.last?.title == "Screen Recording Required")

        // Pin active frontmost window in .inPlace (starts hidden) -> must emit confirmation toast!
        let fx = makeFixture()
        let w1 = sampleWindow(id: 801, title: "Terminal", owner: "Terminal", pid: 500)
        let w2 = sampleWindow(id: 802, title: "Docs", owner: "Safari", pid: 600)
        fx.discovery.windows = [w1, w2]
        fx.discovery.frontmost = w1
        fx.focus.activePID = 500

        fx.hotkeys.onAction?(.pinActiveWindow)
        #expect(fx.manager.pinnedWindows.first?.isTemporarilyHiddenForSourceFocus == true)
        #expect(fx.toasts.shownToasts.last?.title == "Pinned Terminal")
        #expect(fx.toasts.shownToasts.last?.subtitle == "Floats on top when you switch windows")

        // Ghost Mode hotkey ON -> OFF
        fx.hotkeys.onAction?(.toggleClickThrough)
        #expect(fx.toasts.shownToasts.last?.title == "Ghost Mode On")
        #expect(fx.toasts.shownToasts.last?.style == .warning)

        fx.hotkeys.onAction?(.toggleClickThrough)
        #expect(fx.toasts.shownToasts.last?.title == "Ghost Mode Off")
        #expect(fx.toasts.shownToasts.last?.style == .accent)

        // Toggle frontmost hotkey again -> Unpinned toast
        fx.hotkeys.onAction?(.pinActiveWindow)
        #expect(fx.toasts.shownToasts.last?.title == "Unpinned Terminal")

        // Unpin All when empty via hotkey -> informative toast
        fx.hotkeys.onAction?(.unpinAllWindows)
        #expect(fx.toasts.shownToasts.last?.title == "No Pinned Windows")

        // Pin two windows then Unpin All -> single summary toast
        fx.manager.pin(window: w1)
        fx.manager.pin(window: w2)
        let countBeforeUnpinAll = fx.toasts.shownToasts.count
        fx.manager.unpinAll()
        #expect(fx.toasts.shownToasts.count == countBeforeUnpinAll + 1)
        #expect(fx.toasts.shownToasts.last?.title == "Unpinned 2 Windows")

        // Silent background cleanup (app termination, closed window, shutdown) must NOT emit user toasts
        fx.manager.pin(window: w1)
        fx.manager.pin(window: w2)
        let countBeforeCleanup = fx.toasts.shownToasts.count
        fx.manager.handleApplicationTerminated(pid: 500)
        #expect(fx.toasts.shownToasts.count == countBeforeCleanup)
        fx.discovery.windows = []
        fx.manager.checkPinnedWindowsLiveness()
        #expect(fx.toasts.shownToasts.count == countBeforeCleanup)

        fx.manager.pin(window: w1)
        let countBeforeShutdown = fx.toasts.shownToasts.count
        fx.manager.shutdown()
        #expect(fx.toasts.shownToasts.count == countBeforeShutdown)
        #expect(fx.toasts.dismissCount == 1)
    }

    @Test("Refreshing permissions avoids redundant redraws when unchanged and clears stale notice once granted")
    func refreshPermissionsClearsStaleNotice() {
        let fx = makeFixture(screenRecordingGranted: false)
        let win = sampleWindow(id: 901)

        #expect(!fx.manager.pin(window: win))
        #expect(fx.manager.lastNotice != nil)

        var changeCount = 0
        let cancellable = fx.manager.objectWillChange.sink { _ in
            changeCount += 1
        }
        defer { cancellable.cancel() }

        // Repeated polling while unchanged must not emit objectWillChange
        fx.manager.refreshPermissions()
        fx.manager.refreshPermissions()
        #expect(changeCount == 0)

        fx.permissions.status = PermissionStatus(screenRecordingGranted: true, accessibilityGranted: true)
        fx.manager.refreshPermissions()

        #expect(changeCount >= 1)
        #expect(fx.manager.permissions.screenRecordingGranted)
        #expect(fx.manager.lastNotice == nil)
    }

    @Test("Rapid pin then immediate unpin cancels capture start and never starts an orphaned session")
    func rapidPinUnpinCancelsStartTask() async {
        let fx = makeFixture()
        let win = sampleWindow(id: 910)
        fx.discovery.windows = [win]

        #expect(fx.manager.pin(window: win))
        fx.manager.unpin(windowID: 910)

        await fx.manager.waitForPendingLifecycleTasks()
        let session = fx.captureFactory.sessionsByWindowID[910]!
        #expect(session.startCalls.isEmpty)
        #expect(session.stopCallCount == 1)
    }

    @Test("Revealing a hidden in-place pin via settings toggle or duplicate pin syncs stale bounds after liveness update")
    func revealHiddenInPlaceSyncsStaleFrameAcrossAllPaths() async {
        // Path 1: Disabling autoHideInPlaceWhenSourceFocused in Settings after source moved while hidden
        let fx = makeFixture()
        let initialBounds = CGRect(x: 100, y: 100, width: 600, height: 400)
        let win = sampleWindow(id: 920, title: "Editor", pid: 500, bounds: initialBounds)
        fx.discovery.windows = [win]
        fx.focus.activePID = 500

        fx.manager.pin(window: win, placementMode: .inPlace)
        let panel = fx.panelFactory.panelsByWindowID[920]!
        #expect(fx.manager.pinnedWindows.first?.isTemporarilyHiddenForSourceFocus == true)

        // Move & resize source window while hidden, AND let liveness check run (updating windowInfo while still hidden)
        let movedBounds = CGRect(x: 320, y: 140, width: 760, height: 500)
        fx.discovery.windows = [sampleWindow(id: 920, title: "Editor", pid: 500, bounds: movedBounds)]
        fx.manager.checkPinnedWindowsLiveness()

        // Disabling auto-hide reveals the panel -> MUST sync frame to movedBounds & reconfigure capture
        var updatedSettings = fx.manager.settings
        updatedSettings.autoHideInPlaceWhenSourceFocused = false
        fx.manager.updateSettings(updatedSettings)
        await fx.manager.waitForPendingCaptureConfigUpdates()

        let expectedFrame = WindowGeometry.cgRectToAppKit(movedBounds, primaryScreenHeight: 900)
        #expect(panel.lastSetFrame == expectedFrame)
        #expect(fx.manager.pinnedWindows.first?.currentAppKitFrame == expectedFrame)
        #expect(fx.captureFactory.sessionsByWindowID[920]?.updateCalls.last?.displaySize == expectedFrame.size)

        // Path 2: Duplicate pin(window:) reveal syncs stale frame too
        let fx2 = makeFixture()
        let win2 = sampleWindow(id: 921, title: "Browser", pid: 600, bounds: initialBounds)
        fx2.discovery.windows = [win2]
        fx2.focus.activePID = 600
        fx2.manager.pin(window: win2, placementMode: .inPlace)
        let panel2 = fx2.panelFactory.panelsByWindowID[921]!

        let movedBounds2 = CGRect(x: 200, y: 120, width: 820, height: 480)
        let movedWin2 = sampleWindow(id: 921, title: "Browser", pid: 600, bounds: movedBounds2)
        fx2.discovery.windows = [movedWin2]
        fx2.manager.checkPinnedWindowsLiveness()

        #expect(fx2.manager.pin(window: movedWin2))
        await fx2.manager.waitForPendingCaptureConfigUpdates()

        let expectedFrame2 = WindowGeometry.cgRectToAppKit(movedBounds2, primaryScreenHeight: 900)
        #expect(panel2.lastSetFrame == expectedFrame2)
        #expect(fx2.manager.pinnedWindows.first?.currentAppKitFrame == expectedFrame2)
        #expect(fx2.manager.pinnedWindows.first?.captureStatus == .streaming)
        #expect(fx2.captureFactory.sessionsByWindowID[921]?.updateCalls.last?.displaySize == expectedFrame2.size)
    }

    @Test("Moving a visible in-place window onto a display with a different backing scale factor reconfigures capture")
    func visibleInPlaceCrossDisplayScaleReconfiguresCapture() async {
        let fx = makeFixture()
        fx.metrics.visibleScreenFrames = [
            CGRect(x: 0, y: 0, width: 1440, height: 875),
            CGRect(x: 1440, y: 0, width: 1920, height: 1080)
        ]
        fx.metrics.scaleProvider = { frame in
            frame.midX >= 1440 ? 1.0 : 2.0
        }

        let winOnRetina = sampleWindow(id: 930, pid: 500, bounds: CGRect(x: 100, y: 100, width: 600, height: 400))
        fx.discovery.windows = [winOnRetina]
        fx.focus.activePID = 999
        fx.manager.pin(window: winOnRetina, placementMode: .inPlace)

        // Move same-sized window onto 1x external display
        let winOnExternal = sampleWindow(id: 930, pid: 500, bounds: CGRect(x: 1600, y: 100, width: 600, height: 400))
        fx.discovery.windows = [winOnExternal]
        fx.manager.checkPinnedWindowsLiveness()
        await fx.manager.waitForPendingCaptureConfigUpdates()

        let session = fx.captureFactory.sessionsByWindowID[930]!
        #expect(session.updateCalls.last?.backingScaleFactor == 1.0)
    }

    @Test("SettingsWindowController and MenuBarController delegates gate SurfaceVisibilityModel for permission polling")
    func containerDelegatesGateVisibilityModel() {
        let fx = makeFixture(screenRecordingGranted: false)

        let settingsController = SettingsWindowController(
            pinManager: fx.manager,
            launchAtLogin: LaunchAtLoginService()
        )
        #expect(settingsController.windowVisibility.isVisible == false)
        settingsController.present()
        #expect(settingsController.windowVisibility.isVisible == true)
        if let window = settingsController.window {
            settingsController.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: window))
            window.orderOut(nil)
        }
        #expect(settingsController.windowVisibility.isVisible == false)

        let menuBarController = MenuBarController(
            pinManager: fx.manager,
            onPickOnScreen: {},
            onOpenSettings: {},
            onQuit: {}
        )
        #expect(menuBarController.popoverVisibility.isVisible == false)
        menuBarController.popoverWillShow(Notification(name: NSPopover.willShowNotification))
        #expect(menuBarController.popoverVisibility.isVisible == true)
        menuBarController.popoverDidClose(Notification(name: NSPopover.didCloseNotification))
        #expect(menuBarController.popoverVisibility.isVisible == false)
    }
}
