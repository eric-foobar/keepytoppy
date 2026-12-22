import AppKit
import CoreGraphics
import QuartzCore

/// Renders the live zero-copy `IOSurface` capture of a pinned window along with a sleek
/// hover-activated floating toolbar and status overlays.
@MainActor
public final class PinSurfaceView: NSView {
    public weak var panelDelegate: PinPanelDelegate?

    private var state: PinnedWindowState
    private let videoHostView = NSView()
    private let videoLayer = CALayer()
    private let borderLayer = CALayer()

    private let toolbarContainer = NSVisualEffectView()
    private let toolbarStack = NSStackView()
    private let appIconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let toolbarSpacer = NSView()
    private let focusButton = NSButton()
    private let modeButton = NSButton()
    private let ghostButton = NSButton()
    private let spacesButton = NSButton()
    private let opacitySlider = NSSlider()
    private let closeButton = NSButton()

    private let statusBackdrop = NSVisualEffectView()
    private let statusLabel = NSTextField(labelWithString: "")
    private let statusSubLabel = NSTextField(labelWithString: "")

    private let ghostBadge = NSVisualEffectView()
    private let ghostBadgeLabel = NSTextField(labelWithString: "Ghost Mode (Click-Through)")

    private var trackingArea: NSTrackingArea?
    private var isHovered = false
    private var hasRenderedFrame = false

    public init(initialState: PinnedWindowState) {
        self.state = initialState
        super.init(frame: .zero)
        setupViewHierarchy()
        apply(state: initialState)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    public override var mouseDownCanMoveWindow: Bool { false }

    public override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateCompactToolbarLayout(forWidth: newSize.width)
    }

    public override func layout() {
        updateCompactToolbarLayout(forWidth: bounds.width)
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        videoLayer.frame = videoHostView.bounds
        borderLayer.frame = bounds
        CATransaction.commit()
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    public override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        isHovered = true
        updateToolbarVisibility(animated: true)
    }

