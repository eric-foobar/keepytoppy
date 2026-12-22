import AppKit
import CoreGraphics

/// Interactive full-screen overlay that highlights whatever window is under the mouse cursor
/// across all displays and lets the user click to pin it (or press Esc / right-click to cancel).
@MainActor
public final class WindowPickerOverlayController {
    private let discovery: WindowDiscovering
    private let screenMetrics: ScreenMetricsProviding

    private var overlayPanels: [PickerOverlayPanel] = []
    private var cachedWindows: [WindowInfo] = []
    private var hoveredWindow: WindowInfo?
    private var onPick: (@MainActor (WindowInfo) -> Void)?
    private var keyMonitor: Any?
    private var mouseMoveMonitor: Any?
    private var resignActiveObserver: NSObjectProtocol?

    public var isActive: Bool { !overlayPanels.isEmpty }

    public init(
        discovery: WindowDiscovering,
        screenMetrics: ScreenMetricsProviding = NSScreenMetricsProvider()
    ) {
        self.discovery = discovery
        self.screenMetrics = screenMetrics
    }

    public func beginPicking(onPick: @escaping @MainActor (WindowInfo) -> Void) {
        cancel()

        self.onPick = onPick
        self.cachedWindows = discovery.listWindows(onScreenOnly: true)
        self.hoveredWindow = nil

        let screens = NSScreen.screens
        guard !screens.isEmpty else { return }

        for screen in screens {
            let panel = PickerOverlayPanel(
                screen: screen,
                showInstructionBanner: true,
                onMouseMoved: { [weak self] globalAppKitPoint in
                    self?.updateHover(atAppKitPoint: globalAppKitPoint)
                },
                onMouseClicked: { [weak self] globalAppKitPoint in
                    self?.commitSelection(atAppKitPoint: globalAppKitPoint)
                },
                onCancel: { [weak self] in
                    self?.cancel()
                }
            )
            panel.orderFrontRegardless()
            overlayPanels.append(panel)
        }

        // Activate our overlay so Escape works reliably
        NSApp.activate()
        overlayPanels.first?.makeKeyAndOrderFront(nil)

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { // Escape
                self?.cancel()
                return nil
            }
            return event
        }

        mouseMoveMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved]) { [weak self] _ in
            let loc = NSEvent.mouseLocation
            Task { @MainActor [weak self] in
                self?.updateHover(atAppKitPoint: loc)
            }
        }

        resignActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.cancel()
            }
        }

        NSCursor.crosshair.push()
        updateHover(atAppKitPoint: NSEvent.mouseLocation)
    }

    public func cancel() {
        if let observer = resignActiveObserver {
            NotificationCenter.default.removeObserver(observer)
            resignActiveObserver = nil
        }
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        if let monitor = mouseMoveMonitor {
            NSEvent.removeMonitor(monitor)
            mouseMoveMonitor = nil
        }
        if !overlayPanels.isEmpty {
            NSCursor.pop()
        }
        for panel in overlayPanels {
            panel.orderOut(nil)
            panel.close()
        }
        overlayPanels.removeAll()
        cachedWindows.removeAll()
        hoveredWindow = nil
        onPick = nil
    }

    private func updateHover(atAppKitPoint appKitPoint: CGPoint) {
        let primaryHeight = screenMetrics.primaryScreenHeight
        let cgPoint = WindowGeometry.appKitPointToCG(appKitPoint, primaryScreenHeight: primaryHeight)
        let match = WindowDiscoveryFilter.topmostWindow(at: cgPoint, in: cachedWindows)
        guard match?.windowID != hoveredWindow?.windowID else { return }
        hoveredWindow = match

        let highlightAppKitRect: CGRect? = match.map {
            WindowGeometry.cgRectToAppKit($0.cgBounds, primaryScreenHeight: primaryHeight)
        }

        for panel in overlayPanels {
            panel.updateHighlight(window: match, globalAppKitRect: highlightAppKitRect)
        }
    }

    private func commitSelection(atAppKitPoint appKitPoint: CGPoint) {
        updateHover(atAppKitPoint: appKitPoint)
        let picked = hoveredWindow
        let callback = onPick
        cancel()
        if let picked {
            callback?(picked)
        }
    }
}

/// Borderless full-screen panel for a single display during interactive window picking.
@MainActor
private final class PickerOverlayPanel: NSPanel {
    private let overlayView: PickerOverlayView

    init(
        screen: NSScreen,
        showInstructionBanner: Bool,
        onMouseMoved: @escaping @MainActor (CGPoint) -> Void,
        onMouseClicked: @escaping @MainActor (CGPoint) -> Void,
        onCancel: @escaping @MainActor () -> Void
    ) {
        self.overlayView = PickerOverlayView(
            screenFrame: screen.frame,
            showInstructionBanner: showInstructionBanner,
            onMouseMoved: onMouseMoved,
            onMouseClicked: onMouseClicked,
            onCancel: onCancel
        )

        super.init(
            contentRect: screen.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )

        self.contentView = overlayView
        self.level = .screenSaver
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = false
        self.ignoresMouseEvents = false
        self.acceptsMouseMovedEvents = true
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        self.isReleasedWhenClosed = false
        self.setFrame(screen.frame, display: true)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    func updateHighlight(window: WindowInfo?, globalAppKitRect: CGRect?) {
        overlayView.updateHighlight(window: window, globalAppKitRect: globalAppKitRect)
    }
}

/// Custom drawing view showing the dimmed backdrop, window cutout highlight, and info badge.
@MainActor
private final class PickerOverlayView: NSView {
    private let screenFrame: CGRect
    private let showInstructionBanner: Bool
    private let onMouseMoved: @MainActor (CGPoint) -> Void
    private let onMouseClicked: @MainActor (CGPoint) -> Void
    private let onCancel: @MainActor () -> Void

