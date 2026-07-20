#!/bin/bash
# Build FrameScope.app (no Xcode required) and sign it.
#
#   ./scripts/build_app.sh            # build + ad-hoc sign (runs locally)
#   ./scripts/build_app.sh sign       # build + Developer ID sign + hardened runtime
#
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT="$(pwd)"
APP_NAME="FrameScope"
BIN_NAME="FrameScopeApp"
BUNDLE_ID="app.framescope.desktop"
DEV_ID="${FRAMESCOPE_DEV_ID:-Developer ID Application: WUYI CHEN (M75T74PTC4)}"
MODE="${1:-adhoc}"

echo "▸ Building release binary…"
swift build -c release --product "$BIN_NAME"

BIN_PATH="$(swift build -c release --product "$BIN_NAME" --show-bin-path)"
APP="$ROOT/dist/$APP_NAME.app"
CONTENTS="$APP/Contents"

echo "▸ Assembling $APP_NAME.app…"
rm -rf "$APP"
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources"
cp "$BIN_PATH/$BIN_NAME" "$CONTENTS/MacOS/$BIN_NAME"
cp "$ROOT/Resources/Info.plist" "$CONTENTS/Info.plist"
[ -f "$ROOT/Resources/AppIcon.icns" ] && cp "$ROOT/Resources/AppIcon.icns" "$CONTENTS/Resources/AppIcon.icns"

# SwiftPM emits the FrameKit resource bundle next to the binary — it holds the
# report fonts, which the app reads via Bundle.module.
for b in "$BIN_PATH"/*_FrameKit.bundle; do
    [ -e "$b" ] || continue
    cp -R "$b" "$CONTENTS/Resources/"
    dest="$CONTENTS/Resources/$(basename "$b")"
    # SwiftPM's resource bundle is a flat bundle with no Info.plist, which
    # codesign refuses to seal. Give it a minimal one so it's a valid shallow
    # bundle (the resources stay at the root, where Bundle.module finds them).
    if [ ! -f "$dest/Info.plist" ]; then
        cat > "$dest/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID.resources</string>
  <key>CFBundleName</key><string>FrameKit</string>
  <key>CFBundlePackageType</key><string>BNDL</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
</dict></plist>
PLIST
    fi
done

printf 'APPL????' > "$CONTENTS/PkgInfo"

if [ "$MODE" = "sign" ]; then
    echo "▸ Signing with Developer ID + hardened runtime…"
    for b in "$CONTENTS/Resources"/*.bundle; do
        [ -e "$b" ] && codesign --force --timestamp --options runtime --sign "$DEV_ID" "$b"
    done
    codesign --force --timestamp --options runtime \
        --identifier "$BUNDLE_ID" --sign "$DEV_ID" "$APP"
    echo "▸ Verifying signature…"
    codesign --verify --strict --verbose=2 "$APP"
    codesign -dv "$APP" 2>&1 | grep -E "Authority|TeamIdentifier|flags" || true
    spctl --assess --type execute --verbose=4 "$APP" 2>&1 || \
        echo "  (spctl reject is expected until notarized)"
else
    echo "▸ Ad-hoc signing (local run only)…"
    for b in "$CONTENTS/Resources"/*.bundle; do
        [ -e "$b" ] && codesign --force --sign - "$b"
    done
    codesign --force --sign - "$APP"
fi

echo "✓ Built: $APP"
