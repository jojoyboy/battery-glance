#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
version=${1:-0.1.0}
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
app="dist/Battery Glance.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Assets/AppIcon.icns "$app/Contents/Resources/"
sdk=$(xcrun --sdk macosx --show-sdk-path)
for arch in arm64 x86_64; do
    xcrun clang -O2 -Wall -Werror -Wno-deprecated-declarations -isysroot "$sdk" \
        -target "$arch-apple-macos13.0" -c Sources/NativeTLS/NativeTLS.c -o "dist/NativeTLS-$arch.o"
    xcrun swiftc -Osize -warnings-as-errors -sdk "$sdk" -target "$arch-apple-macos13.0" \
        Sources/*.swift -I Sources/NativeTLS "dist/NativeTLS-$arch.o" -framework Security -o "dist/BatteryGlance-$arch"
done
lipo -create dist/BatteryGlance-arm64 dist/BatteryGlance-x86_64 -output "$app/Contents/MacOS/BatteryGlance"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>CFBundleIdentifier</key><string>com.adityasachdev.BatteryGlance</string>
    <key>CFBundleExecutable</key><string>BatteryGlance</string>
    <key>CFBundleIconFile</key><string>AppIcon.icns</string>
    <key>CFBundleName</key><string>Battery Glance</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$version</string>
    <key>CFBundleVersion</key><string>$version</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
    <key>NSLocalNetworkUsageDescription</key><string>Find your paired iPhone and iPad on Wi-Fi to read their battery status.</string>
    <key>NSBonjourServices</key><array><string>_apple-mobdev2._tcp</string></array>
    <key>UpdatePublicKey</key><string>$(cat UpdatePublicKey.txt)</string>
</dict></plist>
PLIST
codesign --force --sign "${BATTERY_GLANCE_SIGNING_IDENTITY:--}" "$app"
ditto -c -k --keepParent "$app" dist/BatteryGlance.zip
