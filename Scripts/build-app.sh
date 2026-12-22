#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_CONFIG="${1:-release}"
DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/KeepyToppy.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

MODULE_CACHE="$ROOT_DIR/.build/module-cache"
mkdir -p "$MODULE_CACHE" "$ROOT_DIR/.build/tmp"

echo "==> Building KeepyToppy ($BUILD_CONFIG)..."
CLANG_MODULE_CACHE_PATH="$MODULE_CACHE" \
TMPDIR="$ROOT_DIR/.build/tmp" \
swift build \
  --package-path "$ROOT_DIR" \
  -c "$BUILD_CONFIG" \
  --disable-sandbox \
  --cache-path "$ROOT_DIR/.build/spm-cache" \
  --config-path "$ROOT_DIR/.build/spm-config" \
  --security-path "$ROOT_DIR/.build/spm-security" \
  -Xswiftc -module-cache-path -Xswiftc "$MODULE_CACHE" \
  -Xbuild-tools-swiftc -module-cache-path -Xbuild-tools-swiftc "$MODULE_CACHE"

BIN_DIR="$(CLANG_MODULE_CACHE_PATH="$MODULE_CACHE" \
  TMPDIR="$ROOT_DIR/.build/tmp" \
  swift build \
    --package-path "$ROOT_DIR" \
    -c "$BUILD_CONFIG" \
    --disable-sandbox \
    --cache-path "$ROOT_DIR/.build/spm-cache" \
    --config-path "$ROOT_DIR/.build/spm-config" \
    --security-path "$ROOT_DIR/.build/spm-security" \
    -Xswiftc -module-cache-path -Xswiftc "$MODULE_CACHE" \
    -Xbuild-tools-swiftc -module-cache-path -Xbuild-tools-swiftc "$MODULE_CACHE" \
    --show-bin-path)"

BINARY="$BIN_DIR/KeepyToppy"
if [[ ! -f "$BINARY" ]]; then
  echo "Error: compiled binary not found at $BINARY" >&2
  exit 1
fi

echo "==> Assembling $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$BINARY" "$MACOS_DIR/KeepyToppy"
chmod +x "$MACOS_DIR/KeepyToppy"
cp "$ROOT_DIR/Resources/Info.plist" "$CONTENTS_DIR/Info.plist"
printf 'APPL????' > "$CONTENTS_DIR/PkgInfo"

# Generate crisp AppIcon.icns directly using AppKit + ImageIO (no temp-dir tools required)
CLANG_MODULE_CACHE_PATH="$MODULE_CACHE" TMPDIR="$ROOT_DIR/.build/tmp" swift -module-cache-path "$MODULE_CACHE" - "$RESOURCES_DIR/AppIcon.icns" <<'SWIFT'
import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

let outURL = URL(fileURLWithPath: CommandLine.arguments[1])
let sizes = [16, 32, 64, 128, 256, 512, 1024]

guard let destination = CGImageDestinationCreateWithURL(
    outURL as CFURL,
    UTType.icns.identifier as CFString,
    sizes.count,
    nil
) else {
    fputs("Failed to create ICNS destination\n", stderr)
    exit(1)
}

for px in sizes {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: px,
        pixelsHigh: px,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    rep.size = NSSize(width: px, height: px)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    let size = CGFloat(px)
    let rect = NSRect(x: 0, y: 0, width: size, height: size)
    let inset = size * 0.08
    let cardRect = rect.insetBy(dx: inset, dy: inset)
    let radius = size * 0.22

    // Gradient rounded squircle background
    let bgPath = NSBezierPath(roundedRect: cardRect, xRadius: radius, yRadius: radius)
    let gradient = NSGradient(
        starting: NSColor(calibratedRed: 0.16, green: 0.46, blue: 0.98, alpha: 1.0),
        ending: NSColor(calibratedRed: 0.09, green: 0.24, blue: 0.68, alpha: 1.0)
    )!
    gradient.draw(in: bgPath, angle: -55)

    // Layered floating window glyph
    let backWin = NSRect(x: size * 0.22, y: size * 0.22, width: size * 0.42, height: size * 0.36)
    let backPath = NSBezierPath(roundedRect: backWin, xRadius: size * 0.05, yRadius: size * 0.05)
    NSColor.white.withAlphaComponent(0.32).setFill()
    backPath.fill()

    let frontWin = NSRect(x: size * 0.34, y: size * 0.36, width: size * 0.46, height: size * 0.40)
    let frontPath = NSBezierPath(roundedRect: frontWin, xRadius: size * 0.06, yRadius: size * 0.06)
    NSColor.white.withAlphaComponent(0.95).setFill()
    frontPath.fill()

    // Pin badge inside front window
    let pinConfig = NSImage.SymbolConfiguration(pointSize: size * 0.22, weight: .bold)
    if let pinSymbol = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: nil)?.withSymbolConfiguration(pinConfig) {
        let pinSize = NSSize(width: size * 0.26, height: size * 0.26)
        let pinRect = NSRect(
            x: frontWin.midX - pinSize.width / 2,
            y: frontWin.midY - pinSize.height / 2,
            width: pinSize.width,
            height: pinSize.height
        )
        let tinted = NSImage(size: pinSize, flipped: false) { drawRect in
            pinSymbol.draw(in: drawRect)
            NSColor(calibratedRed: 0.12, green: 0.36, blue: 0.88, alpha: 1.0).set()
            drawRect.fill(using: .sourceAtop)
            return true
        }
        tinted.draw(in: pinRect)
    }

    NSGraphicsContext.restoreGraphicsState()

    if let cgImage = rep.cgImage {
        CGImageDestinationAddImage(destination, cgImage, nil)
    }
}

guard CGImageDestinationFinalize(destination) else {
    fputs("Failed to finalize AppIcon.icns\n", stderr)
    exit(1)
}
SWIFT
echo "==> Generated AppIcon.icns"

if command -v codesign >/dev/null 2>&1; then
  echo "==> Ad-hoc signing $APP_BUNDLE..."
  codesign --force --deep --sign - "$APP_BUNDLE"
fi

touch "$APP_BUNDLE"
echo "==> Done! App bundle created at: $APP_BUNDLE"
