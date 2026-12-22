import AppKit
import SwiftUI

/// Observable visibility flag driven by AppKit container delegates (`NSPopoverDelegate` / `NSWindowDelegate`)
/// so SwiftUI polling tasks reliably pause/cancel when a reused `NSHostingController` is hidden.
@MainActor
public final class SurfaceVisibilityModel: ObservableObject {
    @Published public var isVisible: Bool

    public init(isVisible: Bool = true) {
        self.isVisible = isVisible
    }
}

/// SwiftUI view hosted inside the menu bar popover.
public struct MenuBarPopoverView: View {
    @ObservedObject private var pinManager: PinManager
    @ObservedObject private var visibility: SurfaceVisibilityModel
    @State private var searchText: String = ""

    private let permissionRefreshIntervalNanoseconds: UInt64
    private let onPickOnScreen: () -> Void
    private let onOpenSettings: () -> Void
    private let onQuit: () -> Void
    private let onDismissPopover: () -> Void

    public init(
        pinManager: PinManager,
        visibility: SurfaceVisibilityModel = SurfaceVisibilityModel(isVisible: true),
        permissionRefreshIntervalNanoseconds: UInt64 = 1_500_000_000,
        onPickOnScreen: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void,
        onQuit: @escaping () -> Void,
        onDismissPopover: @escaping () -> Void
    ) {
        self.pinManager = pinManager
        self.visibility = visibility
        self.permissionRefreshIntervalNanoseconds = permissionRefreshIntervalNanoseconds
        self.onPickOnScreen = onPickOnScreen
        self.onOpenSettings = onOpenSettings
        self.onQuit = onQuit
        self.onDismissPopover = onDismissPopover
    }

    private var filteredWindows: [WindowInfo] {
        WindowDiscoveryFilter.search(pinManager.availableWindows, query: searchText)
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerSection
            Divider()

            if !pinManager.permissions.screenRecordingGranted {
                permissionBanner
                    .task(id: visibility.isVisible) {
                        guard visibility.isVisible else { return }
                        while !Task.isCancelled
                            && visibility.isVisible
                            && !pinManager.permissions.screenRecordingGranted {
                            try? await Task.sleep(nanoseconds: permissionRefreshIntervalNanoseconds)
                            guard !Task.isCancelled && visibility.isVisible else { break }
                            pinManager.refreshPermissions()
                            if pinManager.permissions.screenRecordingGranted {
                                pinManager.refreshAvailableWindows()
                                break
                            }
                        }
                    }
                Divider()
            } else if let notice = pinManager.lastNotice {
                noticeBanner(notice)
                Divider()
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    quickActionsSection

                    if !pinManager.pinnedWindows.isEmpty {
                        pinnedWindowsSection
                    }

                    openWindowsSection
                }
                .padding(12)
            }
            .frame(maxHeight: 420)

