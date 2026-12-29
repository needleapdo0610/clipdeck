#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_BUNDLE="/Applications/Clipdeck.app"
BUILD_DIR="$ROOT_DIR/.build/release"

echo "==> Building Clipdeck & clipdeck-mcp (release)..."
cd "$ROOT_DIR"
swift build -c release --disable-sandbox

# The Translation framework only reports installed language packs when the binary records a recent SDK.
vtool -set-build-version macos 15.0 27.0 -replace -output "$BUILD_DIR/Clipdeck" "$BUILD_DIR/Clipdeck"
codesign --remove-signature "$BUILD_DIR/Clipdeck" 2>/dev/null || true

echo "==> Generating procedural AppIcon.icns..."
ICON_TMP="$(mktemp -d)"
trap 'rm -rf "$ICON_TMP"' EXIT

cat << 'SWIFT_EOF' > "$ICON_TMP/gen_icon.swift"
import AppKit

let iconset = CommandLine.arguments[1]
let sizes = [16, 32, 64, 128, 256, 512, 1024]

func drawIcon(px: Int) -> Data? {
    let size = NSSize(width: px, height: px)
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    let rect = NSRect(origin: .zero, size: size)
    let inset = rect.insetBy(dx: CGFloat(px) * 0.08, dy: CGFloat(px) * 0.08)
    let radius = inset.width * 0.22
    let bgPath = NSBezierPath(roundedRect: inset, xRadius: radius, yRadius: radius)

    // Deep Nord smoked slate gradient
    let grad = NSGradient(
        starting: NSColor(calibratedRed: 0.10, green: 0.13, blue: 0.18, alpha: 1.0),
        ending: NSColor(calibratedRed: 0.05, green: 0.07, blue: 0.10, alpha: 1.0)
    )!
    grad.draw(in: bgPath, angle: -90)

    NSColor.white.withAlphaComponent(0.18).setStroke()
    bgPath.lineWidth = max(1, CGFloat(px) * 0.015)
    bgPath.stroke()

    // Layered frosted cards glyph
    let w = inset.width
    let cardW = w * 0.56
    let cardH = w * 0.34
    let r = w * 0.07

    let backCard = NSRect(x: inset.midX - cardW * 0.42, y: inset.midY - cardH * 0.22, width: cardW, height: cardH)
    let backPath = NSBezierPath(roundedRect: backCard, xRadius: r, yRadius: r)
    NSColor(calibratedRed: 0.533, green: 0.753, blue: 0.816, alpha: 0.32).setFill()
    backPath.fill()

    let frontCard = NSRect(x: inset.midX - cardW * 0.56, y: inset.midY - cardH * 0.62, width: cardW, height: cardH)
    let frontPath = NSBezierPath(roundedRect: frontCard, xRadius: r, yRadius: r)
    NSColor(calibratedRed: 0.533, green: 0.753, blue: 0.816, alpha: 0.90).setFill()
    frontPath.fill()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

for px in sizes {
    guard let data = drawIcon(px: px) else { continue }
    let map: [(Int, String)] = [
        (16, "icon_16x16.png"),
        (32, "icon_16x16@2x.png"),
        (32, "icon_32x32.png"),
        (64, "icon_32x32@2x.png"),
        (128, "icon_128x128.png"),
        (256, "icon_128x128@2x.png"),
        (256, "icon_256x256.png"),
        (512, "icon_256x256@2x.png"),
        (512, "icon_512x512.png"),
        (1024, "icon_512x512@2x.png")
    ]
    for (targetPx, filename) in map where targetPx == px {
        try? data.write(to: URL(fileURLWithPath: "\(iconset)/\(filename)"))
    }
}
SWIFT_EOF

mkdir -p "$ICON_TMP/AppIcon.iconset"
swift "$ICON_TMP/gen_icon.swift" "$ICON_TMP/AppIcon.iconset"
iconutil -c icns "$ICON_TMP/AppIcon.iconset" -o "$ICON_TMP/AppIcon.icns"

# Assemble and sign in a staging bundle first, so a failed build or signature never touches the installed app.
STAGE_BUNDLE="$ROOT_DIR/.build/stage/Clipdeck.app"
echo "==> Assembling $STAGE_BUNDLE..."
rm -rf "$ROOT_DIR/.build/stage" "$ROOT_DIR/dist"
mkdir -p "$STAGE_BUNDLE/Contents/MacOS" "$STAGE_BUNDLE/Contents/Resources"

cp "$BUILD_DIR/Clipdeck" "$STAGE_BUNDLE/Contents/MacOS/Clipdeck"
cp "$BUILD_DIR/clipdeck-mcp" "$STAGE_BUNDLE/Contents/MacOS/clipdeck-mcp"
cp "$BUILD_DIR/clipdeck-cli" "$STAGE_BUNDLE/Contents/MacOS/clipdeck-cli"
cp "$ICON_TMP/AppIcon.icns" "$STAGE_BUNDLE/Contents/Resources/AppIcon.icns"

cat << 'PLIST_EOF' > "$STAGE_BUNDLE/Contents/Info.plist"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>Clipdeck</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>io.clipdeck.app</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Clipdeck</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST_EOF

# Ad-hoc by default; set CODESIGN_IDENTITY to a local certificate name for a stable signature.
CODESIGN_IDENTITY="${CODESIGN_IDENTITY:--}"
echo "==> Signing $STAGE_BUNDLE with identity: $CODESIGN_IDENTITY..."
codesign --force --deep --sign "$CODESIGN_IDENTITY" --timestamp=none "$STAGE_BUNDLE"
codesign --verify --deep --strict "$STAGE_BUNDLE"

# Never install an ad-hoc build over the installed app: its signature changes on every build and
# macOS forgets the Accessibility permission. Set CODESIGN_IDENTITY to a certificate to install.
if [ "$CODESIGN_IDENTITY" = "-" ] || codesign -dv "$STAGE_BUNDLE" 2>&1 | grep -q "Signature=adhoc"; then
    mkdir -p "$ROOT_DIR/dist"
    mv "$STAGE_BUNDLE" "$ROOT_DIR/dist/Clipdeck.app"
    echo "==> Built ad-hoc dist/Clipdeck.app. Not installed: set CODESIGN_IDENTITY to a signing certificate to install."
    exit 0
fi

WAS_RUNNING=0
if pgrep -x Clipdeck >/dev/null; then WAS_RUNNING=1; fi
BACKUP="$ROOT_DIR/.build/stage/Clipdeck.backup.app"
reopen() {
    # Whatever happened, never leave Clipdeck quit.
    if [ "$WAS_RUNNING" = "1" ] && ! pgrep -x Clipdeck >/dev/null; then
        if [ ! -d "$APP_BUNDLE" ] && [ -d "$BACKUP" ]; then mv "$BACKUP" "$APP_BUNDLE"; fi
        open "$APP_BUNDLE" || true
    fi
}
trap 'reopen; rm -rf "$ICON_TMP"' EXIT

echo "==> Stopping existing Clipdeck instance (if any)..."
pkill -x Clipdeck 2>/dev/null || true
sleep 0.3
rm -rf "$BACKUP"
if [ -d "$APP_BUNDLE" ]; then mv "$APP_BUNDLE" "$BACKUP"; fi
if ! mv "$STAGE_BUNDLE" "$APP_BUNDLE"; then
    echo "Install failed; restoring the previous app." >&2
    rm -rf "$APP_BUNDLE"
    if [ -d "$BACKUP" ]; then mv "$BACKUP" "$APP_BUNDLE"; fi
    exit 1
fi
rm -rf "$BACKUP"
echo "==> Installed $APP_BUNDLE"
open "$APP_BUNDLE"
WAS_RUNNING=0
echo "==> Done: $APP_BUNDLE"
