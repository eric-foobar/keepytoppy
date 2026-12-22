import AppKit
import SwiftUI

/// Manages the native macOS Settings window for KeepyToppy.
@MainActor
public final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private let pinManager: PinManager
    internal let windowVisibility = SurfaceVisibilityModel(isVisible: false)

    public init(pinManager: PinManager, launchAtLogin: LaunchAtLoginService) {
        self.pinManager = pinManager
        let view = SettingsView(
            pinManager: pinManager,
            launchAtLogin: launchAtLogin,
            visibility: windowVisibility
        )
        let hostingController = NSHostingController(rootView: view)

        let window = NSWindow(contentViewController: hostingController)
        window.title = "KeepyToppy Settings"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.center()

        super.init(window: window)
        window.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    public func present() {
        windowVisibility.isVisible = true
        pinManager.refreshPermissions()
        showWindow(nil)
        window?.center()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    public func windowWillClose(_ notification: Notification) {
        windowVisibility.isVisible = false
        pinManager.setHotkeysSuspended(false)
    }
}

private struct SettingsPermissionsPollKey: Equatable {
    let isVisible: Bool
    let permissions: PermissionStatus
}

private struct SettingsView: View {
    @ObservedObject var pinManager: PinManager
    let launchAtLogin: LaunchAtLoginService
    @ObservedObject var visibility: SurfaceVisibilityModel

    @State private var launchAtLoginEnabled: Bool = false
    @State private var recordingAction: HotkeyAction?

    var body: some View {
        TabView {
            generalTab
                .tabItem {
                    Label("General", systemImage: "slider.horizontal.3")
                }

            shortcutsTab
                .tabItem {
                    Label("Shortcuts", systemImage: "command")
                }

            permissionsTab
                .tabItem {
                    Label("Permissions", systemImage: "lock.shield")
                }
        }
        .frame(width: 470, height: 370)
        .onAppear {
            launchAtLoginEnabled = launchAtLogin.isEnabled
            pinManager.refreshPermissions()
        }
    }

    // MARK: - General Tab

    private var generalTab: some View {
        Form {
            Section("Default Pin Behavior") {
                Picker("Default Placement", selection: binding(\.defaultPlacementMode)) {
                    ForEach(PinPlacementMode.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                Toggle("Auto-hide in-place overlay while interacting with source window", isOn: binding(\.autoHideInPlaceWhenSourceFocused))
                    .help("When using Pin in Place, focusing the real window hides the floating copy so you can type and click directly; switching away brings the floating pin right back.")

                Toggle("Show pinned windows on all Spaces", isOn: binding(\.defaultShowOnAllSpaces))
                Toggle("Lock aspect ratio when resizing", isOn: binding(\.defaultLockAspectRatio))

                Picker("Floating Level", selection: binding(\.defaultWindowLevel)) {
                    ForEach(PinWindowLevel.allCases, id: \.self) { level in
                        Text(level.displayName).tag(level)
                    }
                }

                HStack {
                    Text("Default Opacity")
                    Slider(
                        value: binding(\.defaultOpacity),
                        in: PinnedWindowState.minOpacity...PinnedWindowState.maxOpacity
                    )
                    Text("\(Int((pinManager.settings.defaultOpacity * 100).rounded()))%")
                        .monospacedDigit()
                        .frame(width: 40, alignment: .trailing)
                }
            }

            Section("Capture & Startup") {
                Picker("Live Refresh Rate", selection: binding(\.captureFrameRate)) {
                    Text("15 fps (Low Power)").tag(15)
                    Text("30 fps (Balanced)").tag(30)
                    Text("60 fps (Smooth)").tag(60)
                }

                Toggle("Include mouse cursor in captured window", isOn: binding(\.showCursorInCapture))

                Toggle("Launch KeepyToppy at login", isOn: Binding(
                    get: { launchAtLoginEnabled },
                    set: { newValue in
                        if launchAtLogin.setEnabled(newValue) {
                            launchAtLoginEnabled = newValue
                        }
                    }
                ))
                .disabled(!launchAtLogin.isSupported)
                .help(launchAtLogin.isSupported
                    ? "Start KeepyToppy automatically when you log in."
                    : "Available when running the packaged KeepyToppy.app bundle.")
            }
        }
        .formStyle(.grouped)
        .padding(.vertical, 4)
    }

    // MARK: - Shortcuts Tab

    private var shortcutsTab: some View {
        Form {
            Section("Global Keyboard Shortcuts") {
                ForEach(HotkeyAction.allCases, id: \.self) { action in
                    HStack {
                        Text(action.title)
                        Spacer()
                        HotkeyRecorderButton(
                            shortcut: pinManager.settings.hotkeys[action],
                            isRecording: Binding(
                                get: { recordingAction == action },
                                set: { active in
                                    recordingAction = active ? action : (recordingAction == action ? nil : recordingAction)
                                }
                            ),
                            onRecord: { newShortcut in
                                pinManager.assignHotkey(newShortcut, for: action)
                            }
                        )
                    }
                }
            }

            Section {
                HStack {
                    Text("Click any shortcut to record a new key combination (must include ⌘, ⌃, or ⌥). Press Delete to clear or Esc to cancel.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Reset Defaults") {
                        recordingAction = nil
                        pinManager.resetHotkeysToDefaults()
                    }
                }
            }
        }
        .formStyle(.grouped)
        .padding(.vertical, 4)
        .onChange(of: recordingAction) { _, newValue in
            pinManager.setHotkeysSuspended(newValue != nil)
        }
        .onDisappear {
            recordingAction = nil
            pinManager.setHotkeysSuspended(false)
        }
    }

    // MARK: - Permissions Tab

    private var permissionsTab: some View {
        Form {
            Section("macOS Privacy Permissions") {
                permissionRow(
                    title: "Screen Recording (Required)",
                    subtitle: "Allows live Retina capture of pinned windows even when covered by other apps.",
                    granted: pinManager.permissions.screenRecordingGranted,
                    onRequest: { pinManager.requestScreenRecordingPermission() },
                    onOpenSettings: { pinManager.openScreenRecordingSettings() }
                )

                permissionRow(
                    title: "Accessibility (Optional)",
                    subtitle: "Enables raising the exact source window when clicking 'Focus Original'.",
                    granted: pinManager.permissions.accessibilityGranted,
                    onRequest: { pinManager.requestAccessibilityPermission() },
                    onOpenSettings: { pinManager.openAccessibilitySettings() }
                )
            }

            Section {
                HStack {
                    Spacer()
                    Button("Refresh Status") {
                        pinManager.refreshPermissions()
                    }
                }
            }
        }
        .formStyle(.grouped)
        .padding(.vertical, 4)
        .task(id: SettingsPermissionsPollKey(isVisible: visibility.isVisible, permissions: pinManager.permissions)) {
            guard visibility.isVisible,
                  !pinManager.permissions.screenRecordingGranted || !pinManager.permissions.accessibilityGranted else {
                return
            }
            while !Task.isCancelled && visibility.isVisible {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                guard !Task.isCancelled && visibility.isVisible else { break }
                pinManager.refreshPermissions()
                if pinManager.permissions.screenRecordingGranted && pinManager.permissions.accessibilityGranted {
                    break
                }
            }
        }
    }

    private func permissionRow(
        title: String,
        subtitle: String,
        granted: Bool,
        onRequest: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .foregroundStyle(granted ? .green : .orange)
                Text(title)
                    .font(.body.weight(.medium))
                Spacer()
                Text(granted ? "Granted" : "Not Granted")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(granted ? .green : .orange)
            }

            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)

            if !granted {
                HStack(spacing: 8) {
                    Button("Request Access", action: onRequest)
                        .controlSize(.small)
                    Button("Open System Settings", action: onOpenSettings)
                        .controlSize(.small)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func binding<T>(_ keyPath: WritableKeyPath<AppSettings, T>) -> Binding<T> {
        Binding(
            get: { pinManager.settings[keyPath: keyPath] },
            set: { newValue in
                var copy = pinManager.settings
                copy[keyPath: keyPath] = newValue
                pinManager.updateSettings(copy)
            }
        )
    }
}

/// Interactive button that records a global keyboard shortcut when clicked.
private struct HotkeyRecorderButton: View {
    let shortcut: HotkeyShortcut?
    @Binding var isRecording: Bool
    let onRecord: (HotkeyShortcut?) -> Void

    @State private var keyMonitor: Any?

    var body: some View {
        Button {
            isRecording.toggle()
        } label: {
            Text(buttonLabel)
                .font(.system(.caption, design: .rounded).weight(.semibold))
                .frame(minWidth: 96)
                .padding(.vertical, 3)
                .padding(.horizontal, 8)
        }
        .buttonStyle(.bordered)
        .tint(isRecording ? .accentColor : .secondary)
        .onChange(of: isRecording) { _, newValue in
            if newValue {
                installMonitor()
            } else {
                removeMonitor()
            }
        }
        .onDisappear {
            removeMonitor()
        }
    }

    private var buttonLabel: String {
        if isRecording {
            return "Press keys…"
        }
        return shortcut?.displayString ?? "None"
    }

    private func installMonitor() {
        removeMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // Escape cancels recording
            if event.keyCode == 53 {
                isRecording = false
                return nil
            }
            // Backspace with no modifiers clears the shortcut
            if event.keyCode == 51 && event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
                onRecord(nil)
                isRecording = false
                return nil
            }

            var mods: HotkeyModifiers = []
            if event.modifierFlags.contains(.command) { mods.insert(.command) }
            if event.modifierFlags.contains(.option)  { mods.insert(.option) }
            if event.modifierFlags.contains(.control) { mods.insert(.control) }
            if event.modifierFlags.contains(.shift)   { mods.insert(.shift) }

            let candidate = HotkeyShortcut(keyCode: UInt32(event.keyCode), modifiers: mods)
            guard candidate.isValidGlobalShortcut else {
                NSSound.beep()
                return nil
            }

            onRecord(candidate)
            isRecording = false
            return nil
        }
    }

    private func removeMonitor() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }
}
