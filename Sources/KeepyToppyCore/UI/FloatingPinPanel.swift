import AppKit
import CoreGraphics

/// Borderless, resizable, non-activating floating `NSPanel` that stays in front of other windows.
@MainActor
public final class FloatingPinPanel: NSPanel, PinPanelPresenting, NSWindowDelegate {
    public let windowID: CGWindowID
    public weak var panelDelegate: PinPanelDelegate? {
        didSet { surfaceView.panelDelegate = panelDelegate }
    }

    private let surfaceView: PinSurfaceView
    private var currentState: PinnedWindowState
    private var isProgrammaticFrameChange = false

    public init(initialState: PinnedWindowState) {
        self.windowID = initialState.windowInfo.windowID
        self.currentState = initialState
        self.surfaceView = PinSurfaceView(initialState: initialState)

        super.init(
            contentRect: initialState.currentAppKitFrame,
            styleMask: [.borderless, .resizable, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        self.delegate = self
        self.contentView = surfaceView
        self.isFloatingPanel = true
        self.hidesOnDeactivate = false
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = true
        // Dragging is initiated explicitly in PinSurfaceView.mouseDown via performDrag(with:)
        // so double-click-to-focus is never intercepted by AppKit background-move handling.
        self.isMovableByWindowBackground = false
        self.isReleasedWhenClosed = false
        self.minSize = WindowGeometry.minimumPanelSize
        self.title = initialState.windowInfo.fullLabel
        self.titleVisibility = .hidden
        self.titlebarAppearsTransparent = true

        apply(state: initialState)
    }

    public override var canBecomeKey: Bool { true }
    public override var canBecomeMain: Bool { false }

    // MARK: - PinPanelPresenting

    public func apply(state: PinnedWindowState) {
        currentState = state
        alphaValue = CGFloat(state.opacity)
        ignoresMouseEvents = state.isClickThrough

        switch state.windowLevel {
        case .floating:
            level = .floating
        case .aboveAll:
            level = .statusBar
        }

        if state.showOnAllSpaces {
            collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        } else {
            collectionBehavior = [.fullScreenAuxiliary]
        }

        if state.lockAspectRatio {
            let sourceSize = state.windowInfo.cgBounds.size
            if sourceSize.width > 0, sourceSize.height > 0 {
                aspectRatio = sourceSize
            }
        } else {
            resizeIncrements = NSSize(width: 1, height: 1)
        }

        surfaceView.apply(state: state)
    }

    public func renderFrame(_ frame: CapturedFrame) {
        surfaceView.renderFrame(frame)
    }

    public func show() {
        orderFrontRegardless()
    }

    public func hideTemporarily() {
        orderOut(nil)
    }

    public func revealFromTemporaryHide() {
        orderFrontRegardless()
    }

    public func orderFront() {
        orderFrontRegardless()
    }

    public func setFrame(_ appKitFrame: CGRect, animate: Bool) {
        isProgrammaticFrameChange = true
        setFrame(appKitFrame, display: true, animate: animate)
        isProgrammaticFrameChange = false
    }

    public func closePanel() {
        delegate = nil
        orderOut(nil)
        close()
    }

    // MARK: - NSWindowDelegate

    public func windowDidResize(_ notification: Notification) {
        guard !isProgrammaticFrameChange else { return }
        panelDelegate?.panelDidResizeOrMove(windowID, appKitFrame: frame, userInitiatedMove: false)
    }

    public func windowDidMove(_ notification: Notification) {
        guard !isProgrammaticFrameChange else { return }
        panelDelegate?.panelDidResizeOrMove(windowID, appKitFrame: frame, userInitiatedMove: true)
    }
}

/// Live AppKit panel factory.
@MainActor
public final class AppKitPinPanelFactory: PinPanelFactory {
    public init() {}

    public func makePanel(initialState: PinnedWindowState) -> PinPanelPresenting {
        FloatingPinPanel(initialState: initialState)
    }
}
