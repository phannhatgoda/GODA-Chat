#!/usr/bin/env bash
set -euo pipefail

APP_NAME="GODA Chat"
ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
BUILD_DIR="$ROOT_DIR/build"
DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
ICONSET_DIR="$BUILD_DIR/AppIcon.iconset"
INSTALL_APP="/Applications/$APP_NAME.app"

VERSION="${VERSION:-1.1.0}"
BUILD_NUMBER="${BUILD_NUMBER:-$(date +%Y%m%d%H)}"
GITHUB_REPO="${GITHUB_REPO:-phannhatgoda/GODA-Chat}"

DO_INSTALL=0
DO_DIST=0
for arg in "$@"; do
  case "$arg" in
    --install) DO_INSTALL=1 ;;
    --dist) DO_DIST=1 ;;
  esac
done

rm -rf "$BUILD_DIR"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources" "$ICONSET_DIR"

echo "1/4 Generating GODA Chat icon..."
swift - "$ICONSET_DIR" <<'SWIFT'
import AppKit

let outDir = CommandLine.arguments[1]
let sizes: [(Int, String)] = [
    (16, "icon_16x16.png"),
    (32, "icon_16x16@2x.png"),
    (32, "icon_32x32.png"),
    (64, "icon_32x32@2x.png"),
    (128, "icon_128x128.png"),
    (256, "icon_128x128@2x.png"),
    (256, "icon_256x256.png"),
    (512, "icon_256x256@2x.png"),
    (512, "icon_512x512.png"),
    (1024, "icon_512x512@2x.png"),
]

func renderIcon(size: Int) -> Data? {
    let s = CGFloat(size)
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: size,
        pixelsHigh: size,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    let rect = NSRect(x: s * 0.08, y: s * 0.08, width: s * 0.84, height: s * 0.84)
    let bgPath = NSBezierPath(roundedRect: rect, xRadius: s * 0.22, yRadius: s * 0.22)
    // Official GODA v3.1 Midnight Royal Navy -> Royal Blue
    let gradient = NSGradient(colors: [
        NSColor(calibratedRed: 0.075, green: 0.133, blue: 0.282, alpha: 1.0), // #132248
        NSColor(calibratedRed: 0.118, green: 0.251, blue: 0.686, alpha: 1.0), // #1E40AF
    ])!
    gradient.draw(in: bgPath, angle: -45)

    // Official Champagne Gold v2 rim (#F0B55C)
    NSColor(calibratedRed: 0.941, green: 0.710, blue: 0.361, alpha: 0.72).setStroke()
    bgPath.lineWidth = max(1, s * 0.025)
    bgPath.stroke()

    let bubbleRect = NSRect(x: s * 0.24, y: s * 0.30, width: s * 0.52, height: s * 0.42)
    let bubble = NSBezierPath(roundedRect: bubbleRect, xRadius: s * 0.14, yRadius: s * 0.14)
    NSColor.white.withAlphaComponent(0.96).setFill()
    bubble.fill()

    let tail = NSBezierPath()
    tail.move(to: NSPoint(x: s * 0.34, y: s * 0.32))
    tail.line(to: NSPoint(x: s * 0.27, y: s * 0.20))
    tail.line(to: NSPoint(x: s * 0.46, y: s * 0.31))
    tail.close()
    tail.fill()

    let symConfig = NSImage.SymbolConfiguration(pointSize: s * 0.22, weight: .bold)
    if let sym = NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil)?
        .withSymbolConfiguration(symConfig) {
        let tinted = NSImage(size: sym.size)
        tinted.lockFocus()
        NSColor(calibratedRed: 0.90, green: 0.62, blue: 0.10, alpha: 1.0).set()
        NSRect(origin: .zero, size: sym.size).fill()
        sym.draw(in: NSRect(origin: .zero, size: sym.size), from: .zero, operation: .destinationIn, fraction: 1.0)
        tinted.unlockFocus()
        let imgRect = NSRect(
            x: (s - sym.size.width) / 2,
            y: bubbleRect.midY - sym.size.height / 2,
            width: sym.size.width,
            height: sym.size.height
        )
        tinted.draw(in: imgRect)
    }

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

for (sz, name) in sizes {
    if let data = renderIcon(size: sz) {
        try? data.write(to: URL(fileURLWithPath: "\(outDir)/\(name)"))
    }
}
SWIFT
iconutil -c icns "$ICONSET_DIR" -o "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
rm -rf "$ICONSET_DIR"

