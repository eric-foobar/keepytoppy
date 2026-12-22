import AppKit
import Combine
import SwiftUI

/// Controls the macOS menu bar `NSStatusItem` and its popover.
@MainActor
public final class MenuBarController: NSObject, NSPopoverDelegate {
    private let pinManager: PinManager
    private let statusItem: NSStatusItem
    private let popover = NSPopover()
    internal let popoverVisibility = SurfaceVisibilityModel(isVisible: false)
    private var cancellables: Set<AnyCancellable> = []

    private let onPickOnScreen: () -> Void
    private let onOpenSettings: () -> Void
    private let onQuit: () -> Void

    public init(
        pinManager: PinManager,
        onPickOnScreen: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void,
        onQuit: @escaping () -> Void
    ) {
        self.pinManager = pinManager
        self.onPickOnScreen = onPickOnScreen
        self.onOpenSettings = onOpenSettings
        self.onQuit = onQuit
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        setupStatusItem()
        setupPopover()
        observePinCount()
    }

    public func closePopover() {
        popover.performClose(nil)
    }

    public func togglePopover() {
        if popover.isShown {
            popover.performClose(nil)
        } else {
            showPopover()
        }
    }

    public func showPopover() {
        guard let button = statusItem.button else { return }
        pinManager.refreshPermissions()
        pinManager.refreshAvailableWindows()
        popoverVisibility.isVisible = true
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    public func popoverWillShow(_ notification: Notification) {
        popoverVisibility.isVisible = true
    }

    public func popoverDidClose(_ notification: Notification) {
        popoverVisibility.isVisible = false
    }

    private func setupStatusItem() {
        guard let button = statusItem.button else { return }
        button.target = self
        button.action = #selector(handleStatusItemClick(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        updateStatusItemIcon(pinCount: pinManager.pinnedWindows.count)
    }

    private func setupPopover() {
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        let rootView = MenuBarPopoverView(
            pinManager: pinManager,
            visibility: popoverVisibility,
            onPickOnScreen: { [weak self] in self?.onPickOnScreen() },
            onOpenSettings: { [weak self] in self?.onOpenSettings() },
            onQuit: { [weak self] in self?.onQuit() },
            onDismissPopover: { [weak self] in self?.closePopover() }
        )
        popover.contentViewController = NSHostingController(rootView: rootView)
    }

    private func observePinCount() {
        pinManager.$pinnedWindows
            .map(\.count)
            .removeDuplicates()
            .sink { [weak self] count in
                self?.updateStatusItemIcon(pinCount: count)
            }
            .store(in: &cancellables)
    }

    private func updateStatusItemIcon(pinCount: Int) {
        guard let button = statusItem.button else { return }
        let symbolName = pinCount > 0 ? "pin.fill" : "pin"
        let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "KeepyToppy")
        image?.isTemplate = true
        button.image = image
        button.imagePosition = pinCount > 0 ? .imageLeading : .imageOnly
        button.title = pinCount > 0 ? " \(pinCount)" : ""
        button.toolTip = pinCount > 0
            ? "KeepyToppy — \(pinCount) pinned window\(pinCount == 1 ? "" : "s")"
            : "KeepyToppy — Pin any window on top"
    }

    @objc private func handleStatusItemClick(_ sender: AnyObject?) {
        togglePopover()
    }
}
