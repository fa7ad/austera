#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

usage() {
  cat <<EOF
Usage: Scripts/package.sh [VERSION] [--sign-notarize]

Builds Release and packages it as dist/Austera-VERSION-macOS.dmg (the app plus an
Applications shortcut to drag it onto).
VERSION defaults to \`git describe --tags --always --dirty\`.

  --sign-notarize  Sign with your Developer ID Application identity, notarize and staple,
                   so Gatekeeper accepts it. Needs a notarytool keychain profile
                   (NOTARY_PROFILE, default austera-notary), created once with
                   \`xcrun notarytool store-credentials austera-notary --apple-id ... --team-id ...\`.
EOF
}

VERSION=""
NOTARIZE=0
NOTARY_PROFILE="${NOTARY_PROFILE:-austera-notary}"
DEVELOPER_ID="Developer ID Application"
while [ $# -gt 0 ]; do
  case "$1" in
    --sign-notarize) NOTARIZE=1; shift ;;
    -h|--help)       usage; exit 0 ;;
    -*)              usage >&2; exit 1 ;;
    *)               VERSION="$1"; shift ;;
  esac
done
[ -n "$VERSION" ] || VERSION="$(git describe --tags --always --dirty 2>/dev/null || echo dev)"
DMG="dist/Austera-$VERSION-macOS.dmg"
APP="build/Build/Products/Release/Austera.app"
STAGING="$(mktemp -d)"
trap 'rm -rf "$STAGING"' EXIT

if [ "$NOTARIZE" -eq 1 ]; then
  security find-identity -v -p codesigning | grep -q "$DEVELOPER_ID" \
    || { echo "error: no '$DEVELOPER_ID' identity in the keychain" >&2; exit 1; }
  xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1 \
    || { echo "error: notarytool profile '$NOTARY_PROFILE' missing; see --help" >&2; exit 1; }
  # Notarization rejects the get-task-allow entitlement Xcode otherwise injects.
  Scripts/build.sh Release -- CODE_SIGN_STYLE=Manual "CODE_SIGN_IDENTITY=$DEVELOPER_ID" \
    OTHER_CODE_SIGN_FLAGS=--timestamp CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO
else
  Scripts/build.sh Release
fi

rm -rf dist && mkdir -p dist
ditto "$APP" "$STAGING/Austera.app"
ln -s /Applications "$STAGING/Applications"
hdiutil create -quiet -volname Austera -srcfolder "$STAGING" -ov -format UDZO "$DMG"

if [ "$NOTARIZE" -eq 1 ]; then
  codesign --sign "$DEVELOPER_ID" --timestamp "$DMG"
  echo "Submitting $DMG for notarization (usually a few minutes)"
  xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait | tee /dev/stderr \
    | grep "status: Accepted" >/dev/null || { echo "error: notarization failed; xcrun notarytool log <id> --keychain-profile $NOTARY_PROFILE" >&2; exit 1; }
  xcrun stapler staple "$DMG"
  spctl --assess --type open --context context:primary-signature --verbose "$DMG"
  echo "To replace CI's ad-hoc build on the release: gh release upload v$VERSION $DMG --clobber"
fi

echo "Packaged $DMG"
