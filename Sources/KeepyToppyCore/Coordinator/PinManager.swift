import AppKit
import Combine
import CoreGraphics
import Foundation

/// Provides screen geometry so `PinManager` can compute panel placement deterministically.
@MainActor
public protocol ScreenMetricsProviding: AnyObject {
    var primaryScreenHeight: CGFloat { get }
    var visibleScreenFrames: [CGRect] { get }
    func backingScaleFactor(for frame: CGRect) -> CGFloat
}

@MainActor
public final class NSScreenMetricsProvider: ScreenMetricsProviding {
    public init() {}

    public var primaryScreenHeight: CGFloat {
        // Primary display is the screen whose AppKit origin is (0, 0).
        let primary = NSScreen.screens.first(where: { $0.frame.origin == .zero }) ?? NSScreen.main ?? NSScreen.screens.first
        return primary?.frame.height ?? 1080
    }

    public var visibleScreenFrames: [CGRect] {
        let frames = NSScreen.screens.map(\.visibleFrame)
        return frames.isEmpty ? [CGRect(x: 0, y: 0, width: 1440, height: 900)] : frames
    }

    public func backingScaleFactor(for frame: CGRect) -> CGFloat {
        let screen = NSScreen.screens.max { lhs, rhs in
            let lArea = lhs.frame.intersection(frame)
            let rArea = rhs.frame.intersection(frame)
            let lVal = lArea.isNull ? 0 : lArea.width * lArea.height
            let rVal = rArea.isNull ? 0 : rArea.width * rArea.height
            return lVal < rVal
        }
        return screen?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
    }
}

/// Callbacks emitted by a floating pin panel back to `PinManager`.
@MainActor
public protocol PinPanelDelegate: AnyObject {
    func panelDidRequestUnpin(_ windowID: CGWindowID)
    func panelDidRequestFocusSource(_ windowID: CGWindowID)
    func panelDidChangeOpacity(_ windowID: CGWindowID, opacity: Double)
    func panelDidToggleClickThrough(_ windowID: CGWindowID)
    func panelDidToggleAllSpaces(_ windowID: CGWindowID)
    func panelDidToggleAspectLock(_ windowID: CGWindowID)
    func panelDidToggleWindowLevel(_ windowID: CGWindowID)
    func panelDidTogglePlacementMode(_ windowID: CGWindowID)
    func panelDidResizeOrMove(_ windowID: CGWindowID, appKitFrame: CGRect, userInitiatedMove: Bool)
}

/// Abstraction over a floating pinned panel UI so `PinManager` is cleanly testable.
@MainActor
public protocol PinPanelPresenting: AnyObject {
    var windowID: CGWindowID { get }
    var panelDelegate: PinPanelDelegate? { get set }

    func apply(state: PinnedWindowState)
    func renderFrame(_ frame: CapturedFrame)
    func show()
    func hideTemporarily()
    func revealFromTemporaryHide()
    func orderFront()
    func setFrame(_ appKitFrame: CGRect, animate: Bool)
    func closePanel()
}

/// Factory creating floating pin panels.
@MainActor
public protocol PinPanelFactory: AnyObject {
    func makePanel(initialState: PinnedWindowState) -> PinPanelPresenting
}

/// Central coordinator managing pinned windows, capture streams, floating panels, settings, and hotkeys.
@MainActor
public final class PinManager: ObservableObject {
    @Published public private(set) var pinnedWindows: [PinnedWindowState] = []
    @Published public private(set) var availableWindows: [WindowInfo] = []
    @Published public private(set) var permissions: PermissionStatus
    @Published public private(set) var settings: AppSettings
    @Published public var lastNotice: String?

    /// Invoked when the user triggers the interactive on-screen window picker.
    public var onRequestInteractivePicker: (@MainActor () -> Void)?

    private struct ActivePin {
        var state: PinnedWindowState
        let session: WindowCaptureSession
        let panel: PinPanelPresenting
        var startTask: Task<Void, Never>?
        var resizeDebounceTask: Task<Void, Never>?
    }

    private var activePins: [CGWindowID: ActivePin] = [:]
    private var orderedPinIDs: [CGWindowID] = []
    private var pendingStopTasks: [UUID: Task<Void, Never>] = [:]

    public static let defaultCaptureConfigDebounceNanoseconds: UInt64 = 120_000_000
    private static let screenRecordingRequiredNotice = "Screen Recording permission is required to pin windows. Grant access in System Settings."

    private let discovery: WindowDiscovering
    private let captureFactory: WindowCaptureSessionFactory
    private let panelFactory: PinPanelFactory
    private let focusService: WindowFocusing
    private let permissionChecker: PermissionChecking
    private let hotkeyManager: GlobalHotkeyManaging
    private let settingsStore: SettingsStore
    private let screenMetrics: ScreenMetricsProviding
    private let toastPresenter: FeedbackToastPresenting?
    internal let captureConfigDebounceNanoseconds: UInt64

    private var livenessTimer: Timer?
    private var focusPollTimer: Timer?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var isHotkeysSuspended = false
    private let enableSystemObservers: Bool

