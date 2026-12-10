#!/bin/bash
# Builds build/iamdee.app: the editor page, the Swift app, and the bundle.
# OUT puts the app somewhere else, and UNIVERSAL=1 builds it for both Apple
# silicon and Intel, as releases ship it.
set -euo pipefail
cd "$(dirname "$0")/.."

config="${CONFIG:-release}"
app="${OUT:-build}/iamdee.app"
arch=()
[[ -n "${UNIVERSAL:-}" ]] && arch=(--arch arm64 --arch x86_64)

echo "==> Bundling editor page"
(cd web && bun install --frozen-lockfile --silent && bun run build.ts)

echo "==> Compiling app ($config)"
# macOS bash 3.2 treats an empty array as unset, hence the ${arch[@]+...}.
swift build -c "$config" ${arch[@]+"${arch[@]}"}
bin="$(swift build -c "$config" ${arch[@]+"${arch[@]}"} --show-bin-path)/iamdee"

echo "==> Assembling $app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin" "$app/Contents/MacOS/iamdee"
cp Resources/Info.plist "$app/Contents/Info.plist"
cp -R build/web "$app/Contents/Resources/web"

icns="build/AppIcon.icns"
if [[ ! -f "$icns" || scripts/make-icon.swift -nt "$icns" || docs/favicon.svg -nt "$icns" ]]; then
  rm -rf build/AppIcon.iconset
  swift scripts/make-icon.swift build/AppIcon.iconset
  iconutil -c icns build/AppIcon.iconset -o "$icns"
fi
cp "$icns" "$app/Contents/Resources/AppIcon.icns"

echo "==> Building Markdown Quick Look extension"
extension="$app/Contents/PlugIns/IamdeeQuickLook.appex"
mkdir -p "$extension/Contents/MacOS" "$extension/Contents/Resources" build/quick-look
cp Resources/QuickLook-Info.plist "$extension/Contents/Info.plist"
cp build/quick-look/preview.js "$extension/Contents/Resources/preview.js"
cp build/quick-look/preview-diagrams.js "$extension/Contents/Resources/preview-diagrams.js"
for key in CFBundleVersion CFBundleShortVersionString LSMinimumSystemVersion; do
  value="$(/usr/libexec/PlistBuddy -c "Print :$key" Resources/Info.plist)"
  /usr/libexec/PlistBuddy -c "Add :$key string $value" "$extension/Contents/Info.plist"
done
minimum_macos="$(/usr/libexec/PlistBuddy -c "Print :LSMinimumSystemVersion" Resources/Info.plist)"
preview_archs=("$(uname -m)")
[[ -n "${UNIVERSAL:-}" ]] && preview_archs=(arm64 x86_64)
preview_bins=()
for cpu in "${preview_archs[@]}"; do
  preview_bin="build/quick-look/IamdeeQuickLook-$cpu"
  swiftc -O -target "$cpu-apple-macos$minimum_macos" -parse-as-library -application-extension \
    -module-name IamdeeQuickLook -Xlinker -e -Xlinker _NSExtensionMain \
    Sources/IamdeeCore/TextFile.swift Sources/iamdee/QuickLookMarkdownRenderer.swift \
    Sources/IamdeeQuickLook/PreviewProvider.swift -o "$preview_bin"
  preview_bins+=("$preview_bin")
done
lipo -create "${preview_bins[@]}" -output "$extension/Contents/MacOS/IamdeeQuickLook"
codesign --force --sign - --entitlements Resources/QuickLook.entitlements "$extension"

codesign --force --sign - "$app" >/dev/null 2>&1
echo "==> Built $app"
