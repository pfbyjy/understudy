#!/bin/sh
# Run on the Mac that will host the agents.
set -eu
cd "$(dirname "$0")/.."
export COPYFILE_DISABLE=1

swift build -c release --product Understudy
bin="$(swift build -c release --show-bin-path)"
output="${UNDERSTUDY_OUTPUT:-dist}"
mkdir -p "$output"
stage="$(mktemp -d "$output/.package.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT

bundle="$stage/Understudy.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
cp -X "$bin/Understudy" "$bundle/Contents/MacOS/Understudy"
chmod +x "$bundle/Contents/MacOS/Understudy"
cp -X slack-manifest.json manager-manifest.json docs/understudy.png "$bundle/Contents/Resources/"

if [ ! -f .build/Understudy.icns ] || [ scripts/Icon.swift -nt .build/Understudy.icns ]; then
    swift scripts/Icon.swift "$stage/Understudy.iconset"
    iconutil -c icns "$stage/Understudy.iconset" -o .build/Understudy.icns
fi
cp -X .build/Understudy.icns "$bundle/Contents/Resources/Understudy.icns"
cat > "$bundle/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleIdentifier</key><string>app.understudy.Understudy</string>
    <key>CFBundleName</key><string>Understudy</string>
    <key>CFBundleExecutable</key><string>Understudy</string>
    <key>CFBundleIconFile</key><string>Understudy.icns</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1.0</string>
    <key>CFBundleVersion</key><string>2</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
    <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>CFBundleURLTypes</key>
    <array><dict>
        <key>CFBundleURLName</key><string>app.understudy.slack</string>
        <key>CFBundleURLSchemes</key><array><string>understudy</string></array>
    </dict></array>
</dict>
</plist>
PLIST

# An internal build can carry the public Slack OAuth client identifier.
# No Slack secret belongs in the bundle.
if [ -n "${UNDERSTUDY_SLACK_CLIENT_ID:-}" ]; then
    printf '%s\n' "$UNDERSTUDY_SLACK_CLIENT_ID" | grep -Eq '^[0-9]{1,32}\.[0-9]{1,32}$' || exit 1
    plutil -insert UnderstudySlackClientID -string "$UNDERSTUDY_SLACK_CLIENT_ID" "$bundle/Contents/Info.plist"
fi

# Finder may add either attribute on network drives. Both prevent signing.
for attr in com.apple.FinderInfo com.apple.ResourceFork; do
    xattr -dr "$attr" "$bundle" 2>/dev/null || true
done
codesign --force --sign - "$bundle"
codesign --verify --strict "$bundle"

# Replace the last build only after signing the new one.
destination="$output/Understudy.app"
if [ -e "$destination" ] || [ -L "$destination" ]; then
    if [ -L "$destination" ] || [ "$(plutil -extract CFBundleIdentifier raw "$destination/Contents/Info.plist")" != "app.understudy.Understudy" ]; then
        echo "Move the other file at $destination before building." >&2
        exit 1
    fi
    mv "$destination" "$stage/previous.app"
fi
if ! mv "$bundle" "$destination"; then
    trap - EXIT
    echo "Could not move the app. Build files are still in $stage." >&2
    exit 1
fi
echo "Built $destination"