echo "2/4 Compiling GODA Chat v$VERSION ($BUILD_NUMBER) (arm64)..."
SDK_PATH="$(xcrun --show-sdk-path)"
EXTRA_FRAMEWORKS=()
if [ -d "$SDK_PATH/System/Library/Frameworks/FoundationModels.framework" ]; then
    EXTRA_FRAMEWORKS+=(-Xlinker -weak_framework -Xlinker FoundationModels)
fi

swiftc \
  -O \
  -swift-version 5 \
  -target arm64-apple-macosx15.0 \
  -parse-as-library \
  -framework SwiftUI \
  -framework AppKit \
  -framework WebKit \
  -framework UserNotifications \
  -framework LocalAuthentication \
  -framework ServiceManagement \
  -framework Security \
  -framework CryptoKit \
  -framework UniformTypeIdentifiers \
  -framework AVFoundation \
  -framework Speech \
  -framework CoreAudio \
  -framework AudioToolbox \
  -framework CoreMedia \
  -framework ScreenCaptureKit \
  -framework ApplicationServices \
  -framework AuthenticationServices \
  -framework EventKit \
  -framework Network \
  -framework IOKit \
  -framework PDFKit \
  -framework Vision \
  -lsqlite3 \
  "${EXTRA_FRAMEWORKS[@]}" \
  "$ROOT_DIR"/Sources/*.swift \
  -o "$APP_BUNDLE/Contents/MacOS/$APP_NAME"

echo "3/4 Packaging Info.plist & code signing..."
cp "$ROOT_DIR/Resources/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$APP_BUNDLE/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$APP_BUNDLE/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :GODAGitHubRepo $GITHUB_REPO" "$APP_BUNDLE/Contents/Info.plist" 2>/dev/null \
  || /usr/libexec/PlistBuddy -c "Add :GODAGitHubRepo string $GITHUB_REPO" "$APP_BUNDLE/Contents/Info.plist"

SIGN_IDENTITY="${CODESIGN_IDENTITY:-}"
if [ -z "$SIGN_IDENTITY" ]; then
  SIGN_IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null | grep "Developer ID Application" | head -n 1 | sed -E 's/.*"([^"]+)".*/\1/' || true)
fi
if [ -z "$SIGN_IDENTITY" ]; then
  if security find-identity -p codesigning 2>/dev/null | grep -q '"GODA ONE Code Signing"'; then
    SIGN_IDENTITY="GODA ONE Code Signing"
  fi
fi
if [ -n "$SIGN_IDENTITY" ]; then
  echo "   Signing with persistent identity: $SIGN_IDENTITY"
  codesign --force --deep --sign "$SIGN_IDENTITY" "$APP_BUNDLE"
else
  echo "   Signing ad-hoc (no persistent code-signing identity found)"
  codesign --force --deep --sign - "$APP_BUNDLE"
fi

if [ "$DO_DIST" -eq 1 ]; then
  echo "Packaging distributables (.zip + .dmg)..."
  mkdir -p "$DIST_DIR"
  ZIP_PATH="$DIST_DIR/GODA-Chat-$VERSION.zip"
  DMG_PATH="$DIST_DIR/GODA-Chat-$VERSION.dmg"
  DMG_STAGE="$BUILD_DIR/dmg-stage"
  rm -f "$ZIP_PATH" "$DMG_PATH"
  rm -rf "$DMG_STAGE"
  mkdir -p "$DMG_STAGE"

  ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$ZIP_PATH"
  cp -R "$APP_BUNDLE" "$DMG_STAGE/$APP_NAME.app"
  ln -s /Applications "$DMG_STAGE/Applications"
  hdiutil create -volname "$APP_NAME" -srcfolder "$DMG_STAGE" -ov -format UDZO "$DMG_PATH" >/dev/null
  rm -rf "$DMG_STAGE"
  echo "Created: $ZIP_PATH"
  echo "Created: $DMG_PATH"
fi

if [ "$DO_INSTALL" -eq 1 ]; then
  echo "4/4 Installing to $INSTALL_APP..."
  pkill -x "$APP_NAME" 2>/dev/null || true
  sleep 0.4
  rm -rf "$INSTALL_APP"
  cp -R "$APP_BUNDLE" "$INSTALL_APP"
  echo "DONE: $INSTALL_APP (v$VERSION)"
else
  echo "4/4 Built at: $APP_BUNDLE (v$VERSION)"
fi