    public init(
        discovery: WindowDiscovering,
        captureFactory: WindowCaptureSessionFactory,
        panelFactory: PinPanelFactory,
        focusService: WindowFocusing,
        permissionChecker: PermissionChecking,
        hotkeyManager: GlobalHotkeyManaging,
        settingsStore: SettingsStore,
        screenMetrics: ScreenMetricsProviding = NSScreenMetricsProvider(),
        toastPresenter: FeedbackToastPresenting? = nil,
        captureConfigDebounceNanoseconds: UInt64 = PinManager.defaultCaptureConfigDebounceNanoseconds,
        enableSystemObservers: Bool = true
    ) {
        self.discovery = discovery
        self.captureFactory = captureFactory
        self.panelFactory = panelFactory
        self.focusService = focusService
        self.permissionChecker = permissionChecker
        self.hotkeyManager = hotkeyManager
        self.settingsStore = settingsStore
        self.screenMetrics = screenMetrics
        self.toastPresenter = toastPresenter
        self.captureConfigDebounceNanoseconds = captureConfigDebounceNanoseconds
        self.enableSystemObservers = enableSystemObservers

        let loadedSettings = settingsStore.load()
        self.settings = loadedSettings
        self.permissions = permissionChecker.currentStatus()

        hotkeyManager.onAction = { [weak self] action in
            self?.handleHotkeyAction(action)
        }
        hotkeyManager.register(hotkeys: loadedSettings.hotkeys)

        if enableSystemObservers {
            installWorkspaceObservers()
            startLivenessMonitoring()
        }
    }

    public func shutdown() {
        livenessTimer?.invalidate()
        livenessTimer = nil
        focusPollTimer?.invalidate()
        focusPollTimer = nil
        for observer in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        workspaceObservers.removeAll()
        hotkeyManager.unregisterAll()
        unpinAllInternal(announce: false)
        toastPresenter?.dismiss()
    }

    // MARK: - Discovery & Permissions

    public func refreshPermissions() {
        let updated = permissionChecker.currentStatus()
        if updated != permissions {
            permissions = updated
        }
        if updated.screenRecordingGranted && lastNotice == Self.screenRecordingRequiredNotice {
            lastNotice = nil
        }
    }

    public func refreshAvailableWindows() {
        availableWindows = discovery.listWindows(onScreenOnly: false)
    }

    public func requestScreenRecordingPermission() {
        _ = permissionChecker.requestScreenRecording()
        refreshPermissions()
    }

    public func requestAccessibilityPermission() {
        _ = permissionChecker.requestAccessibility()
        refreshPermissions()
    }

    public func openScreenRecordingSettings() {
        permissionChecker.openScreenRecordingSettings()
    }

    public func openAccessibilitySettings() {
        permissionChecker.openAccessibilitySettings()
    }

    // MARK: - Pin Lifecycle

    public func isPinned(_ windowID: CGWindowID) -> Bool {
        activePins[windowID] != nil
    }

