#!/bin/sh
# Builds "dist/Skill Atlas.app" for this Mac.
# With SIGN_IDENTITY set, builds for Apple silicon and Intel, signed for distribution (see release.sh).
set -eu
cd "$(dirname "$0")/.."
version=1.0
identity=${SIGN_IDENTITY:--}
[ "$identity" = - ] && archs="" || archs="--arch arm64 --arch x86_64"
# shellcheck disable=SC2086
swift build -c release --product SkillAtlas $archs
# shellcheck disable=SC2086
binary="$(swift build -c release --product SkillAtlas $archs --show-bin-path)/SkillAtlas"
app="dist/Skill Atlas.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$binary" "$app/Contents/MacOS/SkillAtlas"
strip -S -x "$app/Contents/MacOS/SkillAtlas" 2>/dev/null # debug info holds local paths
cp .build/checkouts/TOMLDecoder/LICENSE.md "$app/Contents/Resources/TOMLDecoder-LICENSE.md"
partial=$(mktemp)
xcrun actool icon/AppIcon.icon --compile "$app/Contents/Resources" --app-icon AppIcon --platform macosx \
  --minimum-deployment-target 15.0 --output-partial-info-plist "$partial" --errors --warnings > /dev/null
rm -f "$partial"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>SkillAtlas</string>
  <key>CFBundleIdentifier</key><string>be.titansofindustry.skill-atlas</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleIconName</key><string>AppIcon</string>
  <key>CFBundleName</key><string>Skill Atlas</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
if [ "$identity" = - ]; then
  codesign --force --sign - "$app"
else
  codesign --force --options runtime --timestamp --sign "$identity" "$app"
fi
echo "Built $PWD/$app"
