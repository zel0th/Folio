#!/bin/bash
set -euo pipefail

PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_ROOT="$PROJECT_ROOT/build"
STAGING_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/Folio-release.XXXXXX")"
trap 'rm -rf "$STAGING_ROOT"' EXIT
APP_PATH="$STAGING_ROOT/Folio.app"
DIST_ROOT="$PROJECT_ROOT/dist"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$PROJECT_ROOT/Resources/Info.plist")"
export CLANG_MODULE_CACHE_PATH="$PROJECT_ROOT/.build/module-cache"

mkdir -p "$BUILD_ROOT" "$DIST_ROOT" "$PROJECT_ROOT/.build/module-cache"
cd "$PROJECT_ROOT"

swift build --configuration release --arch arm64 -debug-info-format none --disable-sandbox --cache-path "$PROJECT_ROOT/.build/cache" --scratch-path "$PROJECT_ROOT/.build"
BIN_ROOT="$(swift build --configuration release --arch arm64 -debug-info-format none --disable-sandbox --cache-path "$PROJECT_ROOT/.build/cache" --scratch-path "$PROJECT_ROOT/.build" --show-bin-path)"
"$PROJECT_ROOT/Scripts/build-icon.sh"

# The build directory is generated and does not hold the user's books.
rm -rf "$APP_PATH"
mkdir -p "$APP_PATH/Contents/MacOS" "$APP_PATH/Contents/Resources"
cp "$BIN_ROOT/Folio" "$APP_PATH/Contents/MacOS/Folio"
cp "$PROJECT_ROOT/Resources/Info.plist" "$APP_PATH/Contents/Info.plist"
cp "$PROJECT_ROOT/Resources/AppIcon.icns" "$APP_PATH/Contents/Resources/AppIcon.icns"
/usr/libexec/PlistBuddy -c "Add DTSDKName string macosx$(xcrun --show-sdk-version)" "$APP_PATH/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Add DTPlatformName string macosx' "$APP_PATH/Contents/Info.plist"

THIRD_PARTY_SOURCE="$STAGING_ROOT/ThirdPartySources"
"$PROJECT_ROOT/Scripts/embed-epubcheck.sh" "$APP_PATH/Contents/Resources/EPUBCheck" "$THIRD_PARTY_SOURCE"

# Cloud-synced folders may attach FinderInfo to newly created .app directories.
# Generated bundles have no user tags to preserve; signing must exclude this data.
xattr -cr "$APP_PATH"
codesign --force --deep --sign - "$APP_PATH"
codesign --verify --deep --strict "$APP_PATH"
lipo "$APP_PATH/Contents/MacOS/Folio" -verify_arch arm64
RELEASE_ROOT="$STAGING_ROOT/Folio-$VERSION"
rm -rf "$RELEASE_ROOT"
mkdir -p "$RELEASE_ROOT/Source"
mv "$THIRD_PARTY_SOURCE" "$RELEASE_ROOT/ThirdPartySources"
ditto --norsrc --noextattr --noqtn "$APP_PATH" "$RELEASE_ROOT/Folio.app"
cp "$PROJECT_ROOT/README.md" "$PROJECT_ROOT/LICENSE" "$RELEASE_ROOT/"
for item in Package.swift .gitignore .github README.md LICENSE ReleaseNotes docs Sources Tests Scripts Resources; do
    cp -R "$PROJECT_ROOT/$item" "$RELEASE_ROOT/Source/"
done
ARCHIVE="$DIST_ROOT/Folio-$VERSION-macOS-arm64.zip"
rm -f "$ARCHIVE"
ditto --norsrc --noextattr --noqtn -c -k --keepParent "$RELEASE_ROOT" "$ARCHIVE"
codesign --verify --deep --strict "$RELEASE_ROOT/Folio.app"
rm -rf "$BUILD_ROOT/Folio.app"
ditto --norsrc --noextattr --noqtn "$APP_PATH" "$BUILD_ROOT/Folio.app"
printf 'Application: %s\nArchive: %s\n' "$BUILD_ROOT/Folio.app" "$ARCHIVE"