    /// Pins a window so it always floats in front of other windows.
    /// If the window is already pinned, brings the pinned panel forward and reveals it.
    @discardableResult
    public func pin(window: WindowInfo, placementMode: PinPlacementMode? = nil) -> Bool {
        refreshPermissions()
        if !permissions.screenRecordingGranted {
            _ = permissionChecker.requestScreenRecording()
            refreshPermissions()
            guard permissions.screenRecordingGranted else {
                lastNotice = Self.screenRecordingRequiredNotice
                toastPresenter?.show(FeedbackToast(
                    symbolName: "exclamationmark.triangle.fill",
                    title: "Screen Recording Required",
                    subtitle: "Grant access in System Settings to pin windows",
                    style: .warning
                ))
                return false
            }
        }

        if var existing = activePins[window.windowID] {
            var needsCaptureUpdate = false
            if existing.state.isTemporarilyHiddenForSourceFocus {
                if existing.state.placementMode == .inPlace {
                    needsCaptureUpdate = syncInPlaceFrameForReveal(&existing, windowID: window.windowID)
                }
                existing.state.isTemporarilyHiddenForSourceFocus = false
                if existing.state.captureStatus == .pausedSourceFocused {
                    existing.state.captureStatus = .streaming
                }
                existing.panel.revealFromTemporaryHide()
                existing.panel.apply(state: existing.state)
                activePins[window.windowID] = existing
                syncPublishedPins()
                if needsCaptureUpdate {
                    scheduleCaptureConfigUpdate(
                        for: window.windowID,
                        size: existing.state.currentAppKitFrame.size,
                        sourceSize: existing.state.windowInfo.cgBounds.size,
                        frame: existing.state.currentAppKitFrame
                    )
                }
            }
            existing.panel.orderFront()
            lastNotice = nil
            toastPresenter?.show(FeedbackToast(
                symbolName: "pin.fill",
                title: "Already Pinned",
                subtitle: window.displayTitle
            ))
            return true
        }

        let mode = placementMode ?? settings.defaultPlacementMode
        let primaryHeight = screenMetrics.primaryScreenHeight
        let sourceAppKitFrame = WindowGeometry.cgRectToAppKit(window.cgBounds, primaryScreenHeight: primaryHeight)
        let targetVisibleScreen = WindowGeometry.bestScreenFrame(
            for: sourceAppKitFrame,
            screenFrames: screenMetrics.visibleScreenFrames
        ) ?? CGRect(x: 0, y: 0, width: 1440, height: 900)

        let initialFrame = WindowGeometry.initialPanelFrame(
            sourceCGBounds: window.cgBounds,
            mode: mode,
            primaryScreenHeight: primaryHeight,
            targetVisibleScreenFrame: targetVisibleScreen,
            existingPinCount: orderedPinIDs.count
        )

        let shouldAutoHide = (mode == .inPlace) && settings.autoHideInPlaceWhenSourceFocused
        let initiallyHiddenForSourceFocus = shouldAutoHide
            && isSourceWindowFrontmost(windowID: window.windowID, ownerPID: window.ownerPID)

        let state = PinnedWindowState(
            windowInfo: window,
            opacity: settings.defaultOpacity,
            isClickThrough: false,
            showOnAllSpaces: settings.defaultShowOnAllSpaces,
            lockAspectRatio: settings.defaultLockAspectRatio,
            placementMode: mode,
            windowLevel: settings.defaultWindowLevel,
            autoHideWhenSourceFocused: shouldAutoHide,
            isTemporarilyHiddenForSourceFocus: initiallyHiddenForSourceFocus,
            captureStatus: initiallyHiddenForSourceFocus ? .pausedSourceFocused : .starting,
            currentAppKitFrame: initialFrame
        )

        let panel = panelFactory.makePanel(initialState: state)
        panel.panelDelegate = self
        panel.apply(state: state)
        panel.setFrame(initialFrame, animate: false)
        if !initiallyHiddenForSourceFocus {
            panel.show()
        }

        let session = captureFactory.makeSession(for: window)
        let windowID = window.windowID

        session.onFrame = { [weak self] frame in
            guard let self, var pin = self.activePins[windowID] else { return }
            if !pin.state.isTemporarilyHiddenForSourceFocus,
               (pin.state.captureStatus == .sourceMinimizedOrHidden || pin.state.captureStatus == .starting) {
                pin.state.captureStatus = .streaming
                pin.panel.apply(state: pin.state)
                self.activePins[windowID] = pin
                self.syncPublishedPins()
            }
            pin.panel.renderFrame(frame)
        }
        session.onStatusChange = { [weak self] status in
            self?.updateCaptureStatus(status, for: windowID)
        }
        session.onStoppedUnexpectedly = { [weak self] _ in
            self?.handleStreamStoppedUnexpectedly(for: windowID)
        }

        activePins[windowID] = ActivePin(state: state, session: session, panel: panel)
        orderedPinIDs.append(windowID)
        lastNotice = initiallyHiddenForSourceFocus
            ? "Pinned \(window.displayTitle) — floats on top as soon as you switch windows."
            : nil
        syncPublishedPins()
        updateFocusPollTimerState()

        let toastSubtitle = initiallyHiddenForSourceFocus
            ? "Floats on top when you switch windows"
            : (mode == .pictureInPicture ? "Floating Picture-in-Picture" : "Pinned in Place")
        toastPresenter?.show(FeedbackToast(
            symbolName: "pin.fill",
            title: "Pinned \(window.displayTitle)",
            subtitle: toastSubtitle
        ))

        let scale = screenMetrics.backingScaleFactor(for: initialFrame)
        let streamConfig = CaptureStreamConfig(
            displaySize: initialFrame.size,
            sourceSize: window.cgBounds.size,
            backingScaleFactor: scale,
            frameRate: settings.captureFrameRate,
            showsCursor: settings.showCursorInCapture
        )

        let startTask = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled, self.activePins[windowID] != nil else { return }
            do {
                try await session.start(config: streamConfig)
            } catch {
                guard !Task.isCancelled, self.activePins[windowID] != nil else { return }
                self.lastNotice = error.localizedDescription
                self.updateCaptureStatus(.failed(error.localizedDescription), for: windowID)
                self.toastPresenter?.show(FeedbackToast(
                    symbolName: "exclamationmark.triangle.fill",
                    title: "Capture Failed",
                    subtitle: error.localizedDescription,
                    style: .warning
                ))
            }
        }
        activePins[windowID]?.startTask = startTask

