#!/usr/bin/env bash
# Builds a Developer ID signed, notarized and stapled dist/Skill-Atlas-<version>.dmg.
#
# One-time setup: store notarization credentials in the keychain.
#
#   xcrun notarytool store-credentials <profile> --apple-id <your Apple ID> --team-id <team id>
#
# Usage:
#   NOTARY_PROFILE=<profile> scripts/release.sh             # build, notarize, staple
#   NOTARY_PROFILE=<profile> scripts/release.sh --publish   # same, then create GitHub release v<version>
#
# The version is set at the top of build-app.sh.
set -euo pipefail
cd "$(dirname "$0")/.."

fail() { echo "error: $*" >&2; exit 1; }
log() { echo "==> $*"; }

[[ "${1:-}" == "" || "$1" == --publish ]] || fail "Unknown option: $1"
: "${NOTARY_PROFILE:?Set NOTARY_PROFILE. See the setup note at the top of this script.}"
version=$(sed -n 's/^version=//p' scripts/build-app.sh)
SIGN_IDENTITY=${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | sed -nE 's/.*"(Developer ID Application: [^"]+)".*/\1/p' | head -1)}
[[ -n "$SIGN_IDENTITY" ]] || fail 'No "Developer ID Application" identity in the keychain.'
export SIGN_IDENTITY
if [[ "${1:-}" == --publish ]]; then
  [[ -z "$(git status --porcelain)" ]] || fail "Commit your changes first."
  git fetch -q origin && [[ "$(git rev-parse HEAD)" == "$(git rev-parse '@{upstream}')" ]] || fail "Push your commits first."
  ! gh release view "v$version" >/dev/null 2>&1 || fail "Release v$version already exists."
fi

app="dist/Skill Atlas.app"
dmg="dist/Skill-Atlas-$version.dmg"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

notarize() {
  log "Notarizing $(basename "$1")"
  xcrun notarytool submit "$1" --keychain-profile "$NOTARY_PROFILE" --wait --timeout 30m | tee "$work/notary.log"
  grep -q 'status: Accepted' "$work/notary.log" \
    || fail "Not accepted. Run: xcrun notarytool log <submission id> --keychain-profile $NOTARY_PROFILE"
}

swift test
scripts/build-app.sh
codesign --verify --strict --deep "$app"

# Staple the app too, so it opens offline once copied out of the DMG.
ditto -c -k --keepParent "$app" "$work/app.zip"
notarize "$work/app.zip"
xcrun stapler staple "$app"

mkdir "$work/dmg"
ditto "$app" "$work/dmg/Skill Atlas.app"
ln -s /Applications "$work/dmg/Applications"
hdiutil create -quiet -volname "Skill Atlas" -srcfolder "$work/dmg" -fs HFS+ -format UDZO -ov "$dmg"
codesign --sign "$SIGN_IDENTITY" --timestamp "$dmg"
notarize "$dmg"
xcrun stapler staple "$dmg"
spctl --assess --type open --context context:primary-signature -v "$dmg"
spctl --assess --type execute -v "$app"
log "Built $dmg"

if [[ "${1:-}" == --publish ]]; then
  gh release create "v$version" "$dmg" --target "$(git rev-parse HEAD)" --title "Skill Atlas $version" --generate-notes
fi