            Divider()
            footerSection
        }
        .frame(width: 360)
        .onAppear {
            pinManager.refreshPermissions()
            pinManager.refreshAvailableWindows()
        }
    }

    // MARK: - Sections

    private var headerSection: some View {
        HStack(spacing: 8) {
            Image(systemName: pinManager.pinnedWindows.isEmpty ? "pin" : "pin.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(pinManager.pinnedWindows.isEmpty ? Color.secondary : Color.accentColor)

            Text("KeepyToppy")
                .font(.headline)

            if !pinManager.pinnedWindows.isEmpty {
                Text("\(pinManager.pinnedWindows.count) pinned")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.16), in: Capsule())
                    .foregroundStyle(Color.accentColor)
            }

            Spacer()

            Button {
                pinManager.refreshPermissions()
                pinManager.refreshAvailableWindows()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(.borderless)
            .help("Refresh window list")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var permissionBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Screen Recording Permission Needed")
                        .font(.caption.weight(.semibold))
                    Text("macOS requires Screen Recording access to mirror and float other applications' windows on top.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 8) {
                Button("Grant Access") {
                    pinManager.requestScreenRecordingPermission()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button("Open System Settings") {
                    pinManager.openScreenRecordingSettings()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(10)
        .background(Color.orange.opacity(0.1))
    }

    private func noticeBanner(_ text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "info.circle.fill")
                .foregroundStyle(Color.accentColor)
            Text(text)
                .font(.caption)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button {
                pinManager.lastNotice = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2)
            }
            .buttonStyle(.borderless)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.accentColor.opacity(0.08))
    }

    private var quickActionsSection: some View {
        HStack(spacing: 8) {
            Button {
                onDismissPopover()
                // Small delay lets the popover close so the previously active window is frontmost
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                    pinManager.togglePinFrontmostWindow()
                }
            } label: {
                VStack(spacing: 3) {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 13))
                    Text("Pin Active")
                        .font(.caption.weight(.medium))
                    if let shortcut = pinManager.settings.hotkeys[.pinActiveWindow] {
                        Text(shortcut.displayString)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            }
            .buttonStyle(.bordered)

            Button {
                onDismissPopover()
                onPickOnScreen()
            } label: {
                VStack(spacing: 3) {
                    Image(systemName: "viewfinder")
                        .font(.system(size: 13))
                    Text("Pick Window")
                        .font(.caption.weight(.medium))
                    if let shortcut = pinManager.settings.hotkeys[.pickWindowOnScreen] {
                        Text(shortcut.displayString)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            }
            .buttonStyle(.borderedProminent)
        }
    }

    private var pinnedWindowsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("PINNED WINDOWS")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Unpin All") {
                    pinManager.unpinAll()
                }
                .font(.caption2.weight(.medium))
                .buttonStyle(.borderless)
                .foregroundStyle(.red)
            }

            ForEach(pinManager.pinnedWindows) { pin in
                PinnedWindowRow(pin: pin, pinManager: pinManager)
            }
        }
    }

    private var openWindowsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("OPEN WINDOWS")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .font(.caption)
                TextField("Filter by app or window title…", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.caption)
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                            .font(.caption)
                    }
                    .buttonStyle(.borderless)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))

            if filteredWindows.isEmpty {
                Text(searchText.isEmpty ? "No pinnable windows detected." : "No matching windows.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 16)
            } else {
                LazyVStack(spacing: 4) {
                    ForEach(filteredWindows) { window in
                        OpenWindowRow(
                            window: window,
                            isPinned: pinManager.isPinned(window.windowID),
                            onTogglePin: {
                                pinManager.togglePin(window: window)
                            }
                        )
                    }
                }
            }
        }
    }

    private var footerSection: some View {
        HStack {
            Button {
                onDismissPopover()
                onOpenSettings()
            } label: {
                Label("Settings…", systemImage: "gearshape")
                    .font(.caption)
            }
            .buttonStyle(.borderless)

            Spacer()

            if !pinManager.permissions.accessibilityGranted {
                Button {
                    pinManager.requestAccessibilityPermission()
                } label: {
                    Label("Enable Focus Raise", systemImage: "hand.point.up.left")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help("Optional: Grant Accessibility permission so focusing raises the exact window.")
            }

            Spacer()

            Button {
                onQuit()
            } label: {
                Text("Quit")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

private struct PinnedWindowRow: View {
    let pin: PinnedWindowState
    @ObservedObject var pinManager: PinManager

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                AppIconBadge(pid: pin.windowInfo.ownerPID)

                VStack(alignment: .leading, spacing: 1) {
                    Text(pin.windowInfo.displayTitle)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    HStack(spacing: 4) {
                        Text(pin.windowInfo.ownerName)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text("•")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                        Text(pin.placementMode.displayName)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        if pin.isClickThrough {
                            Text("• Ghost")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.orange)
                        }
                    }
                }

                Spacer()

                Button {
                    pinManager.focusSourceWindow(for: pin.windowInfo.windowID)
                } label: {
                    Image(systemName: "arrow.up.forward.app")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .help("Focus original window")

                Button {
                    pinManager.toggleClickThrough(for: pin.windowInfo.windowID)
                } label: {
                    Image(systemName: pin.isClickThrough ? "hand.raised.slash.fill" : "hand.tap")
                        .font(.caption)
                        .foregroundStyle(pin.isClickThrough ? .orange : .primary)
                }
                .buttonStyle(.borderless)
                .help("Toggle Ghost Mode (Click-Through)")

                Button {
                    let next: PinPlacementMode = pin.placementMode == .inPlace ? .pictureInPicture : .inPlace
                    pinManager.setPlacementMode(next, for: pin.windowInfo.windowID)
                } label: {
                    Image(systemName: pin.placementMode == .inPlace ? "pip" : "rectangle.inset.filled")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .help(pin.placementMode == .inPlace ? "Switch to Floating PiP" : "Snap to Pin in Place")

                Button {
                    pinManager.unpin(windowID: pin.windowInfo.windowID)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                .buttonStyle(.borderless)
                .help("Unpin window")
            }

            HStack(spacing: 8) {
                Image(systemName: "circle.lefthalf.filled")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Slider(
                    value: Binding(
                        get: { pin.opacity },
                        set: { pinManager.setOpacity($0, for: pin.windowInfo.windowID) }
                    ),
                    in: PinnedWindowState.minOpacity...PinnedWindowState.maxOpacity
                )
                .controlSize(.mini)
                Text("\(Int((pin.opacity * 100).rounded()))%")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 32, alignment: .trailing)
            }
        }
        .padding(8)
        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct OpenWindowRow: View {
    let window: WindowInfo
    let isPinned: Bool
    let onTogglePin: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            AppIconBadge(pid: window.ownerPID)

            VStack(alignment: .leading, spacing: 1) {
                Text(window.displayTitle)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                Text("\(window.ownerName)  •  \(Int(window.cgBounds.width))×\(Int(window.cgBounds.height))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            Button(action: onTogglePin) {
                Label(isPinned ? "Pinned" : "Pin", systemImage: isPinned ? "pin.fill" : "pin")
                    .font(.caption2.weight(.medium))
            }
            .buttonStyle(.bordered)
            .tint(isPinned ? .accentColor : .secondary)
            .controlSize(.mini)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .contentShape(Rectangle())
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(isPinned ? Color.accentColor.opacity(0.08) : Color.clear)
        )
    }
}

private struct AppIconBadge: View {
    let pid: pid_t

    var body: some View {
        if let icon = NSRunningApplication(processIdentifier: pid)?.icon {
            Image(nsImage: icon)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 20, height: 20)
        } else {
            Image(systemName: "macwindow")
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
                .frame(width: 20, height: 20)
        }
    }
}
