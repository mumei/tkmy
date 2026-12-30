#!/bin/zsh
set -euo pipefail

project_root="${0:A:h:h}"
build_root="$project_root/.build"
app_root="$build_root/app/TKMY.app"
contents="$app_root/Contents"

cd "$project_root"
build_args=(-c release --disable-sandbox --scratch-path "$build_root" -Xcc -fmodules-cache-path="$build_root/ModuleCache")
if [[ -n "${TKMY_BUILD_ARCH:-}" ]]; then
  if [[ "$TKMY_BUILD_ARCH" != arm64 ]]; then
    echo "Unsupported release target architecture: $TKMY_BUILD_ARCH" >&2
    exit 1
  fi
  build_args+=(--arch "$TKMY_BUILD_ARCH")
fi
swift build "${build_args[@]}"
bin_dir="$(swift build "${build_args[@]}" --show-bin-path)"
if [[ -n "${TKMY_BUILD_ARCH:-}" ]]; then
  if [[ "$(/usr/bin/lipo -archs "$bin_dir/TKMY")" != "$TKMY_BUILD_ARCH" ]]; then
    echo "Release executable does not match required architecture: $TKMY_BUILD_ARCH" >&2
    exit 1
  fi
fi

rm -rf "$app_root"
mkdir -p "$contents/MacOS" "$contents/Resources" "$contents/Frameworks"
cp "$bin_dir/TKMY" "$contents/MacOS/TKMY"
cp "$project_root/Resources/Info.plist" "$contents/Info.plist"
cp "$project_root/Resources/AppIcon.icns" "$contents/Resources/AppIcon.icns"
cp "$project_root/Resources/Sparkle-LICENSE.txt" "$contents/Resources/Sparkle-LICENSE.txt"
cp -R "$bin_dir/TKMY_UsagePricing.bundle" "$contents/Resources/"

if [[ -n "${TKMY_VERSION:-}" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $TKMY_VERSION" "$contents/Info.plist"
fi
if [[ -n "${TKMY_BUILD_NUMBER:-}" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $TKMY_BUILD_NUMBER" "$contents/Info.plist"
fi

if [[ -n "${TKMY_FEED_URL:-}" ]]; then
  /usr/libexec/PlistBuddy -c "Set :SUFeedURL $TKMY_FEED_URL" "$contents/Info.plist"
fi
if [[ -n "${SPARKLE_PUBLIC_KEY:-}" ]]; then
  /usr/libexec/PlistBuddy -c "Set :SUPublicEDKey $SPARKLE_PUBLIC_KEY" "$contents/Info.plist"
fi

sparkle_framework="$bin_dir/Sparkle.framework"
if [[ -d "$sparkle_framework" ]]; then
  if [[ -n "${TKMY_BUILD_ARCH:-}" ]]; then
    /usr/bin/lipo "$sparkle_framework/Sparkle" -verify_arch "$TKMY_BUILD_ARCH"
  fi
  cp -R "$sparkle_framework" "$contents/Frameworks/"
elif [[ -n "${TKMY_BUILD_ARCH:-}" ]]; then
  echo "Sparkle framework not found for the release target." >&2
  exit 1
fi

# Keep local and CI bundles internally consistent after resources and embedded
# frameworks are copied. Official releases replace this ad-hoc signature with
# a Developer ID signature before notarization.
codesign --force --deep --sign - "$app_root"
codesign --verify --deep --strict "$app_root"

echo "$app_root"
