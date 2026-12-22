# KeepyToppy

A fast, lightweight, native macOS menu bar app (macOS 14+) that pins **any window** always on top—without disabling System Integrity Protection (SIP), injecting code into other processes, or stealing keyboard focus.

Built with pure native Swift, AppKit, SwiftUI, and ScreenCaptureKit, with **zero third-party dependencies**.

![KeepyToppy floating pinned windows over an active editor](docs/screenshots/floating-pin-showcase.png)
*KeepyToppy pinning a documentation window (with hover controls for opacity, Focus Original, PiP, Ghost Mode, All Spaces, and Unpin) alongside a click-through Ghost Mode terminal over an active editor.*

---

## Screenshots

| Menu Bar Popover | General Settings | Global Shortcuts |
| :---: | :---: | :---: |
| ![Menu Bar Popover](docs/screenshots/menu-bar-popover.png) | ![General Settings](docs/screenshots/settings-general.png) | ![Global Shortcuts](docs/screenshots/settings-shortcuts.png) |
| Pin active windows, pick on screen, adjust opacity, and toggle Ghost Mode from the menu bar. | Configure default placement, auto-hide focus handoff, opacity, refresh rate, and Launch at Login. | Customize system-wide Carbon shortcuts without Input Monitoring permission. |

---

## Features

- **Pin in Place (with Automatic Focus Handoff)** — Floats a crisp Retina mirror right over the original window's exact position. Double-click the pinned window (or click **Focus Original**) to interact with the real window underneath; KeepyToppy automatically hides the floating copy while you type or click, then seamlessly brings the pin back on top at its updated position the instant you switch to another app (or another window of the same app).
- **Floating Picture-in-Picture (PiP)** — Switch any pin into a compact, freely movable and resizable floating panel with optional **Lock Aspect Ratio**, ideal for keeping a terminal, video, chat, or documentation pane tucked in a corner.
- **Ghost Mode (Click-Through)** — Let mouse clicks and scroll events pass straight through pinned windows to whatever is underneath. Highlighted with an orange border and subtle `Ghost Mode (Click-Through)` badge so you always know it's active.
- **Per-Window Opacity** — Smoothly adjust transparency from **20% to 100%** from the hover toolbar, menu bar popover, or default Settings.
- **All Spaces & Full-Screen Overlay** — Keep pinned windows visible across every macOS Space (`canJoinAllSpaces`) and floating over full-screen apps (`fullScreenAuxiliary`), with a choice of **Floating** or **Above All** (status-bar) z-order level.
- **Interactive Multi-Monitor Window Picker** — Hit `⌃⌥W` (or click **Pick Window**) to dim all displays, hover over any window across monitors to preview its highlight and title badge, and click to pin (`Esc` or right-click cancels).
- **Pin Multiple Windows at Once** — Pin as many windows simultaneously as you need, tracked with a live pin-count badge in the menu bar and a searchable window list in the popover.
- **Customizable Global Shortcuts** — Driven by Carbon `RegisterEventHotKey` so shortcuts work globally without Input Monitoring or Accessibility permissions. Record your own bindings in **Settings → Shortcuts**.
- **Non-Activating HUD Toast Feedback** — Subtle translucent macOS HUD pills on your active display confirm pin, unpin, Ghost Mode, and permission actions without ever stealing focus.
- **Configurable Refresh Rate & Launch at Login** — Pick **15 fps (Low Power)**, **30 fps (Balanced)**, or **60 fps (Smooth)**, choose whether to include the mouse cursor, and enable **Launch KeepyToppy at login** via macOS `SMAppService`.

---

## Why KeepyToppy Works the Way It Does

A natural first question is: *Apple Notes has "Keep on Top" and needs zero permissions—why does a general always-on-top utility need Screen Recording?*

### 1. macOS `WindowServer` Process Boundaries & SIP

Every macOS app owns its own `NSWindow` instances inside its own process, so an app like Apple Notes or VLC can set `window.level = .floating` on **its own** window with no special permissions.

However, macOS's `WindowServer` strictly isolates processes: **there is no public API for one app to change the window level of another process's window.** Historical utilities that forced arbitrary windows on top relied on injecting code into `WindowServer` or target apps (via SIMBL, scripting additions, or private SkyLight SPIs)—techniques that **System Integrity Protection (SIP)** and Library Validation intentionally block on modern macOS. Disabling SIP weakens core OS security and breaks system features.

### 2. Why Accessibility (`AXRaise`) Alone Isn't Enough

