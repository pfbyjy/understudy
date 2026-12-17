#!/bin/sh
# Run on the Mac that will host the agents.
set -eu
cd "$(dirname "$0")/.."
export COPYFILE_DISABLE=1

swift build -c release --product Understudy
bin="$(swift build -c release --show-bin-path)"
mkdir -p dist
stage="$(mktemp -d dist/.package.XXXXXXXX)"
trap 'rm -rf "$stage"' EXIT

bundle="$stage/Understudy.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
cp -X "$bin/Understudy" "$bundle/Contents/MacOS/Understudy"
chmod +x "$bundle/Contents/MacOS/Understudy"

swift scripts/Icon.swift "$stage/Understudy.iconset"
iconutil -c icns "$stage/Understudy.iconset" -o "$bundle/Contents/Resources/Understudy.icns"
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
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST

# Finder may add either attribute on network drives. Both prevent signing.
for attr in com.apple.FinderInfo com.apple.ResourceFork; do
    xattr -dr "$attr" "$bundle" 2>/dev/null || true
done
codesign --force --sign - "$bundle"
codesign --verify --strict "$bundle"

# Replace the last build only after signing the new one.
if [ -e dist/Understudy.app ] || [ -L dist/Understudy.app ]; then
    if [ -L dist/Understudy.app ] || [ "$(plutil -extract CFBundleIdentifier raw dist/Understudy.app/Contents/Info.plist)" != "app.understudy.Understudy" ]; then
        echo "Move the other file at dist/Understudy.app before building." >&2
        exit 1
    fi
    mv dist/Understudy.app "$stage/previous.app"
fi
if ! mv "$bundle" dist/Understudy.app; then
    trap - EXIT
    echo "Could not move the app. Build files are still in $stage." >&2
    exit 1
fi
echo "Built $PWD/dist/Understudy.app"
