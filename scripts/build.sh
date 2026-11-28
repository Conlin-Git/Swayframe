#!/bin/bash
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
build="$root/build"
plist="$root/Info.plist"
name=$(/usr/libexec/PlistBuddy -c 'Print CFBundleName' "$plist")
executable=$(/usr/libexec/PlistBuddy -c 'Print CFBundleExecutable' "$plist")
version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$plist")
arch=$(uname -m)
staging="$build/packaging.noindex"
mkdir -p "$staging"
stage=$(mktemp -d "$staging/stage.XXXXXX")
trap 'rm -rf "$stage"' EXIT

staged_app="$stage/$name.app"
resources="$staged_app/Contents/Resources"
iconset="$stage/AppIcon.iconset"
icon_source="$root/Resources/AppIcon.png"
mkdir -p "$staged_app/Contents/MacOS" "$staged_app/Contents/Helpers" "$resources" "$iconset"
cp "$plist" "$staged_app/Contents/Info.plist"

for size in 16 32 128 256 512; do
  retina=$((size * 2))
  sips -z "$size" "$size" "$icon_source" --out "$iconset/icon_${size}x${size}.png" >/dev/null
  sips -z "$retina" "$retina" "$icon_source" --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns -o "$resources/AppIcon.icns" "$iconset"
rm -r "$iconset"

xcrun swiftc -swift-version 6 -warnings-as-errors -O -parse-as-library \
  -target "$arch-apple-macos14.0" -module-cache-path "$build/swift-cache" \
  "$root/Main.swift" "$root/Wallpaper.swift" "$root/Library.swift" "$root/InterfaceStyle.swift" "$root/SlimScrollView.swift" "$root/ReleaseUpdater.swift" \
  "$root/AnimeCatalog.swift" "$root/AnimeSeriesDirectory.swift" "$root/AnimeGallery.swift" \
  "$root/ThumbnailCache.swift" "$root/AuxiliaryViews.swift" "$root/SettingsView.swift" "$root/ExternalAnimeCatalog.swift" \
  "$root/DesktopSurface.swift" "$root/WallpaperSession.swift" "$root/DownloadedWallpapers.swift" "$root/VideoArchive.swift" \
  "$root/VideoPreviewCache.swift" "$root/PreviewStorageUsage.swift" \
  -o "$staged_app/Contents/MacOS/$executable"

xcrun swiftc -swift-version 6 -warnings-as-errors -O -parse-as-library \
  -target "$arch-apple-macos14.0" -module-cache-path "$build/swift-cache" \
  "$root/WallpaperAgentMain.swift" "$root/DesktopSurface.swift" "$root/WallpaperSession.swift" \
  -o "$staged_app/Contents/Helpers/SwayframeWallpaperAgent"

if [[ -n "${WALLPAPER_SIGNING_IDENTITY:-}" ]]; then
  codesign --force --options runtime --timestamp --sign "$WALLPAPER_SIGNING_IDENTITY" "$staged_app/Contents/Helpers/SwayframeWallpaperAgent"
  codesign --force --options runtime --timestamp --sign "$WALLPAPER_SIGNING_IDENTITY" "$staged_app"
else
  codesign --force --sign - "$staged_app/Contents/Helpers/SwayframeWallpaperAgent"
  codesign --force --sign - "$staged_app"
fi
codesign --verify --strict "$staged_app"

ln -s /Applications "$stage/Applications"
dmg="$build/$name-$version-$arch.dmg"
hdiutil create -ov -volname "$name $version" -srcfolder "$stage" -format UDZO "$dmg"
hdiutil verify "$dmg"

printf '%s\n' "$dmg"
