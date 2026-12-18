#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/.."
config="${SB_CONFIG:-debug}"
version="${SB_VERSION:-0.1.0}"
build_number="${SB_BUILD:-1}"

app_path="$PWD/build/Matte.app"
check_build() {
  /usr/bin/python3 -I scripts/matte.py guard "$version" "$build_number" "$app_path"
}
check_build
swift build -c "$config"
check_build
rm -rf "$app_path"
mkdir -p "$app_path/Contents/MacOS" "$app_path/Contents/Resources"
cp ".build/$config/ScreenshotBuilder" "$app_path/Contents/MacOS/ScreenshotBuilder"
cp Resources/Matte.icns "$app_path/Contents/Resources/Matte.icns"
cat > "$app_path/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.loweffortapps.screenshotbuilder</string>
<key>CFBundleName</key><string>Matte</string>
<key>CFBundleDisplayName</key><string>Matte</string>
<key>CFBundleExecutable</key><string>ScreenshotBuilder</string>
<key>CFBundleIconFile</key><string>Matte</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>${version}</string>
<key>CFBundleVersion</key><string>${build_number}</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSPrincipalClass</key><string>NSApplication</string>
<key>CFBundleDocumentTypes</key><array><dict>
<key>CFBundleTypeName</key><string>Screenshot Set</string>
<key>CFBundleTypeRole</key><string>Editor</string>
<key>LSHandlerRank</key><string>Owner</string>
<key>LSItemContentTypes</key><array><string>com.loweffortapps.screenshotbuilder.shotset</string></array>
</dict></array>
<key>UTExportedTypeDeclarations</key><array><dict>
<key>UTTypeIdentifier</key><string>com.loweffortapps.screenshotbuilder.shotset</string>
<key>UTTypeDescription</key><string>Screenshot Set</string>
<key>UTTypeConformsTo</key><array><string>public.json</string></array>
<key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>shotset</string></array></dict>
</dict></array>
</dict></plist>
PLIST
codesign --force --sign - "$app_path"
print "Built $app_path"
