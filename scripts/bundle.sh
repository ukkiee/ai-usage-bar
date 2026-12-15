#!/bin/bash
# Builds "AI Usage Bar.app" (arm64 + x86_64, ad-hoc signed) and puts it in a folder.
#
#   scripts/bundle.sh [output-folder]     default: ~/Applications
#
# PRICE_TABLE_URL overrides where the built-in price table is downloaded from.
#
# Run from anywhere; it builds the package this script belongs to.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
out="${1:-$HOME/Applications}"
name="AI Usage Bar"
bundle_id="io.github.ukkiee.ai-usage-bar"
version="${VERSION:-0.1.0}"
price_url="${PRICE_TABLE_URL:-https://raw.githubusercontent.com/BerriAI/litellm/main/model_prices_and_context_window.json}"

cd "$root"
arches=(--arch arm64 --arch x86_64)
swift build -c release "${arches[@]}" --product AIUsageBar
bin="$(swift build -c release "${arches[@]}" --show-bin-path)"

stage="$root/.build/bundle"
rm -rf "$stage"
app="$stage/$name.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
# assets/AppIcon.icns is drawn by scripts/render-icon.swift.
cp "$root/assets/AppIcon.icns" "$app/Contents/Resources/AppIcon.icns"
cp "$bin/AIUsageBar" "$app/Contents/MacOS/AIUsageBar"
# The SwiftPM resource bundle goes in Contents/Resources, not the bundle root where
# SwiftPM's own accessor looks: codesign refuses unsealed files at the root.
ditto "$bin/AIUsageBar_AIUsageBar.bundle" "$app/Contents/Resources/AIUsageBar_AIUsageBar.bundle"

# The price table the app uses until it downloads one of its own: today's from
# LiteLLM when that downloads and parses, else the repository's trimmed copy.
# plutil only checks that the file parses; the app ignores entries it cannot use.
fresh="$stage/prices.json"
if curl -fsSL --max-time 60 -o "$fresh" "$price_url" \
    && plutil -convert xml1 -o /dev/null "$fresh" \
    && grep -q '"input_cost_per_token"' "$fresh"; then
    cp "$fresh" "$app/Contents/Resources/AIUsageBar_AIUsageBar.bundle/Contents/Resources/prices.json"
else
    echo "warning: could not download the LiteLLM price table; bundling the repository copy" >&2
fi

cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleLocalizations</key><array><string>en</string><string>ko</string></array>
    <key>CFBundleExecutable</key><string>AIUsageBar</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleIdentifier</key><string>$bundle_id</string>
    <key>CFBundleName</key><string>$name</string>
    <key>CFBundleDisplayName</key><string>$name</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$version</string>
    <key>CFBundleVersion</key><string>$version</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSFileProviderDomainUsageDescription</key><string>With iCloud Sync on, this Mac's token counts are saved to the AI Usage Bar folder in iCloud Drive, and other Macs' values are read from it.</string>
</dict>
</plist>
PLIST

# The .lproj folders only steer text macOS draws itself (its own buttons, the
# iCloud Drive prompt). The app's own strings follow AppLanguage, which looks
# only at the first preferred language.
for lang in en ko; do mkdir -p "$app/Contents/Resources/$lang.lproj"; done
cat > "$app/Contents/Resources/ko.lproj/InfoPlist.strings" <<STRINGS
"NSFileProviderDomainUsageDescription" = "iCloud 동기화를 켜면 iCloud Drive의 AI Usage Bar 폴더에 이 Mac의 토큰 수를 저장하고 다른 Mac의 값을 읽어요.";
STRINGS

# Ad-hoc: there is no Developer ID, so the app runs only where it was built or
# where the user has allowed it.
codesign --force --sign - --timestamp=none "$app"

mkdir -p "$out"
rm -rf "$out/$name.app"
ditto "$app" "$out/$name.app"
echo "$out/$name.app"
