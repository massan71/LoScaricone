#!/bin/zsh
# Crea "dist/Lo Scaricone.app". UNIVERSAL=1 compila per Apple silicon e Intel.
set -euo pipefail
cd "${0:A:h}"
VERSION="$(<VERSION)"
ARCHS=()
[[ "${UNIVERSAL:-0}" == 1 ]] && ARCHS=(--arch arm64 --arch x86_64)
swift build -c release --product LoScaricone $ARCHS
APP="dist/Lo Scaricone.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$(swift build -c release $ARCHS --show-bin-path)/LoScaricone" "$APP/Contents/MacOS/"
ICONS="$(mktemp -d)/icona.iconset"; mkdir "$ICONS"
swift Scripts/icona.swift "$ICONS"
iconutil -c icns "$ICONS" -o "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>net.sangalli.LoScaricone</string>
  <key>CFBundleName</key><string>Lo Scaricone</string>
  <key>CFBundleDisplayName</key><string>Lo Scaricone</string>
  <key>CFBundleExecutable</key><string>LoScaricone</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>@VERSION@</string>
  <key>CFBundleVersion</key><string>@VERSION@</string>
  <key>CFBundleDevelopmentRegion</key><string>it</string>
  <key>CFBundleLocalizations</key><array><string>it</string></array>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>LSFileQuarantineEnabled</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSAppleEventsUsageDescription</key><string>Serve a cercare i link MEGA nelle schede aperte di Safari.</string>
  <key>NSServices</key><array><dict>
    <key>NSMenuItem</key><dict><key>default</key><string>Scarica con Lo Scaricone</string></dict>
    <key>NSMessage</key><string>grabLinks</string>
    <key>NSPortName</key><string>Lo Scaricone</string>
    <key>NSSendTypes</key><array><string>public.html</string><string>public.utf8-plain-text</string><string>public.url</string></array>
    <key>NSRequiredContext</key><dict/>
  </dict></array>
</dict></plist>
PLIST
sed -i '' "s/@VERSION@/$VERSION/" "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"
codesign --verify --strict "$APP"
echo "Pronta: $PWD/$APP"
