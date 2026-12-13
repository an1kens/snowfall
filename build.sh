#!/bin/zsh
# Builds Snowfall.app next to this script. Needs only Xcode's Command Line Tools.
set -e
cd "${0:A:h}"
APP=Snowfall.app
mkdir -p $APP/Contents/MacOS
swiftc -O -swift-version 5 -target arm64-apple-macosx14.0 Sources/*.swift -o $APP/Contents/MacOS/Snowfall
cat > $APP/Contents/Info.plist <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Snowfall</string>
<key>CFBundleIdentifier</key><string>local.snowfall</string>
<key>CFBundleName</key><string>Snowfall</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
P
codesign --force --sign - $APP 2>/dev/null
echo "Built $PWD/$APP"