    private var highlightedWindow: WindowInfo?
    private var localHighlightRect: CGRect?
    private var trackingArea: NSTrackingArea?

    init(
        screenFrame: CGRect,
        showInstructionBanner: Bool,
        onMouseMoved: @escaping @MainActor (CGPoint) -> Void,
        onMouseClicked: @escaping @MainActor (CGPoint) -> Void,
        onCancel: @escaping @MainActor () -> Void
    ) {
        self.screenFrame = screenFrame
        self.showInstructionBanner = showInstructionBanner
        self.onMouseMoved = onMouseMoved
        self.onMouseClicked = onMouseClicked
        self.onCancel = onCancel
        super.init(frame: CGRect(origin: .zero, size: screenFrame.size))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        onMouseMoved(NSEvent.mouseLocation)
    }

    override func mouseDown(with event: NSEvent) {
        onMouseClicked(NSEvent.mouseLocation)
    }

    override func rightMouseDown(with event: NSEvent) {
        onCancel()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            onCancel()
        }
    }

    func updateHighlight(window: WindowInfo?, globalAppKitRect: CGRect?) {
        highlightedWindow = window
        if let globalRect = globalAppKitRect {
            let local = CGRect(
                x: globalRect.origin.x - screenFrame.origin.x,
                y: globalRect.origin.y - screenFrame.origin.y,
                width: globalRect.width,
                height: globalRect.height
            )
            localHighlightRect = local.intersects(bounds) ? local : nil
        } else {
            localHighlightRect = nil
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        // Subtle dimmed overlay across the screen
        NSColor.black.withAlphaComponent(0.28).setFill()
        bounds.fill()

        if let rect = localHighlightRect, let window = highlightedWindow {
            // Bright tinted highlight for the hovered window
            let highlightPath = NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10)
            NSColor.controlAccentColor.withAlphaComponent(0.18).setFill()
            highlightPath.fill()

            NSColor.controlAccentColor.setStroke()
            highlightPath.lineWidth = 3.5
            highlightPath.stroke()

            // Floating label badge centered in the highlighted window
            drawWindowBadge(for: window, in: rect)
        }

        if showInstructionBanner {
            drawInstructionPill()
        }
    }

    private func drawWindowBadge(for window: WindowInfo, in rect: CGRect) {
        let label = window.fullLabel
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: NSColor.white,
            .paragraphStyle: paragraph
        ]
        let text = NSAttributedString(string: label, attributes: attrs)
        let textSize = text.size()
        let availableBoundsW = max(120, bounds.width - 32)
        let preferredMaxW = min(availableBoundsW, max(160, rect.width - 24))
        let pillWidth = min(max(textSize.width + 28, 120), preferredMaxW)
        let pillSize = CGSize(width: pillWidth, height: 34)
        let maxX = max(16, bounds.width - pillSize.width - 16)
        let maxY = max(16, bounds.height - pillSize.height - 16)
        let pillOrigin = CGPoint(
            x: min(max(rect.midX - pillSize.width / 2, 16), maxX),
            y: min(max(rect.midY - pillSize.height / 2, 16), maxY)
        )
        let pillRect = CGRect(origin: pillOrigin, size: pillSize)
        let pillPath = NSBezierPath(roundedRect: pillRect, xRadius: 10, yRadius: 10)
        NSColor.black.withAlphaComponent(0.82).setFill()
        pillPath.fill()

        NSColor.white.withAlphaComponent(0.2).setStroke()
        pillPath.lineWidth = 1
        pillPath.stroke()

        let textRect = CGRect(
            x: pillRect.minX + 14,
            y: pillRect.midY - textSize.height / 2,
            width: max(0, pillRect.width - 28),
            height: textSize.height
        )
        text.draw(in: textRect)
    }

    private func drawInstructionPill() {
        let message = "Click any window to pin on top  •  Press Esc or Right-Click to cancel"
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium),
            .foregroundColor: NSColor.white
        ]
        let text = NSAttributedString(string: message, attributes: attrs)
        let textSize = text.size()
        let pillSize = CGSize(width: textSize.width + 32, height: 36)
        let pillRect = CGRect(
            x: (bounds.width - pillSize.width) / 2,
            y: bounds.height - pillSize.height - 56,
            width: pillSize.width,
            height: pillSize.height
        )

        let path = NSBezierPath(roundedRect: pillRect, xRadius: 18, yRadius: 18)
        NSColor.black.withAlphaComponent(0.84).setFill()
        path.fill()

        NSColor.white.withAlphaComponent(0.22).setStroke()
        path.lineWidth = 1
        path.stroke()

        let textRect = CGRect(
            x: pillRect.minX + 16,
            y: pillRect.midY - textSize.height / 2,
            width: textSize.width,
            height: textSize.height
        )
        text.draw(in: textRect)
    }
}
