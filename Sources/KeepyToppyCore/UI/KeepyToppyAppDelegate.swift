import AppKit

/// Main `NSApplicationDelegate` assembling all KeepyToppy services and UI controllers.
@MainActor
public final class KeepyToppyAppDelegate: NSObject, NSApplicationDelegate {
    private var pinManager: PinManager?
    private var menuBarController: MenuBarController?
    private var windowPickerController: WindowPickerOverlayController?
    private var settingsWindowController: SettingsWindowController?
    private var toastController: FeedbackToastController?
    private let launchAtLoginService = LaunchAtLoginService()

    public override init() {
        super.init()
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        let discovery = WindowDiscoveryService()
        let captureFactory = ScreenCaptureSessionFactory()
        let panelFactory = AppKitPinPanelFactory()
        let focusService = WindowFocusService()
        let permissionManager = PermissionManager()
        let hotkeyManager = GlobalHotkeyManager()
        let settingsStore = UserDefaultsSettingsStore()
        let toastController = FeedbackToastController()
        self.toastController = toastController

        let manager = PinManager(
            discovery: discovery,
            captureFactory: captureFactory,
            panelFactory: panelFactory,
            focusService: focusService,
            permissionChecker: permissionManager,
            hotkeyManager: hotkeyManager,
            settingsStore: settingsStore,
            toastPresenter: toastController
        )
        self.pinManager = manager

        let picker = WindowPickerOverlayController(discovery: discovery)
        self.windowPickerController = picker

        manager.onRequestInteractivePicker = { [weak self] in
            self?.startInteractiveWindowPicker()
        }

        self.menuBarController = MenuBarController(
            pinManager: manager,
            onPickOnScreen: { [weak self] in
                self?.startInteractiveWindowPicker()
            },
            onOpenSettings: { [weak self] in
                self?.openSettingsWindow()
            },
            onQuit: {
                NSApp.terminate(nil)
            }
        )

        // Check permissions on launch without being intrusive; prompt only on first pin or user click.
        manager.refreshPermissions()

        // Present the menu bar popover shortly after launch so it's immediately clear the app is running.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            self?.menuBarController?.showPopover()
        }
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        menuBarController?.showPopover()
        return true
    }

    public func applicationWillTerminate(_ notification: Notification) {
        windowPickerController?.cancel()
        toastController?.dismiss()
        pinManager?.shutdown()
    }

    private func startInteractiveWindowPicker() {
        menuBarController?.closePopover()
        windowPickerController?.beginPicking { [weak self] pickedWindow in
            self?.pinManager?.pin(window: pickedWindow)
        }
    }

    private func openSettingsWindow() {
        guard let pinManager else { return }
        if settingsWindowController == nil {
            settingsWindowController = SettingsWindowController(
                pinManager: pinManager,
                launchAtLogin: launchAtLoginService
            )
        }
        settingsWindowController?.present()
    }
}
