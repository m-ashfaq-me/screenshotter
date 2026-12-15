#!/bin/bash
# Builds a release, signs it for Sparkle, and writes the appcast the app
# checks for updates. With --publish it also tags the commit and creates the
# GitHub release; without it, it prints the commands so you can look first.
#
#   scripts/release.sh 0.2.0                      build, sign, write appcast
#   scripts/release.sh 0.2.0 --notes notes.md     with release notes
#   scripts/release.sh 0.2.0 --notes notes.md --publish
#
# Release notes: one change per line, "- " in front of each. They show in
# the update window and on the GitHub release.
#
# One-time setup, before the first release:
#
#   1. Make the signing keys. The private key goes into your login keychain;
#      the public key is printed:
#        .build/artifacts/sparkle/Sparkle/bin/generate_keys
#      (Run `swift package resolve` first if that path does not exist.)
#   2. Put the public key in Resources/SparklePublicKey.txt and commit it.
#      Every build from then on checks for updates.
#   3. Back the private key up somewhere safe, outside the repository:
#        .build/artifacts/sparkle/Sparkle/bin/generate_keys -x sparkle-private-key
#      Lose it and installed copies can never be updated again.
#
# Environment, for CI or a key kept outside the keychain:
#   SPARKLE_PRIVATE_KEY_FILE  sign with this key file instead of the keychain
#   SPARKLE_PUBLIC_KEY        use instead of Resources/SparklePublicKey.txt
#
# The app looks for appcast.xml on the latest GitHub release, so every
# release must carry one (--publish attaches it). That address only works
# for other people once the repository is public.

set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=""
NOTES=""
PUBLISH=0
while [ $# -gt 0 ]; do
    case "$1" in
        --notes) NOTES="$2"; shift 2 ;;
        --publish) PUBLISH=1; shift ;;
        -*) echo "unknown option $1" >&2; exit 64 ;;
        *) VERSION="$1"; shift ;;
    esac
done
if ! [[ "${VERSION}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "usage: scripts/release.sh X.Y.Z [--notes FILE] [--publish]" >&2
    exit 64
fi
TAG="v${VERSION}"

if [ -z "${SPARKLE_PUBLIC_KEY:-}" ] && [ ! -s Resources/SparklePublicKey.txt ]; then
    echo "error: Resources/SparklePublicKey.txt is missing. See the setup steps at the top of this script." >&2
    exit 1
fi
if [ -n "$(git status --porcelain)" ]; then
    echo "error: commit or set aside your changes first, so the release matches a commit." >&2
    exit 1
fi
if git rev-parse -q --verify "refs/tags/${TAG}" >/dev/null; then
    echo "error: ${TAG} already exists." >&2
    exit 1
fi
if [ -n "${NOTES}" ] && [ ! -f "${NOTES}" ]; then
    echo "error: no notes file at ${NOTES}" >&2
    exit 1
fi

REPO="$(git remote get-url origin | sed -E 's#^(git@github.com:|https://github.com/)##; s#\.git$##')"
SPARKLE_BIN=".build/artifacts/sparkle/Sparkle/bin"
OUT="build/release/${VERSION}"
ZIP_NAME="Screenshotter-${VERSION}.zip"

echo "==> Building ${VERSION}"
# Universal, so it runs on Intel Macs too.
VERSION="${VERSION}" UNIVERSAL=1 scripts/build-app.sh
BUILD_NUMBER="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' build/Screenshotter.app/Contents/Info.plist)"
if ! /usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' build/Screenshotter.app/Contents/Info.plist >/dev/null 2>&1; then
    echo "error: the build has no update key, so it could never update itself." >&2
    exit 1
fi

echo "==> Packing and signing"
rm -rf "${OUT}"
mkdir -p "${OUT}"
ditto -c -k --sequesterRsrc --keepParent build/Screenshotter.app "${OUT}/${ZIP_NAME}"
# Prints: sparkle:edSignature="..." length="..."
KEY_ARGS=()
if [ -n "${SPARKLE_PRIVATE_KEY_FILE:-}" ]; then
    KEY_ARGS=(--ed-key-file "${SPARKLE_PRIVATE_KEY_FILE}")
fi
SIGNATURE="$("${SPARKLE_BIN}/sign_update" ${KEY_ARGS[@]+"${KEY_ARGS[@]}"} "${OUT}/${ZIP_NAME}")"

# Release notes: the file as written for GitHub, and as a list for the update window.
NOTES_FILE="${OUT}/notes.md"
if [ -n "${NOTES}" ]; then
    cp "${NOTES}" "${NOTES_FILE}"
else
    echo "Screenshotter ${VERSION}" > "${NOTES_FILE}"
fi
NOTES_HTML="<ul>"
while IFS= read -r line || [ -n "${line}" ]; do
    line="${line#- }"
    [ -z "${line}" ] && continue
    line="${line//&/&amp;}"; line="${line//</&lt;}"; line="${line//>/&gt;}"
    NOTES_HTML="${NOTES_HTML}<li>${line}</li>"
done < "${NOTES_FILE}"
NOTES_HTML="${NOTES_HTML}</ul>"

cat > "${OUT}/appcast.xml" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Screenshotter</title>
    <item>
      <title>Version ${VERSION}</title>
      <pubDate>$(LC_ALL=C date -u "+%a, %d %b %Y %H:%M:%S +0000")</pubDate>
      <sparkle:version>${BUILD_NUMBER}</sparkle:version>
      <sparkle:shortVersionString>${VERSION}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>
      <description><![CDATA[${NOTES_HTML}]]></description>
      <enclosure url="https://github.com/${REPO}/releases/download/${TAG}/${ZIP_NAME}" type="application/octet-stream" ${SIGNATURE} />
    </item>
  </channel>
</rss>
XML

echo "==> Ready in ${OUT}: ${ZIP_NAME}, appcast.xml, notes.md (build ${BUILD_NUMBER})"

PUBLISH_COMMANDS=(
    "git tag -a ${TAG} -m 'Screenshotter ${VERSION}'"
    "git push origin ${TAG}"
    "gh release create ${TAG} '${OUT}/${ZIP_NAME}' '${OUT}/appcast.xml' --title 'Screenshotter ${VERSION}' --notes-file '${NOTES_FILE}'"
)
if [ "${PUBLISH}" = 1 ]; then
    echo "==> Publishing ${TAG}"
    for command in "${PUBLISH_COMMANDS[@]}"; do eval "${command}"; done
    echo "==> Released. Installed copies will see ${VERSION} at their next check."
else
    echo "To publish, run again with --publish, or by hand:"
    for command in "${PUBLISH_COMMANDS[@]}"; do echo "  ${command}"; done
fi