        return true
    }

    /// Toggles pin state for the given window: unpins if already pinned, otherwise pins.
    public func togglePin(window: WindowInfo) {
        if isPinned(window.windowID) {
            unpin(windowID: window.windowID)
        } else {
            _ = pin(window: window)
        }
    }

    /// Pins or unpins the currently frontmost pinnable window.
    public func togglePinFrontmostWindow() {
        guard let frontmost = discovery.frontmostWindow() else {
            lastNotice = "No pinnable foreground window found."
            toastPresenter?.show(FeedbackToast(
                symbolName: "macwindow",
                title: "No Pinnable Window",
                subtitle: "Focus an app window and try again",
                style: .warning
            ))
            return
        }
        togglePin(window: frontmost)
    }

    /// Unpins a single window and cleanly tears down its capture stream and floating panel.
    public func unpin(windowID: CGWindowID) {
        unpinInternal(windowID: windowID, announce: true)
    }

    /// Unpins all currently pinned windows.
    public func unpinAll() {
        unpinAllInternal(announce: true)
    }

    private func unpinInternal(windowID: CGWindowID, announce: Bool) {
        guard let removed = activePins.removeValue(forKey: windowID) else { return }
        orderedPinIDs.removeAll { $0 == windowID }
        removed.startTask?.cancel()
        removed.resizeDebounceTask?.cancel()
        removed.panel.panelDelegate = nil
        removed.panel.closePanel()
        syncPublishedPins()
        updateFocusPollTimerState()

        if announce {
            toastPresenter?.show(FeedbackToast(
                symbolName: "pin.slash",
                title: "Unpinned \(removed.state.windowInfo.displayTitle)"
            ))
        }

        let stopID = UUID()
        let stopTask = Task { @MainActor [weak self] in
            await removed.session.stop()
            self?.pendingStopTasks.removeValue(forKey: stopID)
        }
        pendingStopTasks[stopID] = stopTask
    }

    private func unpinAllInternal(announce: Bool) {
        let ids = orderedPinIDs
        for id in ids {
            unpinInternal(windowID: id, announce: false)
        }
        if announce && !ids.isEmpty {
            let count = ids.count
            toastPresenter?.show(FeedbackToast(
                symbolName: "pin.slash.fill",
                title: count == 1 ? "Unpinned 1 Window" : "Unpinned \(count) Windows"
            ))
        }
    }

    // MARK: - Per-Pin Controls

    public func setOpacity(_ opacity: Double, for windowID: CGWindowID) {
        mutatePin(windowID) { state in
            state.opacity = PinnedWindowState.clampedOpacity(opacity)
        }
    }

    public func setClickThrough(_ enabled: Bool, for windowID: CGWindowID) {
        mutatePin(windowID) { state in
            state.isClickThrough = enabled
        }
    }

    public func toggleClickThrough(for windowID: CGWindowID) {
        guard let pin = activePins[windowID] else { return }
        let targetState = !pin.state.isClickThrough
        setClickThrough(targetState, for: windowID)
        toastPresenter?.show(FeedbackToast(
            symbolName: targetState ? "hand.raised.slash.fill" : "hand.tap.fill",
            title: targetState ? "Ghost Mode On" : "Ghost Mode Off",
            subtitle: pin.state.windowInfo.displayTitle,
            style: targetState ? .warning : .accent
        ))
    }

    /// Toggles click-through ("Ghost Mode") across all active pinned windows:
    /// if any window has click-through ON, turns it OFF for all; otherwise turns it ON for all.
    public func toggleClickThroughForAll() {
        guard !orderedPinIDs.isEmpty else {
            toastPresenter?.show(FeedbackToast(
                symbolName: "hand.raised.slash",
                title: "No Pinned Windows",
                subtitle: "Pin a window first to toggle Ghost Mode"
            ))
            return
        }
        let anyEnabled = orderedPinIDs.contains { activePins[$0]?.state.isClickThrough == true }
        let targetState = !anyEnabled
        for id in orderedPinIDs {
            setClickThrough(targetState, for: id)
        }
        toastPresenter?.show(FeedbackToast(
            symbolName: targetState ? "hand.raised.slash.fill" : "hand.tap.fill",
            title: targetState ? "Ghost Mode On" : "Ghost Mode Off",
            subtitle: targetState ? "Clicks pass through pinned windows" : "Pinned windows receive clicks",
            style: targetState ? .warning : .accent
        ))
    }

    public func setShowOnAllSpaces(_ enabled: Bool, for windowID: CGWindowID) {
        mutatePin(windowID) { state in
            state.showOnAllSpaces = enabled
        }
    }

    public func setLockAspectRatio(_ enabled: Bool, for windowID: CGWindowID) {
        mutatePin(windowID) { state in
            state.lockAspectRatio = enabled
        }
    }

    public func setWindowLevel(_ level: PinWindowLevel, for windowID: CGWindowID) {
        mutatePin(windowID) { state in
            state.windowLevel = level
        }
    }

    public func setPlacementMode(_ mode: PinPlacementMode, for windowID: CGWindowID) {
        guard var pin = activePins[windowID] else { return }
        let freshInfo = discovery.windowInfo(for: windowID) ?? pin.state.windowInfo
        let primaryHeight = screenMetrics.primaryScreenHeight
        let sourceAppKitFrame = WindowGeometry.cgRectToAppKit(freshInfo.cgBounds, primaryScreenHeight: primaryHeight)
        let targetVisibleScreen = WindowGeometry.bestScreenFrame(
            for: sourceAppKitFrame,
            screenFrames: screenMetrics.visibleScreenFrames
        ) ?? CGRect(x: 0, y: 0, width: 1440, height: 900)

        let newFrame = WindowGeometry.initialPanelFrame(
            sourceCGBounds: freshInfo.cgBounds,
            mode: mode,
            primaryScreenHeight: primaryHeight,
            targetVisibleScreenFrame: targetVisibleScreen,
            existingPinCount: 0
        )

        pin.state.windowInfo = freshInfo
        pin.state.placementMode = mode
        pin.state.autoHideWhenSourceFocused = (mode == .inPlace) && settings.autoHideInPlaceWhenSourceFocused
        pin.state.currentAppKitFrame = newFrame
        if mode == .pictureInPicture && pin.state.isTemporarilyHiddenForSourceFocus {
            pin.state.isTemporarilyHiddenForSourceFocus = false
            if pin.state.captureStatus == .pausedSourceFocused {
                pin.state.captureStatus = .streaming
            }
            pin.panel.revealFromTemporaryHide()
        }

        pin.panel.apply(state: pin.state)
        pin.panel.setFrame(newFrame, animate: true)
        activePins[windowID] = pin
        syncPublishedPins()
        updateFocusPollTimerState()
        scheduleCaptureConfigUpdate(for: windowID, size: newFrame.size, sourceSize: freshInfo.cgBounds.size, frame: newFrame)
    }

    /// Focuses and raises the original underlying window so the user can directly interact with it.
    public func focusSourceWindow(for windowID: CGWindowID) {
        guard var pin = activePins[windowID] else { return }
        let focused = focusService.focusWindow(pin.state.windowInfo)
        if !focused && discovery.windowInfo(for: windowID) == nil {
            unpinInternal(windowID: windowID, announce: false)
            return
        }
        // Temporarily hide in-place overlay so the user sees and interacts directly with the real window
        if focused && pin.state.autoHideWhenSourceFocused && !pin.state.isTemporarilyHiddenForSourceFocus {
            pin.state.isTemporarilyHiddenForSourceFocus = true
            pin.state.captureStatus = .pausedSourceFocused
            pin.panel.hideTemporarily()
            pin.panel.apply(state: pin.state)
            activePins[windowID] = pin
            syncPublishedPins()
        }
    }

    // MARK: - Settings & Hotkeys

    /// Temporarily suspends or resumes global Carbon hotkeys (e.g. while recording a new shortcut in Settings).
    public func setHotkeysSuspended(_ suspended: Bool) {
        guard isHotkeysSuspended != suspended else { return }
        isHotkeysSuspended = suspended
        if suspended {
            hotkeyManager.unregisterAll()
        } else {
            hotkeyManager.register(hotkeys: settings.hotkeys)
        }
    }

    /// Assigns a shortcut to `action`, automatically clearing any conflicting binding on another action.
    public func assignHotkey(_ shortcut: HotkeyShortcut?, for action: HotkeyAction) {
        var updated = settings
        if let shortcut {
            for (otherAction, existing) in updated.hotkeys where otherAction != action && existing == shortcut {
                updated.hotkeys[otherAction] = nil
            }
        }
        updated.hotkeys[action] = shortcut
        updateSettings(updated)
    }

    public func updateSettings(_ newSettings: AppSettings) {
        let sanitized = newSettings.sanitized()
        let hotkeysChanged = sanitized.hotkeys != settings.hotkeys
        let captureChanged = sanitized.captureFrameRate != settings.captureFrameRate
            || sanitized.showCursorInCapture != settings.showCursorInCapture
        let autoHideChanged = sanitized.autoHideInPlaceWhenSourceFocused != settings.autoHideInPlaceWhenSourceFocused

        settings = sanitized
        settingsStore.save(sanitized)

        if hotkeysChanged && !isHotkeysSuspended {
            hotkeyManager.register(hotkeys: sanitized.hotkeys)
        }

        if autoHideChanged {
            var pinsChanged = false
            var captureUpdatesNeeded: [(id: CGWindowID, frame: CGRect, sourceSize: CGSize)] = []
            for id in orderedPinIDs {
                guard var pin = activePins[id], pin.state.placementMode == .inPlace else { continue }
                pin.state.autoHideWhenSourceFocused = sanitized.autoHideInPlaceWhenSourceFocused
                if !sanitized.autoHideInPlaceWhenSourceFocused && pin.state.isTemporarilyHiddenForSourceFocus {
                    let needsUpdate = syncInPlaceFrameForReveal(&pin, windowID: id)
                    pin.state.isTemporarilyHiddenForSourceFocus = false
                    if pin.state.captureStatus == .pausedSourceFocused {
                        pin.state.captureStatus = .streaming
                    }
                    pin.panel.revealFromTemporaryHide()
                    if needsUpdate {
                        captureUpdatesNeeded.append((id, pin.state.currentAppKitFrame, pin.state.windowInfo.cgBounds.size))
                    }
                }
                pin.panel.apply(state: pin.state)
                activePins[id] = pin
                pinsChanged = true
            }
            if pinsChanged {
                syncPublishedPins()
                updateFocusPollTimerState()
            }
            for item in captureUpdatesNeeded {
                scheduleCaptureConfigUpdate(
                    for: item.id,
                    size: item.frame.size,
                    sourceSize: item.sourceSize,
                    frame: item.frame
                )
            }
            if sanitized.autoHideInPlaceWhenSourceFocused {
                reconcileInPlaceFocus()
            }
        }

        if captureChanged {
            for id in orderedPinIDs {
                guard let pin = activePins[id] else { continue }
                scheduleCaptureConfigUpdate(
                    for: id,
                    size: pin.state.currentAppKitFrame.size,
                    sourceSize: pin.state.windowInfo.cgBounds.size,
                    frame: pin.state.currentAppKitFrame
                )
            }
        }
    }

    public func resetHotkeysToDefaults() {
        var updated = settings
        updated.hotkeys = AppSettings.defaultHotkeys
        updateSettings(updated)
    }

    // MARK: - Hotkey & System Event Handling

    public func handleHotkeyAction(_ action: HotkeyAction) {
        switch action {
        case .pinActiveWindow:
            togglePinFrontmostWindow()
        case .pickWindowOnScreen:
            onRequestInteractivePicker?()
        case .toggleClickThrough:
            toggleClickThroughForAll()
        case .unpinAllWindows:
            if orderedPinIDs.isEmpty {
                toastPresenter?.show(FeedbackToast(
                    symbolName: "pin.slash",
                    title: "No Pinned Windows"
                ))
            } else {
                unpinAll()
            }
        }
    }

    /// Queries the currently active application and reconciles `.inPlace` auto-hide visibility
    /// (catches same-app window switches like `⌘\`` or clicking another window of the same app).
    public func reconcileInPlaceFocus() {
        guard let activePID = focusService.activeApplicationPID() else { return }
        handleActiveApplicationChanged(activePID: activePID)
    }

    /// Called when another application or window becomes active in macOS.
    /// Manages seamless auto-hide/reappear for `.inPlace` pinned windows.
    public func handleActiveApplicationChanged(activePID: pid_t) {
        var changed = false
        let frontWindowForActiveApp = discovery
            .listWindows(onScreenOnly: true)
            .first(where: { $0.ownerPID == activePID })

        for id in orderedPinIDs {
            guard var pin = activePins[id] else { continue }
            guard pin.state.autoHideWhenSourceFocused else { continue }

            let sourceWindowIsFrontmost = (activePID == pin.state.windowInfo.ownerPID)
                && (frontWindowForActiveApp?.windowID == id)

            if sourceWindowIsFrontmost {
                if !pin.state.isTemporarilyHiddenForSourceFocus {
                    pin.state.isTemporarilyHiddenForSourceFocus = true
                    if pin.state.captureStatus == .streaming {
                        pin.state.captureStatus = .pausedSourceFocused
                    }
                    pin.panel.hideTemporarily()
                    pin.panel.apply(state: pin.state)
                    activePins[id] = pin
                    changed = true
                }
            } else {
                if pin.state.isTemporarilyHiddenForSourceFocus {
                    // Sync panel frame & metadata to any move/resize/title change on the real window!
                    let needsCaptureUpdate = syncInPlaceFrameForReveal(&pin, windowID: id)
                    pin.state.isTemporarilyHiddenForSourceFocus = false
                    if pin.state.captureStatus == .pausedSourceFocused {
                        pin.state.captureStatus = .streaming
                    }
                    pin.panel.revealFromTemporaryHide()
                    pin.panel.apply(state: pin.state)
                    activePins[id] = pin
                    changed = true

                    if needsCaptureUpdate {
                        scheduleCaptureConfigUpdate(
                            for: id,
                            size: pin.state.currentAppKitFrame.size,
                            sourceSize: pin.state.windowInfo.cgBounds.size,
                            frame: pin.state.currentAppKitFrame
                        )
                    }
                }
            }
        }

        if changed {
            syncPublishedPins()
        }
    }

    /// Called when an application terminates so any pins belonging to it are cleaned up immediately.
    public func handleApplicationTerminated(pid: pid_t) {
        let toRemove = orderedPinIDs.filter { activePins[$0]?.state.windowInfo.ownerPID == pid }
        for id in toRemove {
            unpinInternal(windowID: id, announce: false)
        }
    }

    /// Polls window existence, metadata, and resize updates for active pins; unpins closed windows cleanly.
    public func checkPinnedWindowsLiveness() {
        let ids = orderedPinIDs
        var metadataChanged = false

        for id in ids {
            guard let existing = discovery.windowInfo(for: id) else {
                unpinInternal(windowID: id, announce: false)
                continue
            }
            guard var pin = activePins[id] else { continue }

            // If window exists with tiny/zero size (e.g. minimized state on some apps), mark status
            if existing.cgBounds.width < 10 || existing.cgBounds.height < 10 {
                if pin.state.captureStatus != .sourceMinimizedOrHidden {
                    updateCaptureStatus(.sourceMinimizedOrHidden, for: id)
                }
                continue
            }

            // Recover automatically if the window was previously marked minimized and now has healthy bounds
            var stateUpdated = false
            if pin.state.captureStatus == .sourceMinimizedOrHidden {
                pin.state.captureStatus = pin.state.isTemporarilyHiddenForSourceFocus ? .pausedSourceFocused : .streaming
                stateUpdated = true
            }

            let titleChanged = existing.title != pin.state.windowInfo.title
            let boundsChanged = existing.cgBounds != pin.state.windowInfo.cgBounds
            let sourceSizeChanged = abs(existing.cgBounds.width - pin.state.windowInfo.cgBounds.width) > 2
                || abs(existing.cgBounds.height - pin.state.windowInfo.cgBounds.height) > 2
            let previousFrame = pin.state.currentAppKitFrame
            let previousPanelSize = previousFrame.size

            if titleChanged || sourceSizeChanged || boundsChanged {
                pin.state.windowInfo = existing
                stateUpdated = true
            }

            var panelFrameChanged = false
            if boundsChanged,
               pin.state.placementMode == .inPlace,
               !pin.state.isTemporarilyHiddenForSourceFocus,
               existing.cgBounds.width >= WindowDiscoveryFilter.minimumWindowDimension,
               existing.cgBounds.height >= WindowDiscoveryFilter.minimumWindowDimension {
                let updatedFrame = clampedInPlaceFrame(for: existing.cgBounds)
                if updatedFrame != pin.state.currentAppKitFrame {
                    pin.state.currentAppKitFrame = updatedFrame
                    panelFrameChanged = true
                    stateUpdated = true
                }
            }

            if stateUpdated {
                pin.panel.apply(state: pin.state)
                if panelFrameChanged {
                    pin.panel.setFrame(pin.state.currentAppKitFrame, animate: false)
                }
                activePins[id] = pin
                metadataChanged = true
            }

            let panelSizeChanged = abs(pin.state.currentAppKitFrame.width - previousPanelSize.width) > 2
                || abs(pin.state.currentAppKitFrame.height - previousPanelSize.height) > 2
            let scaleChanged = panelFrameChanged
                && screenMetrics.backingScaleFactor(for: previousFrame) != screenMetrics.backingScaleFactor(for: pin.state.currentAppKitFrame)
            if sourceSizeChanged || panelSizeChanged || scaleChanged {
                scheduleCaptureConfigUpdate(
                    for: id,
                    size: pin.state.currentAppKitFrame.size,
                    sourceSize: existing.cgBounds.size,
                    frame: pin.state.currentAppKitFrame
                )
            }
        }

        if metadataChanged {
            syncPublishedPins()
        }
    }

    // MARK: - Private Helpers

    /// Syncs a hidden `.inPlace` pin's frame & metadata to the source window's latest bounds before revealing.
    /// Returns `true` if capture stream configuration should be refreshed due to size or display scale changes.
    private func syncInPlaceFrameForReveal(_ pin: inout ActivePin, windowID: CGWindowID) -> Bool {
        let latest = discovery.windowInfo(for: windowID) ?? pin.state.windowInfo
        guard latest.cgBounds.width >= WindowDiscoveryFilter.minimumWindowDimension,
              latest.cgBounds.height >= WindowDiscoveryFilter.minimumWindowDimension else {
            return false
        }
        let sourceSizeChanged = abs(latest.cgBounds.width - pin.state.windowInfo.cgBounds.width) > 2
            || abs(latest.cgBounds.height - pin.state.windowInfo.cgBounds.height) > 2
        let previousFrame = pin.state.currentAppKitFrame
        pin.state.windowInfo = latest
        let updatedFrame = clampedInPlaceFrame(for: latest.cgBounds)
        let panelSizeChanged = abs(updatedFrame.width - previousFrame.width) > 2
            || abs(updatedFrame.height - previousFrame.height) > 2
        let scaleChanged = screenMetrics.backingScaleFactor(for: previousFrame)
            != screenMetrics.backingScaleFactor(for: updatedFrame)
        pin.state.currentAppKitFrame = updatedFrame
        pin.panel.setFrame(updatedFrame, animate: false)
        return sourceSizeChanged || panelSizeChanged || scaleChanged
    }

    private func clampedInPlaceFrame(for cgBounds: CGRect) -> CGRect {
        let primaryHeight = screenMetrics.primaryScreenHeight
        let sourceAppKitFrame = WindowGeometry.cgRectToAppKit(cgBounds, primaryScreenHeight: primaryHeight)
        let targetVisibleScreen = WindowGeometry.bestScreenFrame(
            for: sourceAppKitFrame,
            screenFrames: screenMetrics.visibleScreenFrames
        ) ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        return WindowGeometry.initialPanelFrame(
            sourceCGBounds: cgBounds,
            mode: .inPlace,
            primaryScreenHeight: primaryHeight,
            targetVisibleScreenFrame: targetVisibleScreen,
            existingPinCount: 0
        )
    }

    private func isSourceWindowFrontmost(windowID: CGWindowID, ownerPID: pid_t) -> Bool {
        guard let activePID = focusService.activeApplicationPID(), activePID == ownerPID else {
            return false
        }
        let frontWindowForApp = discovery
            .listWindows(onScreenOnly: true)
            .first(where: { $0.ownerPID == activePID })
        return frontWindowForApp?.windowID == windowID
    }

    private func mutatePin(_ windowID: CGWindowID, transform: (inout PinnedWindowState) -> Void) {
        guard var pin = activePins[windowID] else { return }
        transform(&pin.state)
        pin.panel.apply(state: pin.state)
        activePins[windowID] = pin
        syncPublishedPins()
    }

    private func updateCaptureStatus(_ status: PinCaptureStatus, for windowID: CGWindowID) {
        guard var pin = activePins[windowID] else { return }
        if pin.state.isTemporarilyHiddenForSourceFocus && status == .streaming {
            return
        }
        pin.state.captureStatus = status
        pin.panel.apply(state: pin.state)
        activePins[windowID] = pin
        syncPublishedPins()
    }

    private func handleStreamStoppedUnexpectedly(for windowID: CGWindowID) {
        // If the source window no longer exists, unpin cleanly.
        if discovery.windowInfo(for: windowID) == nil {
            unpinInternal(windowID: windowID, announce: false)
        }
    }

    internal func waitForPendingCaptureConfigUpdates() async {
        let tasks = activePins.values.compactMap(\.resizeDebounceTask)
        for task in tasks {
            await task.value
        }
    }

    internal func waitForPendingLifecycleTasks() async {
        let startTasks = activePins.values.compactMap(\.startTask)
        for task in startTasks {
            await task.value
        }
        let stopTasks = Array(pendingStopTasks.values)
        for task in stopTasks {
            await task.value
        }
    }

    private func scheduleCaptureConfigUpdate(
        for windowID: CGWindowID,
        size: CGSize,
        sourceSize: CGSize,
        frame: CGRect
    ) {
        guard var pin = activePins[windowID] else { return }
        pin.resizeDebounceTask?.cancel()

        let scale = screenMetrics.backingScaleFactor(for: frame)
        let config = CaptureStreamConfig(
            displaySize: size,
            sourceSize: sourceSize,
            backingScaleFactor: scale,
            frameRate: settings.captureFrameRate,
            showsCursor: settings.showCursorInCapture
        )

        let session = pin.session
        let debounce = captureConfigDebounceNanoseconds
        pin.resizeDebounceTask = Task { @MainActor in
            if debounce > 0 {
                try? await Task.sleep(nanoseconds: debounce)
            }
            guard !Task.isCancelled else { return }
            await session.updateConfiguration(config)
        }
        activePins[windowID] = pin
    }

    private func syncPublishedPins() {
        pinnedWindows = orderedPinIDs.compactMap { activePins[$0]?.state }
    }

    private func updateFocusPollTimerState() {
        guard enableSystemObservers else { return }
        let needsFastFocusPoll = orderedPinIDs.contains { activePins[$0]?.state.autoHideWhenSourceFocused == true }
        if needsFastFocusPoll {
            if focusPollTimer == nil {
                focusPollTimer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: true) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.reconcileInPlaceFocus()
                    }
                }
            }
        } else {
            focusPollTimer?.invalidate()
            focusPollTimer = nil
        }
    }

    private func installWorkspaceObservers() {
        let nc = NSWorkspace.shared.notificationCenter

        let activateObs = nc.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                return
            }
            let pid = app.processIdentifier
            Task { @MainActor [weak self] in
                self?.handleActiveApplicationChanged(activePID: pid)
            }
        }

        let hideObs = nc.addObserver(
            forName: NSWorkspace.didHideApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.reconcileInPlaceFocus()
            }
        }

        let unhideObs = nc.addObserver(
            forName: NSWorkspace.didUnhideApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.reconcileInPlaceFocus()
            }
        }

        let terminateObs = nc.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                return
            }
            let pid = app.processIdentifier
            Task { @MainActor [weak self] in
                self?.handleApplicationTerminated(pid: pid)
            }
        }

        workspaceObservers = [activateObs, hideObs, unhideObs, terminateObs]
    }

    private func startLivenessMonitoring() {
        livenessTimer?.invalidate()
        livenessTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.checkPinnedWindowsLiveness()
            }
        }
    }
}

