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
#   UNIVERSAL       1 builds for Apple silicon and Intel in one app, as
#                   releases do. Default 0: this Mac's architecture only.
#   VERSION         default: the latest vX.Y.Z git tag without the v, else 0.1.0
#   BUILD_NUMBER    default: the number of commits, so every build of a newer
#                   commit counts as newer (Sparkle compares this one)
#   SPARKLE_FEED_URL  where the app looks for updates. Default: appcast.xml on
#                   the latest GitHub release of the origin repository.
#   SPARKLE_PUBLIC_KEY  the EdDSA public key updates must be signed with.
#                   Default: Resources/SparklePublicKey.txt. Without one the
#                   app is built with updates off. See scripts/release.sh.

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
if [ -z "${VERSION:-}" ]; then
    TAG="$(git describe --tags --abbrev=0 --match 'v[0-9]*' 2>/dev/null || true)"
    VERSION="${TAG#v}"
    VERSION="${VERSION:-0.1.0}"
fi
BUILD_NUMBER="${BUILD_NUMBER:-$(git rev-list --count HEAD 2>/dev/null || echo 1)}"

# Updates. Off in the sandbox build: that one is for the App Store, which
# does the updating itself and does not allow an app to replace itself.
FEED_URL=""
PUBLIC_KEY=""
if [ "${SANDBOX}" = 0 ]; then
    if [ -n "${SPARKLE_FEED_URL:-}" ]; then
        FEED_URL="${SPARKLE_FEED_URL}"
    else
        REPO="$(git remote get-url origin 2>/dev/null | sed -E 's#^(git@github.com:|https://github.com/)##; s#\.git$##')"
        if [ -n "${REPO}" ]; then
            FEED_URL="https://github.com/${REPO}/releases/latest/download/appcast.xml"
        fi
    fi
    PUBLIC_KEY="${SPARKLE_PUBLIC_KEY:-}"
    if [ -z "${PUBLIC_KEY}" ] && [ -f Resources/SparklePublicKey.txt ]; then
        PUBLIC_KEY="$(tr -d '[:space:]' < Resources/SparklePublicKey.txt)"
    fi
    if [ -z "${PUBLIC_KEY}" ] || [ -z "${FEED_URL}" ]; then
        echo "warning: no Sparkle public key or feed, so this build will not check for updates." >&2
        echo "         See scripts/release.sh to set one up." >&2
        FEED_URL=""
        PUBLIC_KEY=""
    fi
fi
APP="build/${APP_NAME}.app"
if [ "${SANDBOX}" = 1 ]; then
    BUNDLE_ID="${BUNDLE_ID}.sandbox"
    APP="build/${APP_NAME}-Sandbox.app"
fi

ARCH_ARGS=()
if [ "${UNIVERSAL:-0}" = 1 ]; then
    ARCH_ARGS=(--arch arm64 --arch x86_64)
fi
echo "==> Building (release${ARCH_ARGS[*]:+, universal})"
swift build -c release ${ARCH_ARGS[@]+"${ARCH_ARGS[@]}"} --product "${APP_NAME}"
BINARY="$(swift build -c release ${ARCH_ARGS[@]+"${ARCH_ARGS[@]}"} --show-bin-path)/${APP_NAME}"

echo "==> Assembling ${APP}"
rm -rf "${APP}"
mkdir -p "${APP}/Contents/MacOS" "${APP}/Contents/Resources" "${APP}/Contents/Frameworks"
cp "${BINARY}" "${APP}/Contents/MacOS/${APP_NAME}"
# The app links Sparkle, so every build carries it, the sandbox one too.
# ditto keeps the framework's symlinks intact.
ditto "$(dirname "${BINARY}")/Sparkle.framework" "${APP}/Contents/Frameworks/Sparkle.framework"
# Its XPC services are only for sandboxed apps that update themselves.
rm -rf "${APP}/Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices"
rm -f "${APP}/Contents/Frameworks/Sparkle.framework/XPCServices"
install_name_tool -add_rpath "@executable_path/../Frameworks" "${APP}/Contents/MacOS/${APP_NAME}"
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
    <key>CFBundleVersion</key><string>${BUILD_NUMBER}</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>NSHumanReadableCopyright</key><string>MIT License</string>
${FEED_URL:+    <key>SUFeedURL</key><string>${FEED_URL}</string>
    <key>SUPublicEDKey</key><string>${PUBLIC_KEY}</string>
}</dict>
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
# Inside out: Sparkle's helpers, then the framework, then the app. Every
# piece with the same identity, so the updater may replace the app.
SPARKLE="${APP}/Contents/Frameworks/Sparkle.framework"
codesign --force --sign "${IDENTITY}" "${SPARKLE}/Versions/B/Autoupdate"
codesign --force --sign "${IDENTITY}" "${SPARKLE}/Versions/B/Updater.app"
codesign --force --sign "${IDENTITY}" "${SPARKLE}"
# No sandbox entitlement by default, on purpose: a sandboxed app cannot read
# other apps through the Accessibility API. --sandbox adds it to test that.
if [ "${SANDBOX}" = 1 ]; then
    codesign --force --sign "${IDENTITY}" --identifier "${BUNDLE_ID}" \
        --entitlements Resources/Sandbox.entitlements "${APP}"
else
    codesign --force --sign "${IDENTITY}" --identifier "${BUNDLE_ID}" "${APP}"
fi
codesign --verify --strict "${APP}"

echo "==> Built ${APP} (version ${VERSION}, build ${BUILD_NUMBER})"
if [ -n "${FEED_URL}" ]; then
    echo "    updates from ${FEED_URL}"
else
    echo "    updates off"
fi
codesign -dv "${APP}" 2>&1 | grep -E "^(Identifier|Signature|TeamIdentifier|Authority)" || true

if [ "${RUN}" = 1 ]; then
    pkill -x "${APP_NAME}" 2>/dev/null || true
    sleep 0.3
    open "${APP}"
    echo "==> Launched. Look for the viewfinder icon in the menu bar."
fi