    public override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        isHovered = false
        updateToolbarVisibility(animated: true)
    }

    public override func mouseDown(with event: NSEvent) {
        let localPoint = convert(event.locationInWindow, from: nil)
        let inVisibleToolbar = toolbarContainer.alphaValue > 0.05 && toolbarContainer.frame.contains(localPoint)

        if event.clickCount == 2 && !inVisibleToolbar {
            panelDelegate?.panelDidRequestFocusSource(state.windowInfo.windowID)
            return
        }

        // Start native window drag on single-click outside interactive controls
        window?.performDrag(with: event)
    }

    public override func rightMouseDown(with event: NSEvent) {
        let menu = buildContextMenu()
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    // MARK: - Public Updates

    public func renderFrame(_ frame: CapturedFrame) {
        hasRenderedFrame = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        videoLayer.contents = frame.surface
        videoLayer.contentsScale = frame.contentScale
        CATransaction.commit()
        updateStatusOverlay()
    }

    public func apply(state: PinnedWindowState) {
        self.state = state

        titleLabel.stringValue = state.windowInfo.fullLabel
        opacitySlider.doubleValue = state.opacity

        modeButton.image = NSImage(
            systemSymbolName: state.placementMode == .inPlace ? "pip" : "rectangle.inset.filled",
            accessibilityDescription: "Toggle Pin Mode"
        )
        modeButton.toolTip = state.placementMode == .inPlace
            ? "Switch to compact Floating PiP"
            : "Snap to Pin in Place"

        ghostButton.image = NSImage(
            systemSymbolName: state.isClickThrough ? "hand.raised.slash.fill" : "hand.tap",
            accessibilityDescription: "Toggle Click-Through"
        )
        ghostButton.contentTintColor = state.isClickThrough ? .systemOrange : .labelColor
        ghostButton.toolTip = state.isClickThrough
            ? "Disable Ghost Mode (Click-Through)"
            : "Enable Ghost Mode (Clicks pass through)"

        spacesButton.image = NSImage(
            systemSymbolName: state.showOnAllSpaces ? "square.on.square.fill" : "square.on.square",
            accessibilityDescription: "Toggle All Spaces"
        )
        spacesButton.contentTintColor = state.showOnAllSpaces ? .controlAccentColor : .secondaryLabelColor
        spacesButton.toolTip = state.showOnAllSpaces
            ? "Shown on all Spaces (click for current Space only)"
            : "Current Space only (click to show on all Spaces)"

        ghostBadge.isHidden = !state.isClickThrough

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if state.isClickThrough {
            borderLayer.borderColor = NSColor.systemOrange.withAlphaComponent(0.75).cgColor
            borderLayer.borderWidth = 2.0
        } else {
            borderLayer.borderColor = NSColor.white.withAlphaComponent(0.28).cgColor
            borderLayer.borderWidth = 1.0
        }
        CATransaction.commit()

        updateStatusOverlay()
        updateToolbarVisibility(animated: false)
    }

    // MARK: - Setup

    private func setupViewHierarchy() {
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.92).cgColor

        // Video host
        videoHostView.translatesAutoresizingMaskIntoConstraints = false
        videoHostView.wantsLayer = true
        videoLayer.contentsGravity = .resizeAspect
        videoLayer.backgroundColor = NSColor.black.withAlphaComponent(0.85).cgColor
        videoHostView.layer?.addSublayer(videoLayer)
        addSubview(videoHostView)

        // Status overlay (starting / minimized / failed)
        statusBackdrop.translatesAutoresizingMaskIntoConstraints = false
        statusBackdrop.material = .hudWindow
        statusBackdrop.blendingMode = .withinWindow
        statusBackdrop.state = .active

        statusLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        statusLabel.textColor = .labelColor
        statusLabel.alignment = .center
        statusLabel.maximumNumberOfLines = 1
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        statusSubLabel.font = .systemFont(ofSize: 11, weight: .regular)
        statusSubLabel.textColor = .secondaryLabelColor
        statusSubLabel.alignment = .center
        statusSubLabel.maximumNumberOfLines = 3
        statusSubLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let statusStack = NSStackView(views: [statusLabel, statusSubLabel])
        statusStack.orientation = .vertical
        statusStack.spacing = 4
        statusStack.alignment = .centerX
        statusStack.translatesAutoresizingMaskIntoConstraints = false
        statusBackdrop.addSubview(statusStack)
        addSubview(statusBackdrop)

        // Ghost Mode pill badge
        ghostBadge.translatesAutoresizingMaskIntoConstraints = false
        ghostBadge.material = .hudWindow
        ghostBadge.blendingMode = .withinWindow
        ghostBadge.state = .active
        ghostBadge.wantsLayer = true
        ghostBadge.layer?.cornerRadius = 10
        ghostBadge.layer?.masksToBounds = true
        ghostBadge.isHidden = true

        ghostBadgeLabel.font = .systemFont(ofSize: 10, weight: .semibold)
        ghostBadgeLabel.textColor = .systemOrange
        ghostBadgeLabel.translatesAutoresizingMaskIntoConstraints = false
        ghostBadge.addSubview(ghostBadgeLabel)
        addSubview(ghostBadge)

        // Hover toolbar
        toolbarContainer.translatesAutoresizingMaskIntoConstraints = false
        toolbarContainer.material = .hudWindow
        toolbarContainer.blendingMode = .withinWindow
        toolbarContainer.state = .active
        toolbarContainer.wantsLayer = true
        toolbarContainer.layer?.cornerRadius = 8
        toolbarContainer.layer?.masksToBounds = true
        toolbarContainer.alphaValue = 0

        appIconView.translatesAutoresizingMaskIntoConstraints = false
        appIconView.imageScaling = .scaleProportionallyDown
        if let appIcon = NSRunningApplication(processIdentifier: state.windowInfo.ownerPID)?.icon {
            appIconView.image = appIcon
        } else {
            appIconView.image = NSImage(systemSymbolName: "macwindow", accessibilityDescription: nil)
        }

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 11, weight: .medium)
        titleLabel.textColor = .labelColor
        titleLabel.maximumNumberOfLines = 1
        titleLabel.usesSingleLineMode = true
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.cell?.truncatesLastVisibleLine = true
        titleLabel.setContentCompressionResistancePriority(.init(10), for: .horizontal)
        titleLabel.setContentHuggingPriority(.init(10), for: .horizontal)

        toolbarSpacer.translatesAutoresizingMaskIntoConstraints = false
        toolbarSpacer.setContentHuggingPriority(.init(1), for: .horizontal)
        toolbarSpacer.setContentCompressionResistancePriority(.init(1), for: .horizontal)

        configureToolbarButton(
            focusButton,
            symbol: "arrow.up.forward.app",
            tooltip: "Bring original window to front (or double-click)",
            action: #selector(handleFocusSource)
        )
        configureToolbarButton(
            modeButton,
            symbol: "pip",
            tooltip: "Toggle Pin in Place / Floating PiP",
            action: #selector(handleToggleMode)
        )
        configureToolbarButton(
            ghostButton,
            symbol: "hand.tap",
            tooltip: "Toggle Ghost Mode (Click-Through)",
            action: #selector(handleToggleGhost)
        )
        configureToolbarButton(
            spacesButton,
            symbol: "square.on.square",
            tooltip: "Show on All Spaces",
            action: #selector(handleToggleSpaces)
        )
        configureToolbarButton(
            closeButton,
            symbol: "xmark.circle.fill",
            tooltip: "Unpin window",
            action: #selector(handleClose)
        )
        closeButton.contentTintColor = .systemRed

        opacitySlider.minValue = PinnedWindowState.minOpacity
        opacitySlider.maxValue = PinnedWindowState.maxOpacity
        opacitySlider.doubleValue = state.opacity
        opacitySlider.controlSize = .mini
        opacitySlider.isContinuous = true
        opacitySlider.toolTip = "Adjust window opacity"
        opacitySlider.target = self
        opacitySlider.action = #selector(handleOpacityChanged)
        opacitySlider.translatesAutoresizingMaskIntoConstraints = false

        toolbarStack.setViews([
            appIconView,
            titleLabel,
            toolbarSpacer,
            opacitySlider,
            focusButton,
            modeButton,
            ghostButton,
            spacesButton,
            closeButton
        ], in: .leading)
        toolbarStack.orientation = .horizontal
        toolbarStack.alignment = .centerY
        toolbarStack.distribution = .fill
        toolbarStack.spacing = 4
        toolbarStack.detachesHiddenViews = true
        toolbarStack.setClippingResistancePriority(.defaultLow, for: .horizontal)
        toolbarStack.edgeInsets = NSEdgeInsets(top: 4, left: 8, bottom: 4, right: 8)
        toolbarStack.translatesAutoresizingMaskIntoConstraints = false
        toolbarContainer.addSubview(toolbarStack)
        addSubview(toolbarContainer)

        // Subtle crisp border on top
        borderLayer.cornerRadius = 10
        borderLayer.borderWidth = 1
        borderLayer.borderColor = NSColor.white.withAlphaComponent(0.28).cgColor
        borderLayer.masksToBounds = true
        layer?.addSublayer(borderLayer)

        NSLayoutConstraint.activate([
            videoHostView.leadingAnchor.constraint(equalTo: leadingAnchor),
            videoHostView.trailingAnchor.constraint(equalTo: trailingAnchor),
            videoHostView.topAnchor.constraint(equalTo: topAnchor),
            videoHostView.bottomAnchor.constraint(equalTo: bottomAnchor),

            statusBackdrop.leadingAnchor.constraint(equalTo: leadingAnchor),
            statusBackdrop.trailingAnchor.constraint(equalTo: trailingAnchor),
            statusBackdrop.topAnchor.constraint(equalTo: topAnchor),
            statusBackdrop.bottomAnchor.constraint(equalTo: bottomAnchor),

            statusStack.centerXAnchor.constraint(equalTo: statusBackdrop.centerXAnchor),
            statusStack.centerYAnchor.constraint(equalTo: statusBackdrop.centerYAnchor),
            statusStack.leadingAnchor.constraint(greaterThanOrEqualTo: statusBackdrop.leadingAnchor, constant: 16),
            statusStack.trailingAnchor.constraint(lessThanOrEqualTo: statusBackdrop.trailingAnchor, constant: -16),

            toolbarContainer.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            toolbarContainer.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            toolbarContainer.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            toolbarContainer.heightAnchor.constraint(equalToConstant: 30),

            toolbarStack.leadingAnchor.constraint(equalTo: toolbarContainer.leadingAnchor),
            toolbarStack.trailingAnchor.constraint(equalTo: toolbarContainer.trailingAnchor),
            toolbarStack.topAnchor.constraint(equalTo: toolbarContainer.topAnchor),
            toolbarStack.bottomAnchor.constraint(equalTo: toolbarContainer.bottomAnchor),

            appIconView.widthAnchor.constraint(equalToConstant: 16),
            appIconView.heightAnchor.constraint(equalToConstant: 16),
            opacitySlider.widthAnchor.constraint(equalToConstant: 54),

            ghostBadge.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            ghostBadge.centerXAnchor.constraint(equalTo: centerXAnchor),
            ghostBadgeLabel.topAnchor.constraint(equalTo: ghostBadge.topAnchor, constant: 3),
            ghostBadgeLabel.bottomAnchor.constraint(equalTo: ghostBadge.bottomAnchor, constant: -3),
            ghostBadgeLabel.leadingAnchor.constraint(equalTo: ghostBadge.leadingAnchor, constant: 8),
            ghostBadgeLabel.trailingAnchor.constraint(equalTo: ghostBadge.trailingAnchor, constant: -8)
        ])
    }

    private func configureToolbarButton(
        _ button: NSButton,
        symbol: String,
        tooltip: String,
        action: Selector
    ) {
        button.bezelStyle = .inline
        button.isBordered = false
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip)
        button.imageScaling = .scaleProportionallyDown
        button.toolTip = tooltip
        button.target = self
        button.action = action
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 20),
            button.heightAnchor.constraint(equalToConstant: 20)
        ])
    }

    internal var toolbarFrame: CGRect { toolbarContainer.frame }
    internal var closeButtonFrameInSurface: CGRect {
        convert(closeButton.bounds, from: closeButton)
    }

    private func updateCompactToolbarLayout(forWidth width: CGFloat) {
        guard width > 0 else { return }
        let showTitle = width >= 300
        let showSliderAndIcon = width >= 245
        if titleLabel.isHidden == showTitle {
            titleLabel.isHidden = !showTitle
        }
        if opacitySlider.isHidden == showSliderAndIcon {
            opacitySlider.isHidden = !showSliderAndIcon
        }
        if appIconView.isHidden == showSliderAndIcon {
            appIconView.isHidden = !showSliderAndIcon
        }
    }

    private func updateToolbarVisibility(animated: Bool) {
        let shouldShow = (isHovered || !hasRenderedFrame) && !state.isClickThrough
        let targetAlpha: CGFloat = shouldShow ? 1.0 : 0.0
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.16
                toolbarContainer.animator().alphaValue = targetAlpha
            }
        } else {
            toolbarContainer.alphaValue = targetAlpha
        }
    }

    private func updateStatusOverlay() {
        switch state.captureStatus {
        case .streaming:
            statusBackdrop.isHidden = hasRenderedFrame
            if !hasRenderedFrame {
                statusLabel.stringValue = "Pinning \(state.windowInfo.displayTitle)…"
                statusSubLabel.stringValue = "Waiting for window frame"
            }
        case .starting:
            statusBackdrop.isHidden = hasRenderedFrame
            statusLabel.stringValue = "Connecting to \(state.windowInfo.displayTitle)…"
            statusSubLabel.stringValue = "Starting live Retina capture"
        case .pausedSourceFocused:
            statusBackdrop.isHidden = true
        case .sourceMinimizedOrHidden:
            statusBackdrop.isHidden = false
            statusLabel.stringValue = "\(state.windowInfo.displayTitle) is minimized"
            statusSubLabel.stringValue = "Double-click to restore the source window"
        case .failed(let message):
            statusBackdrop.isHidden = false
            statusLabel.stringValue = "Capture Unavailable"
            statusSubLabel.stringValue = message
        }
    }

    private func buildContextMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(withTitle: "Focus Original Window", action: #selector(handleFocusSource), keyEquivalent: "")
        menu.addItem(.separator())

        let modeTitle = state.placementMode == .inPlace ? "Switch to Floating PiP" : "Snap to Pin in Place"
        menu.addItem(withTitle: modeTitle, action: #selector(handleToggleMode), keyEquivalent: "")

        let ghostItem = menu.addItem(withTitle: "Ghost Mode (Click-Through)", action: #selector(handleToggleGhost), keyEquivalent: "")
        ghostItem.state = state.isClickThrough ? .on : .off

        let spacesItem = menu.addItem(withTitle: "Show on All Spaces", action: #selector(handleToggleSpaces), keyEquivalent: "")
        spacesItem.state = state.showOnAllSpaces ? .on : .off

        let aspectItem = menu.addItem(withTitle: "Lock Aspect Ratio", action: #selector(handleToggleAspect), keyEquivalent: "")
        aspectItem.state = state.lockAspectRatio ? .on : .off

        let levelItem = menu.addItem(withTitle: "Float Above All Panels", action: #selector(handleToggleLevel), keyEquivalent: "")
        levelItem.state = state.windowLevel == .aboveAll ? .on : .off

        menu.addItem(.separator())
        menu.addItem(withTitle: "Unpin Window", action: #selector(handleClose), keyEquivalent: "")

        for item in menu.items {
            item.target = self
        }
        return menu
    }

    // MARK: - Actions

    @objc private func handleFocusSource() {
        panelDelegate?.panelDidRequestFocusSource(state.windowInfo.windowID)
    }

    @objc private func handleToggleMode() {
        panelDelegate?.panelDidTogglePlacementMode(state.windowInfo.windowID)
    }

    @objc private func handleToggleGhost() {
        panelDelegate?.panelDidToggleClickThrough(state.windowInfo.windowID)
    }

    @objc private func handleToggleSpaces() {
        panelDelegate?.panelDidToggleAllSpaces(state.windowInfo.windowID)
    }

    @objc private func handleToggleAspect() {
        panelDelegate?.panelDidToggleAspectLock(state.windowInfo.windowID)
    }

    @objc private func handleToggleLevel() {
        panelDelegate?.panelDidToggleWindowLevel(state.windowInfo.windowID)
    }

    @objc private func handleOpacityChanged() {
        panelDelegate?.panelDidChangeOpacity(state.windowInfo.windowID, opacity: opacitySlider.doubleValue)
    }

    @objc private func handleClose() {
        panelDelegate?.panelDidRequestUnpin(state.windowInfo.windowID)
    }
}
