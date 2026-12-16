#!/bin/sh
set -eu
DEST=${1:-$(mktemp -d /tmp/mimi-macos-build.XXXXXX)}
case "$DEST" in /*) ;; *) echo 'Destination must be absolute' >&2; exit 2;; esac
SOURCE=${2:-}
TEST_HOME=${3:-}
SIGN_IDENTITY=${MIMI_CODESIGN_IDENTITY:--}
LOCAL_BUNDLE_ID=org.mimi.superagent.local
BUNDLE_ID=${MIMI_MACOS_BUNDLE_ID:-}
if [ -n "$TEST_HOME" ]; then case "$TEST_HOME" in /*) ;; *) echo "Test home must be absolute" >&2; exit 2;; esac; fi
if [ -z "$BUNDLE_ID" ]; then
  if [ -n "$TEST_HOME" ]; then
    BUNDLE_ID=org.mimi.superagent.test.$(uuidgen | tr '[:upper:]' '[:lower:]')
  elif [ "$SIGN_IDENTITY" = "-" ]; then
    BUNDLE_ID=$LOCAL_BUNDLE_ID
  else
    BUNDLE_ID=com.mimi.macos
  fi
fi
case "$BUNDLE_ID" in
  *[!A-Za-z0-9.-]*|.*|*.|*..*|*[.-]-*|*-.*|-*|*-) echo 'Invalid MIMI_MACOS_BUNDLE_ID' >&2; exit 2;;
esac
MAC_DIR=$(cd "$(dirname "$0")" && pwd)
APP="$DEST/Mimi.app"
if [ -e "$APP" ]; then echo 'Destination already exists' >&2; exit 1; fi
mkdir -p "$APP/Contents/MacOS"
SWIFT_TMP=$(mktemp -d "${TMPDIR:-/tmp}/mimi-swift.XXXXXXXX")
trap 'rm "$SWIFT_TMP/main.swift" && rmdir "$SWIFT_TMP"' EXIT
cp "$MAC_DIR/Mimi.swift" "$SWIFT_TMP/main.swift"
set --
if [ -n "${MIMI_WEBP_DIR:-}" ]; then
  frameworks="$APP/Contents/Frameworks"
  prefix='@executable_path/../Frameworks'
  mkdir -p "$frameworks"
  for lib in libsharpyuv.0.dylib libwebp.7.dylib; do
    target="$frameworks/$lib"
    cp "$MIMI_WEBP_DIR/$lib" "$target"
    chmod u+w "$target"
    install_name_tool -id "$prefix/$lib" "$target"
    if [ "$lib" = libwebp.7.dylib ]; then
      dep=$(otool -L "$target" | sed -n 's/^[[:space:]]*\(.*libsharpyuv\.0\.dylib\) (compatibility.*/\1/p')
      if [ -n "$dep" ]; then
        install_name_tool -change "$dep" "$prefix/libsharpyuv.0.dylib" "$target"
      fi
    fi
    if [ "$SIGN_IDENTITY" = "-" ]; then
      codesign --force --sign - --timestamp=none "$target"
    else
      codesign --force --sign "$SIGN_IDENTITY" --options runtime --timestamp "$target"
    fi
  done
  set -- -D MIMI_WEBP "$frameworks/libwebp.7.dylib"
fi
xcrun --sdk macosx swiftc "$@" -D MIMI_REALTIME -target arm64-apple-macos12.0 -O -framework Cocoa -framework WebKit -framework Quartz -framework MapKit -framework CoreLocation "$SWIFT_TMP/main.swift" "$MAC_DIR"/Realtime/*.swift -o "$APP/Contents/MacOS/Mimi"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Mimi</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleIdentifier</key><string></string>
<key>CFBundleName</key><string>Mimi</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSMinimumSystemVersion</key><string>12.0</string>
<key>CFBundleShortVersionString</key><string>0.1.18</string>
<key>CFBundleVersion</key><string>1812</string>
<key>CFBundleURLTypes</key><array><dict>
<key>CFBundleTypeRole</key><string>Viewer</string>
<key>CFBundleURLName</key><string></string>
<key>CFBundleURLSchemes</key><array><string>mimi</string></array>
</dict></array>
<key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
<key>NSCameraUsageDescription</key><string>Mimi uses the camera only when requested by a feature and approved by you.</string>
<key>NSMicrophoneUsageDescription</key><string>Mimi uses the microphone only when requested by a feature and approved by you.</string>
<key>NSLocationUsageDescription</key><string>Mimi uses your location when you request nearby places or directions.</string>
<key>NSLocationWhenInUseUsageDescription</key><string>Mimi uses your location when you request nearby places or directions.</string>
<key>NSCalendarsUsageDescription</key><string>Mimi accesses your calendar when you request help with events.</string>
<key>NSCalendarsFullAccessUsageDescription</key><string>Mimi accesses your calendar when you request help with events.</string>
<key>NSContactsUsageDescription</key><string>Mimi accesses contacts when you request help finding a contact.</string>
</dict></plist>
PLIST
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $BUNDLE_ID" -c "Set :CFBundleURLTypes:0:CFBundleURLName $BUNDLE_ID" "$APP/Contents/Info.plist"
if [ -n "$TEST_HOME" ]; then
  /usr/libexec/PlistBuddy -c "Add :MimiHome string $TEST_HOME" "$APP/Contents/Info.plist"
fi
ROOT_DIR=$(dirname "$MAC_DIR")
RT_RES="$APP/Contents/Resources/Realtime"
mkdir -p "$RT_RES"
cp "$ROOT_DIR/frontend/web/shared/browser_runtime/pointer-beam.js" "$ROOT_DIR/frontend/web/shared/optical/motion-v4.js" "$RT_RES/"
cp "$ROOT_DIR/frontend/web/shared/optical/sweep05-v45.js" "$ROOT_DIR/tools/realtime/visual_overlay.js" "$RT_RES/"
cp "$MAC_DIR/tools.py" "$APP/Contents/Resources/tools.py"
cp "$MAC_DIR/tool-help.html" "$APP/Contents/Resources/tool-help.html"
if [ -f "$MAC_DIR/AppIcon.icns" ]; then cp "$MAC_DIR/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"; fi
if [ -f "$MAC_DIR/AppIcon-Dark.icns" ]; then cp "$MAC_DIR/AppIcon-Dark.icns" "$APP/Contents/Resources/AppIcon-Dark.icns"; fi
if [ -n "$SOURCE" ]; then
  { [ -f "$SOURCE/backend/deploy/mimi_cli/mimi_harness.py" ] || [ -f "$SOURCE/deploy/mimi_cli/mimi_harness.py" ]; } && [ -f "$SOURCE/frontend/server/app.py" ] || { echo 'Missing Mimi harness or frontend' >&2; exit 1; }
  if find "$SOURCE" -name .git -print -quit | grep -q .; then echo 'Refusing source with Git metadata' >&2; exit 1; fi
  mkdir -p "$APP/Contents/Resources"
  "${MIMI_BUILD_PYTHON:-python3}" "$MAC_DIR/release.py" export-source --source "$SOURCE" --output "$APP/Contents/Resources/source"
  chmod -R a-w "$APP/Contents/Resources/source"
fi
if [ "$SIGN_IDENTITY" = "-" ]; then
  codesign --force --sign - --timestamp=none "$APP"
else
  codesign --force --sign "$SIGN_IDENTITY" --options runtime --timestamp --entitlements "$MAC_DIR/Mimi.entitlements" "$APP"
fi
codesign --verify --deep --strict "$APP"
printf 'Built %s\n' "$APP"