// MARK: - PinPanelDelegate

extension PinManager: PinPanelDelegate {
    public func panelDidRequestUnpin(_ windowID: CGWindowID) {
        unpin(windowID: windowID)
    }

    public func panelDidRequestFocusSource(_ windowID: CGWindowID) {
        focusSourceWindow(for: windowID)
    }

    public func panelDidChangeOpacity(_ windowID: CGWindowID, opacity: Double) {
        setOpacity(opacity, for: windowID)
    }

    public func panelDidToggleClickThrough(_ windowID: CGWindowID) {
        toggleClickThrough(for: windowID)
    }

    public func panelDidToggleAllSpaces(_ windowID: CGWindowID) {
        guard let current = activePins[windowID]?.state.showOnAllSpaces else { return }
        setShowOnAllSpaces(!current, for: windowID)
    }

    public func panelDidToggleAspectLock(_ windowID: CGWindowID) {
        guard let current = activePins[windowID]?.state.lockAspectRatio else { return }
        setLockAspectRatio(!current, for: windowID)
    }

    public func panelDidToggleWindowLevel(_ windowID: CGWindowID) {
        guard let current = activePins[windowID]?.state.windowLevel else { return }
        setWindowLevel(current == .floating ? .aboveAll : .floating, for: windowID)
    }

