import AppKit
import CoreGraphics
import Foundation

/// Visual emphasis style for an on-screen HUD feedback toast.
public enum FeedbackToastStyle: Equatable, Sendable {
    case accent
    case warning
}

/// Lightweight model describing a brief on-screen confirmation pill.
public struct FeedbackToast: Equatable, Sendable {
    public let symbolName: String
    public let title: String
    public let subtitle: String?
    public let style: FeedbackToastStyle

    public init(
        symbolName: String,
        title: String,
        subtitle: String? = nil,
        style: FeedbackToastStyle = .accent
    ) {
        self.symbolName = symbolName
        self.title = title
        self.subtitle = subtitle
        self.style = style
    }
}

/// Protocol for presenting lightweight non-activating HUD feedback toasts (mockable in tests).
@MainActor
public protocol FeedbackToastPresenting: AnyObject {
    func show(_ toast: FeedbackToast)
    func dismiss()
}

/// Non-activating, click-through translucent macOS HUD pill that auto-dismisses after a short delay.
@MainActor
public final class FeedbackToastController: FeedbackToastPresenting {
    public private(set) var currentToast: FeedbackToast?
    public var isVisible: Bool {
        panel?.isVisible ?? false
    }

    internal var panelForTesting: NSPanel? { panel }
    internal func waitForAutoDismiss() async {
        await dismissTask?.value
    }

    private let displayDurationNanoseconds: UInt64
    private let fadeInDuration: TimeInterval
    private let fadeOutDuration: TimeInterval
    private var panel: FeedbackToastPanel?
    private var contentView: FeedbackToastContentView?
    private var dismissTask: Task<Void, Never>?
    private var presentationID: UInt64 = 0

    public init(
        displayDurationNanoseconds: UInt64 = 2_000_000_000,
        fadeInDuration: TimeInterval = 0.14,
        fadeOutDuration: TimeInterval = 0.22
    ) {
        self.displayDurationNanoseconds = displayDurationNanoseconds
        self.fadeInDuration = fadeInDuration
        self.fadeOutDuration = fadeOutDuration
    }

    public func show(_ toast: FeedbackToast) {
        dismissTask?.cancel()
        dismissTask = nil
        presentationID &+= 1
        let token = presentationID
        currentToast = toast

        let (panel, view) = ensurePanel()
        view.apply(toast: toast)

        let fittedSize = view.preferredPillSize()
        let frame = targetFrame(for: fittedSize)
        panel.setFrame(frame, display: true)
        panel.invalidateShadow()

        if panel.isVisible || fadeInDuration <= 0 {
            // Override any in-flight fade-out animator transaction so the pill cannot fade to 0.
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0
                panel.animator().alphaValue = 1.0
            }
            panel.alphaValue = 1.0
            panel.orderFrontRegardless()
        } else {
            panel.alphaValue = 0.0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = fadeInDuration
                panel.animator().alphaValue = 1.0
            }
        }

        let duration = displayDurationNanoseconds
        dismissTask = Task { @MainActor [weak self] in
            if duration > 0 {
                try? await Task.sleep(nanoseconds: duration)
            }
            guard !Task.isCancelled else { return }
            self?.fadeOutAndDismiss(for: token)
        }
    }

    public func dismiss() {
        dismissTask?.cancel()
        dismissTask = nil
        presentationID &+= 1
        currentToast = nil
        if let panel {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0
                panel.animator().alphaValue = 0.0
            }
            panel.orderOut(nil)
            panel.alphaValue = 0.0
        }
    }

    private func fadeOutAndDismiss(for token: UInt64) {
        guard presentationID == token else { return }
        guard let panel else {
            currentToast = nil
            return
        }
        if fadeOutDuration <= 0 {
            panel.orderOut(nil)
            panel.alphaValue = 0.0
            currentToast = nil
            return
        }

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = fadeOutDuration
            panel.animator().alphaValue = 0.0
        }, completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.presentationID == token else { return }
                self.panel?.orderOut(nil)
                self.currentToast = nil
            }
        })
    }

    private func ensurePanel() -> (FeedbackToastPanel, FeedbackToastContentView) {
        if let panel, let contentView {
            return (panel, contentView)
        }
        let view = FeedbackToastContentView()
        let panel = FeedbackToastPanel(contentView: view)
        self.panel = panel
        self.contentView = view
        return (panel, view)
    }

    private func targetFrame(for size: CGSize) -> CGRect {
        let screen = screenForToast()
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 875)
        let clampedWidth = min(size.width, max(120, visible.width - 32))
        let originX = visible.midX - clampedWidth / 2
        let topInset: CGFloat = 36
        let originY = max(visible.minY + 16, visible.maxY - size.height - topInset)
        return CGRect(
            x: originX.rounded(),
            y: originY.rounded(),
            width: clampedWidth,
            height: size.height
        )
    }

    private func screenForToast() -> NSScreen? {
        let mouseLocation = NSEvent.mouseLocation
        if let hovered = NSScreen.screens.first(where: { $0.frame.contains(mouseLocation) }) {
            return hovered
        }
        return NSScreen.main ?? NSScreen.screens.first
    }
}

