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
mkdir -p "$staged_app/Contents/MacOS" "$staged_app/Contents/Helpers" "$resources"
cp "$plist" "$staged_app/Contents/Info.plist"
plutil -insert CFBundleSupportedPlatforms -json '["MacOSX"]' "$staged_app/Contents/Info.plist"
plutil -insert DTPlatformName -string macosx "$staged_app/Contents/Info.plist"
plutil -insert DTSDKName -string "macosx$(xcrun --sdk macosx --show-sdk-version)" "$staged_app/Contents/Info.plist"
cp "$root/Resources/LibraryBrandMark.png" "$resources/LibraryBrandMark.png"
xcrun actool "$root/Resources/DockIcon.icon" --compile "$resources" --app-icon DockIcon \
  --platform macosx --target-device mac --minimum-deployment-target 14.0 \
  --output-partial-info-plist "$stage/icon-info.plist" --output-format human-readable-text --errors --warnings
/usr/libexec/PlistBuddy -c "Merge '$stage/icon-info.plist'" "$staged_app/Contents/Info.plist"
rm "$stage/icon-info.plist"

xcrun swiftc -swift-version 6 -warnings-as-errors -O -parse-as-library \
  -target "$arch-apple-macos14.0" -module-cache-path "$build/swift-cache" \
  "$root/Main.swift" "$root/ScreenSaverMedia.swift" "$root/ScreenSaverIntegration.swift" "$root/Wallpaper.swift" "$root/Library.swift" "$root/InterfaceStyle.swift" "$root/SlimScrollView.swift" "$root/ReleaseUpdater.swift" \
  "$root/AnimeCatalog.swift" "$root/AnimeSeriesDirectory.swift" "$root/AnimeGallery.swift" \
  "$root/ThumbnailCache.swift" "$root/AuxiliaryViews.swift" "$root/ResumableTransfer.swift" "$root/SettingsView.swift" "$root/ExternalAnimeCatalog.swift" \
  "$root/DesktopSurface.swift" "$root/WallpaperPlayerView.swift" "$root/WallpaperSession.swift" "$root/DownloadedWallpapers.swift" "$root/VideoArchive.swift" \
  "$root/VideoPreviewCache.swift" "$root/PreviewStorageUsage.swift" \
  -o "$staged_app/Contents/MacOS/$executable"

xcrun swiftc -swift-version 6 -warnings-as-errors -O -parse-as-library \
  -target "$arch-apple-macos14.0" -module-cache-path "$build/swift-cache" \
  "$root/WallpaperAgentMain.swift" "$root/DesktopSurface.swift" "$root/WallpaperPlayerView.swift" "$root/WallpaperSession.swift" \
  -o "$staged_app/Contents/Helpers/SwayframeWallpaperAgent"

saver="$staged_app/Contents/PlugIns/Swayframe.saver"
mkdir -p "$saver/Contents/MacOS"
cp "$root/Resources/ScreenSaver-Info.plist" "$saver/Contents/Info.plist"
plutil -insert CFBundleShortVersionString -string "$version" "$saver/Contents/Info.plist"
plutil -insert CFBundleVersion -string "$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$plist")" "$saver/Contents/Info.plist"
xcrun swiftc -swift-version 6 -warnings-as-errors -O -parse-as-library \
  -target "$arch-apple-macos14.0" -module-cache-path "$build/swift-cache" -Xlinker -bundle \
  "$root/SwayframeScreenSaver.swift" "$root/WallpaperPlayerView.swift" "$root/ScreenSaverMedia.swift" \
  -framework ScreenSaver -o "$saver/Contents/MacOS/SwayframeSaver"

if [[ -n "${WALLPAPER_SIGNING_IDENTITY:-}" ]]; then
  codesign --force --options runtime --timestamp --sign "$WALLPAPER_SIGNING_IDENTITY" "$saver"
  codesign --force --options runtime --timestamp --sign "$WALLPAPER_SIGNING_IDENTITY" "$staged_app/Contents/Helpers/SwayframeWallpaperAgent"
  codesign --force --options runtime --timestamp --sign "$WALLPAPER_SIGNING_IDENTITY" "$staged_app"
else
  codesign --force --sign - "$saver"
  codesign --force --sign - "$staged_app/Contents/Helpers/SwayframeWallpaperAgent"
  codesign --force --sign - "$staged_app"
fi
codesign --verify --strict "$staged_app"

ln -s /Applications "$stage/Applications"
dmg="$build/$name-$version-$arch.dmg"
hdiutil create -ov -volname "$name $version" -srcfolder "$stage" -format UDZO "$dmg"
hdiutil verify "$dmg"

printf '%s\n' "$dmg"
