#!/bin/sh
# Local installation for an agent operating on behalf of the Mac owner.
set -eu
cd "$(dirname "$0")/.."
[ "$(uname -s)" = Darwin ] || { echo "Understudy needs a Mac." >&2; exit 1; }
[ "$(sw_vers -productVersion | cut -d. -f1)" -ge 14 ] || { echo "Understudy needs macOS 14 or later." >&2; exit 1; }
case "${1:-}" in
    ""|--connect|--install-only|--status) ;;
    *) echo "Use setup.sh [--status|--install-only|--connect]. Never put tokens on the command line." >&2; exit 1 ;;
esac
[ "$#" -le 1 ] || { echo "Pass setup data only through standard input." >&2; exit 1; }
app="$HOME/Applications/Understudy.app"
if [ ! -e "$app" ] && [ ! -L "$app" ]; then
    if [ "${1:-}" = --status ]; then
        echo "Understudy is not installed in ~/Applications."
        exit 0
    fi
    UNDERSTUDY_OUTPUT="$HOME/Applications" ./scripts/build.sh </dev/null
fi
test ! -L "$app"
test "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" = app.understudy.Understudy
codesign --verify --strict "$app"
case "${1:-}" in
    --status) exec "$app/Contents/MacOS/Understudy" --status ;;
    --install-only) echo "Installed in $app"; exit ;;
    --connect) "$app/Contents/MacOS/Understudy" --connect ;;
esac
open "$app"
