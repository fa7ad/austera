#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

usage() {
  cat <<EOF
Usage: Scripts/package.sh [VERSION] [--sign-notarize]

Builds Release and zips it to dist/Austera-VERSION-macOS.zip.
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
ZIP="dist/Austera-$VERSION-macOS.zip"
APP="build/Build/Products/Release/Austera.app"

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
ditto -c -k --keepParent "$APP" "$ZIP"

if [ "$NOTARIZE" -eq 1 ]; then
  echo "Submitting $ZIP for notarization (usually a few minutes)"
  xcrun notarytool submit "$ZIP" --keychain-profile "$NOTARY_PROFILE" --wait | tee /dev/stderr \
    | grep -q "status: Accepted" || { echo "error: notarization failed; xcrun notarytool log <id> --keychain-profile $NOTARY_PROFILE" >&2; exit 1; }
  # A zip can't be stapled: staple the app and zip it again.
  xcrun stapler staple "$APP"
  rm "$ZIP" && ditto -c -k --keepParent "$APP" "$ZIP"
  spctl --assess --type execute --verbose "$APP"
  echo "To replace CI's ad-hoc build on the release: gh release upload v$VERSION $ZIP --clobber"
fi

echo "Packaged $ZIP"