The Accessibility API (`kAXRaiseAction`) can ask macOS to raise another app's window, but it cannot promote that window to a floating level. Keeping a normal-level window visible while you work elsewhere would require constantly re-raising or activating it—which **steals keyboard focus** and fights with macOS whenever you try to type or click in another app.

### 3. KeepyToppy's Approach on Stock macOS

KeepyToppy stays 100% compatible with stock macOS and SIP enabled by combining three native system mechanisms:

1. **Zero-Copy GPU Capture (`ScreenCaptureKit`)** — Uses `SCContentFilter(desktopIndependentWindow:)` to stream *only* the chosen window cleanly, even when other windows cover it. Each frame arrives as a GPU-backed `IOSurface` that is assigned directly to `CALayer.contents` with zero CPU pixel copies for sharp, low-overhead Retina rendering up to 60 fps.
2. **Non-Activating Floating `NSPanel`** — Because KeepyToppy owns the floating panel (`.borderless`, `.resizable`, `.nonactivatingPanel`), macOS allows it to float at `.floating` or `.statusBar` level across all Spaces and full-screen apps without ever taking focus from your current app.
3. **Seamless Focus Handoff** — When you want to interact with the real window, double-clicking the pin (or clicking **Focus Original**) activates and raises the source window and automatically hides the in-place overlay until you switch away.

### Privacy Guarantee

- **100% local:** Captured frames live strictly in GPU memory (`IOSurface`) solely to render your floating pinned panels.
- **Zero network requests:** KeepyToppy contains no networking code, analytics, telemetry, or remote calls of any kind.
- **Zero disk recording:** Nothing is ever recorded, cached, or written to disk.

---

## Installation & Getting Started

### Prerequisites

- **macOS 14.0 (Sonoma) or later** (Apple Silicon or Intel)
- **Xcode Command Line Tools** with Swift 6+ (or Xcode 16+):
  ```bash
  xcode-select --install
  ```

### Quick Install (One Command)

Clone the repository, build the release `.app` bundle, and install it into `/Applications`:

```bash
git clone https://github.com/eric-foobar/keepytoppy.git
cd keepytoppy
make install
```

Launch KeepyToppy from Spotlight, Finder (`/Applications/KeepyToppy.app`), or Terminal:

```bash
/usr/bin/open -a /Applications/KeepyToppy.app
```

> **Tip:** To install into a different directory (for example, `~/Applications` without admin permissions), run:
> ```bash
> make install INSTALL_DIR="$HOME/Applications"
> ```

### Build Without Installing

If you prefer to run KeepyToppy directly from the repository:

```bash
make app
/usr/bin/open -a dist/KeepyToppy.app
```

You can also run `make run` (builds and launches `dist/KeepyToppy.app` in one step) or drag `dist/KeepyToppy.app` into `/Applications` manually.

---

## Permissions Setup

When KeepyToppy launches, a **pin icon** appears in your menu bar (it runs as a menu bar utility with no Dock icon).

1. **Screen Recording (Required)**
   - Used locally by ScreenCaptureKit to render live Retina frames of windows you pin.
   - Click the KeepyToppy menu bar icon → **Grant Access** (or **Open System Settings**), then enable **KeepyToppy** under **System Settings → Privacy & Security → Screen & System Audio Recording**.
   - KeepyToppy automatically detects permission changes while its popover or Settings window is open. (macOS may prompt you to quit and reopen the app on first grant.)

2. **Accessibility (Optional)**
   - **Not required** for pinning windows, Ghost Mode, or global keyboard shortcuts.
   - Only enhances **Focus Original** / double-click so KeepyToppy can unminimize and raise the *exact* window when an app has multiple windows open.
   - Grant anytime from **Settings → Permissions** or **System Settings → Privacy & Security → Accessibility**.

---

## Keyboard Shortcuts

All global shortcuts work system-wide (powered by Carbon `RegisterEventHotKey`, no Input Monitoring permission needed) and can be customized in **Settings → Shortcuts**:

| Action | Default Shortcut | Keys | What It Does |
| --- | :---: | --- | --- |
| **Pin / Unpin Active Window** | `⌃⌥P` | Control + Option + P | Pins the frontmost window, or unpins it if already pinned. |
| **Pick Window on Screen** | `⌃⌥W` | Control + Option + W | Opens the multi-monitor crosshair picker (`Esc` or right-click cancels). |
| **Toggle Click-Through (Ghost Mode)** | `⌃⌥G` | Control + Option + G | Toggles Ghost Mode click-through across pinned windows. |
| **Unpin All Windows** | `⌃⌥⇧P` | Control + Option + Shift + P | Unpins and closes every currently pinned window. |

