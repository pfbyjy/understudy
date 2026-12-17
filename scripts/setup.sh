#!/bin/sh
# Local installation for an agent operating on behalf of the Mac owner.
set -eu
cd "$(dirname "$0")/.."
[ "$(uname -s)" = Darwin ] || { echo "Understudy needs a Mac." >&2; exit 1; }
[ "$(sw_vers -productVersion | cut -d. -f1)" -ge 14 ] || { echo "Understudy needs macOS 14 or later." >&2; exit 1; }
case "${1:-}" in
    ""|--connect|--install-only) ;;
    *) echo "Use setup.sh [--install-only|--connect]. Never put tokens on the command line." >&2; exit 1 ;;
esac
app="$HOME/Applications/Understudy.app"
if [ ! -e "$app" ] && [ ! -L "$app" ]; then
    UNDERSTUDY_OUTPUT="$HOME/Applications" ./scripts/build.sh </dev/null
fi
test ! -L "$app"
test "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" = app.understudy.Understudy
codesign --verify --strict "$app"
case "${1:-}" in
    --install-only) echo "Installed in $app"; exit ;;
    --connect) "$app/Contents/MacOS/Understudy" --connect ;;
esac
open "$app"
