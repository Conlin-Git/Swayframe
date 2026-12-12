#!/bin/bash
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
if [[ "${1:-}" != --app-only ]]; then exec bash "$root/scripts/release.sh" package; fi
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
  "$root/Main.swift" "$root/ScreenSaverMedia.swift" "$root/ScreenSaverIntegration.swift" "$root/Wallpaper.swift" "$root/Library.swift" "$root/InterfaceStyle.swift" "$root/SlimScrollView.swift" "$root/ReleaseUpdater.swift" "$root/UpdateSignature.swift" \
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

source "$root/scripts/release.conf"
identity="${WALLPAPER_SIGNING_IDENTITY:-$identity}"
[[ "$identity" != - ]] || { echo "请指定固定的代码签名证书。" >&2; exit 1; }
flags=(--force --sign "$identity")
if [[ -n "${WALLPAPER_SIGNING_IDENTITY:-}" ]]; then
  flags+=(--options runtime --timestamp)
fi
codesign "${flags[@]}" "$saver"
codesign "${flags[@]}" "$staged_app/Contents/Helpers/SwayframeWallpaperAgent"
codesign "${flags[@]}" "$staged_app"
codesign --verify --deep --strict "$staged_app"

destination="$staging/$name.app"
rm -rf "$destination"
mv "$staged_app" "$destination"