In **Settings → Shortcuts**, click any binding to record a new combination (must include `⌘`, `⌃`, or `⌥`), press `Delete` to clear a shortcut, `Esc` to cancel recording, or **Reset Defaults** to restore the defaults above.

---

## Working with Pinned Windows

- **Hover** over any pinned window to reveal its translucent toolbar: opacity slider, **Focus Original**, **Pin in Place / Floating PiP** toggle, **Ghost Mode**, **All Spaces**, and **Unpin**.
- **Drag** anywhere on a pinned window to reposition it; drag any edge or corner to resize.
- **Double-click** a pinned window to focus and raise the original window.
- **Right-click** a pinned window for the full context menu (including **Lock Aspect Ratio** and **Float Above All Panels**).
- **Menu bar popover** lets you search all open windows, pin/unpin with one click, control opacity and Ghost Mode per window, and open **Settings…** (`General`, `Shortcuts`, `Permissions`).

---

## Troubleshooting

### Screen Recording says "Not Granted" or stops capturing after rebuilding
`Scripts/build-app.sh` ad-hoc signs `KeepyToppy.app` (`codesign --force --deep --sign -`). Rebuilding generates a new ad-hoc signature, which can cause macOS privacy (TCC) to reject the rebuilt app even if the toggle still looks enabled.

- **Fix:** Open **System Settings → Privacy & Security → Screen & System Audio Recording**, toggle **KeepyToppy** off and back on (or remove it with `−` and re-add `/Applications/KeepyToppy.app`), then relaunch KeepyToppy.
- **CLI alternative:**
  ```bash
  tccutil reset ScreenCapture com.keepytoppy.app
  ```
  (And `tccutil reset Accessibility com.keepytoppy.app` if you also enabled Accessibility.)

### Launching from Terminal
If `open dist/KeepyToppy.app` doesn't launch the bundle you expect (for instance due to a shell alias or LaunchServices pointing to another copy), invoke `/usr/bin/open -a` explicitly:

```bash
/usr/bin/open -a /Applications/KeepyToppy.app
# or for a local build:
/usr/bin/open -a dist/KeepyToppy.app
```

### "Launch KeepyToppy at login" is disabled in Settings
macOS `SMAppService.mainApp` requires running KeepyToppy from a packaged `.app` bundle (`KeepyToppy.app`) rather than a raw SwiftPM binary (`swift run`). Install and launch via `make install` or `make app`.

### Can't click or move a pinned window in Ghost Mode
Ghost Mode intentionally passes all pointer events through to underlying windows. Press `⌃⌥G` (your Ghost Mode shortcut) or click the KeepyToppy menu bar icon to turn Ghost Mode off.

---

## Development

### Makefile Targets

| Command | Description |
| --- | --- |
| `make build` | Compile debug build via SwiftPM |
| `make test` | Run the full unit test suite (`KeepyToppyTests`) |
| `make app` | Build release binary, generate `AppIcon.icns`, assemble & ad-hoc sign `dist/KeepyToppy.app` |
| `make install` | Run `make app` and install into `/Applications/KeepyToppy.app` (override with `INSTALL_DIR=...`) |
| `make run` | Build and launch `dist/KeepyToppy.app` via `/usr/bin/open -a` |
| `make clean` | Remove `.build/` and `dist/` |

### Project Structure

- `Sources/KeepyToppyCore/` — Core library: models (`AppSettings`, `HotkeyShortcut`, `PinnedWindowState`, `WindowInfo`), coordinate geometry, ScreenCaptureKit capture engine, window discovery & focus services, Carbon global hotkey manager, `PinManager` coordinator, and AppKit/SwiftUI UI (`FloatingPinPanel`, `PinSurfaceView`, `WindowPickerOverlay`, `FeedbackToastController`, `MenuBarController`, `SettingsWindowController`).
- `Sources/KeepyToppy/` — Thin executable entry point.
- `Tests/KeepyToppyTests/` — Unit tests covering geometry, window discovery filtering, settings, hotkeys, capture lifecycle, UI behavior, and `PinManager` orchestration.
- `Scripts/build-app.sh` & `Resources/Info.plist` — Release `.app` bundle assembly, programmatic `AppIcon.icns` generation, and ad-hoc signing.
