#!/bin/sh
set -eu
cd "$(dirname "$0")"

swift build -c release
APP="build/QuoteWatchMenuBar.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp ".build/release/QuoteWatchMenuBar" "$APP/Contents/MacOS/QuoteWatchMenuBar"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key>
	<string>zh_CN</string>
	<key>CFBundleExecutable</key>
	<string>QuoteWatchMenuBar</string>
	<key>CFBundleIdentifier</key>
	<string>local.tern.quote-watch-menubar</string>
	<key>CFBundleInfoDictionaryVersion</key>
	<string>6.0</string>
	<key>CFBundleName</key>
	<string>QuoteWatchMenuBar</string>
	<key>CFBundleDisplayName</key>
	<string>自选行情</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>0.1.0</string>
	<key>CFBundleVersion</key>
	<string>1</string>
	<key>LSMinimumSystemVersion</key>
	<string>12.0</string>
	<key>LSUIElement</key>
	<true/>
	<key>NSHighResolutionCapable</key>
	<true/>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP" >/dev/null 2>&1 || true
echo "built $APP"

if [ "${1:-}" = "--install" ]; then
	DEST="$HOME/Applications/QuoteWatchMenuBar.app"
	mkdir -p "$HOME/Applications"
	pkill -x QuoteWatchMenuBar 2>/dev/null || true
	rm -rf "$DEST"
	cp -R "$APP" "$DEST"
	open "$DEST"
	echo "installed $DEST"
fi