    public func panelDidTogglePlacementMode(_ windowID: CGWindowID) {
        guard let current = activePins[windowID]?.state.placementMode else { return }
        setPlacementMode(current == .inPlace ? .pictureInPicture : .inPlace, for: windowID)
    }

    public func panelDidResizeOrMove(_ windowID: CGWindowID, appKitFrame: CGRect, userInitiatedMove: Bool) {
        guard var pin = activePins[windowID] else { return }
        let sizeChanged = abs(pin.state.currentAppKitFrame.width - appKitFrame.width) > 2
            || abs(pin.state.currentAppKitFrame.height - appKitFrame.height) > 2
        let originMoved = abs(pin.state.currentAppKitFrame.origin.x - appKitFrame.origin.x) > 3
            || abs(pin.state.currentAppKitFrame.origin.y - appKitFrame.origin.y) > 3
        pin.state.currentAppKitFrame = appKitFrame

        // If user manually drags an in-place panel elsewhere, switch it to floating PiP so auto-hide doesn't fight them.
        if userInitiatedMove && originMoved && pin.state.placementMode == .inPlace {
            pin.state.placementMode = .pictureInPicture
            pin.state.autoHideWhenSourceFocused = false
            pin.panel.apply(state: pin.state)
            updateFocusPollTimerState()
        }

        activePins[windowID] = pin
        syncPublishedPins()

        if sizeChanged {
            scheduleCaptureConfigUpdate(
                for: windowID,
                size: appKitFrame.size,
                sourceSize: pin.state.windowInfo.cgBounds.size,
                frame: appKitFrame
            )
        }
    }
}