/// Borderless, non-activating, click-through `NSPanel` for transient HUD notifications.
@MainActor
private final class FeedbackToastPanel: NSPanel {
    init(contentView: NSView) {
        super.init(
            contentRect: CGRect(x: 0, y: 0, width: 260, height: 52),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        self.contentView = contentView
        self.isFloatingPanel = true
        self.hidesOnDeactivate = false
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = true
        self.ignoresMouseEvents = true
        self.isReleasedWhenClosed = false
        self.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Translucent macOS HUD pill content view displaying an SF Symbol, title, and optional subtitle.
@MainActor
private final class FeedbackToastContentView: NSView {
    private let backdropView = NSVisualEffectView()
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let textStack = NSStackView()
    private let rowStack = NSStackView()

    private static let minWidth: CGFloat = 180
    private static let maxWidth: CGFloat = 380

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupHierarchy()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        backdropView.layer?.cornerRadius = min(bounds.height / 2, 22)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBorderColor()
    }

    private func updateBorderColor() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let color = isDark
            ? NSColor.white.withAlphaComponent(0.18)
            : NSColor.black.withAlphaComponent(0.12)
        backdropView.layer?.borderColor = color.cgColor
    }

    func apply(toast: FeedbackToast) {
        let symbolConfig = NSImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
        let image = NSImage(systemSymbolName: toast.symbolName, accessibilityDescription: toast.title)?
            .withSymbolConfiguration(symbolConfig)
        iconView.image = image
        iconView.contentTintColor = toast.style == .warning ? .systemOrange : .controlAccentColor

        titleLabel.stringValue = toast.title

        if let subtitle = toast.subtitle, !subtitle.isEmpty {
            subtitleLabel.stringValue = subtitle
            subtitleLabel.isHidden = false
        } else {
            subtitleLabel.stringValue = ""
            subtitleLabel.isHidden = true
        }
    }

    func preferredPillSize() -> CGSize {
        let titleWidth = titleLabel.attributedStringValue.size().width
        let subtitleWidth = subtitleLabel.isHidden ? 0 : subtitleLabel.attributedStringValue.size().width
        let textWidth = max(titleWidth, subtitleWidth)

        // Horizontal padding (16 * 2) + icon (20) + spacing (10) + text + NSTextField padding/margin (12)
        let rawWidth = ceil(32 + 20 + 10 + textWidth + 12)
        let width = min(Self.maxWidth, max(Self.minWidth, rawWidth))
        let height: CGFloat = subtitleLabel.isHidden ? 42 : 54
        return CGSize(width: width, height: height)
    }

    private func setupHierarchy() {
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor

        backdropView.translatesAutoresizingMaskIntoConstraints = false
        backdropView.material = .hudWindow
        backdropView.blendingMode = .behindWindow
        backdropView.state = .active
        backdropView.wantsLayer = true
        backdropView.layer?.cornerRadius = 20
        backdropView.layer?.masksToBounds = true
        backdropView.layer?.borderWidth = 1
        updateBorderColor()
        addSubview(backdropView)

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyDown
        iconView.setContentHuggingPriority(.required, for: .horizontal)
        iconView.setContentCompressionResistancePriority(.required, for: .horizontal)

        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.usesSingleLineMode = true

        subtitleLabel.font = .systemFont(ofSize: 11, weight: .regular)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.maximumNumberOfLines = 1
        subtitleLabel.usesSingleLineMode = true

        textStack.setViews([titleLabel, subtitleLabel], in: .leading)
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 1
        textStack.detachesHiddenViews = true
        textStack.translatesAutoresizingMaskIntoConstraints = false

        rowStack.setViews([iconView, textStack], in: .leading)
        rowStack.orientation = .horizontal
        rowStack.alignment = .centerY
        rowStack.spacing = 10
        rowStack.translatesAutoresizingMaskIntoConstraints = false
        backdropView.addSubview(rowStack)

        NSLayoutConstraint.activate([
            backdropView.leadingAnchor.constraint(equalTo: leadingAnchor),
            backdropView.trailingAnchor.constraint(equalTo: trailingAnchor),
            backdropView.topAnchor.constraint(equalTo: topAnchor),
            backdropView.bottomAnchor.constraint(equalTo: bottomAnchor),

            iconView.widthAnchor.constraint(equalToConstant: 20),
            iconView.heightAnchor.constraint(equalToConstant: 20),

            rowStack.leadingAnchor.constraint(equalTo: backdropView.leadingAnchor, constant: 16),
            rowStack.trailingAnchor.constraint(equalTo: backdropView.trailingAnchor, constant: -16),
            rowStack.centerYAnchor.constraint(equalTo: backdropView.centerYAnchor)
        ])
    }
}
