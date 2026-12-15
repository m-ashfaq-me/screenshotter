#!/bin/bash
# Builds Screenshotter in release mode, wraps it in Screenshotter.app and signs it.
#
#   scripts/build-app.sh          build build/Screenshotter.app
#   scripts/build-app.sh --run    build, then (re)launch it
#   scripts/build-app.sh --sandbox [--run]
#                                 build build/Screenshotter-Sandbox.app with the
#                                 App Sandbox on, as the Mac App Store requires.
#                                 It has its own bundle ID, so it needs its own
#                                 permission grants and leaves the normal app's alone.
#
# Signing matters here. macOS ties the Screen Recording and Accessibility
# grants to the app's code signature. An ad hoc signature changes on every
# build, so the grants vanish every time you rebuild. Signing every build with
# the same identity keeps them. A free Apple Development certificate is enough:
# Xcode > Settings > Accounts > add your Apple Account > Manage Certificates > +.
#
# Environment:
#   SIGN_IDENTITY   certificate name or hash. Default: the first "Apple
#                   Development" or "Developer ID Application" identity in the
#                   keychain, falling back to ad hoc ("-") with a warning.
#   BUNDLE_ID       default dev.screenshotter.Screenshotter
#   VERSION         default 0.1.0

set -euo pipefail
cd "$(dirname "$0")/.."

RUN=0
SANDBOX=0
for argument in "$@"; do
    case "${argument}" in
        --run) RUN=1 ;;
        --sandbox) SANDBOX=1 ;;
        *) echo "unknown option ${argument}" >&2; exit 64 ;;
    esac
done

APP_NAME="Screenshotter"
BUNDLE_ID="${BUNDLE_ID:-dev.screenshotter.Screenshotter}"
VERSION="${VERSION:-0.1.0}"
APP="build/${APP_NAME}.app"
if [ "${SANDBOX}" = 1 ]; then
    BUNDLE_ID="${BUNDLE_ID}.sandbox"
    APP="build/${APP_NAME}-Sandbox.app"
fi

echo "==> Building (release)"
swift build -c release --product "${APP_NAME}"
BINARY="$(swift build -c release --show-bin-path)/${APP_NAME}"

echo "==> Assembling ${APP}"
rm -rf "${APP}"
mkdir -p "${APP}/Contents/MacOS" "${APP}/Contents/Resources"
cp "${BINARY}" "${APP}/Contents/MacOS/${APP_NAME}"
if [ -f Resources/AppIcon.icns ]; then
    cp Resources/AppIcon.icns "${APP}/Contents/Resources/AppIcon.icns"
fi

cat > "${APP}/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>${APP_NAME}</string>
    <key>CFBundleDisplayName</key><string>${APP_NAME}</string>
    <key>CFBundleExecutable</key><string>${APP_NAME}</string>
    <key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>${VERSION}</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>NSHumanReadableCopyright</key><string>MIT License</string>
</dict>
</plist>
PLIST

IDENTITY="${SIGN_IDENTITY:-}"
if [ -z "${IDENTITY}" ]; then
    IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
        | awk -F'"' '/Apple Development|Developer ID Application/ { print $2; exit }')"
fi
if [ -z "${IDENTITY}" ]; then
    IDENTITY="-"
    echo "warning: no signing certificate found, signing ad hoc." >&2
    echo "         Screen Recording and Accessibility grants will be lost on every rebuild." >&2
    echo "         Create an Apple Development certificate in Xcode > Settings > Accounts," >&2
    echo "         or set SIGN_IDENTITY, then run this script again." >&2
fi

echo "==> Signing with: ${IDENTITY}"
# No sandbox entitlement by default, on purpose: a sandboxed app cannot read
# other apps through the Accessibility API. --sandbox adds it to test that.
if [ "${SANDBOX}" = 1 ]; then
    codesign --force --sign "${IDENTITY}" --identifier "${BUNDLE_ID}" \
        --entitlements Resources/Sandbox.entitlements "${APP}"
else
    codesign --force --sign "${IDENTITY}" --identifier "${BUNDLE_ID}" "${APP}"
fi
codesign --verify --strict "${APP}"

echo "==> Built ${APP}"
codesign -dv "${APP}" 2>&1 | grep -E "^(Identifier|Signature|TeamIdentifier|Authority)" || true

if [ "${RUN}" = 1 ]; then
    pkill -x "${APP_NAME}" 2>/dev/null || true
    sleep 0.3
    open "${APP}"
    echo "==> Launched. Look for the viewfinder icon in the menu bar."
fi
