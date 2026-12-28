#!/bin/zsh
set -euo pipefail
HERE=${0:A:h}
export DEVICE=Watch
export SCREENSHOT_ROOT=${SCREENSHOT_ROOT:-$HERE}
export DERIVED_DATA=${DERIVED_DATA:-/tmp/DazzleScreenshotsDD}
export SCREENSHOT_IDS=$("$HERE/compose.swift" --list Watch | cut -f2 | paste -sd, -)
if [[ ${1:-} == --help ]]; then
    print "capture-watch.sh [--simctl] [en] [ja]"
    print "Use an available 46 mm Watch with a bound T3 session. Set UDID and AGENT_DEVICE."
    print "With explicit Watch-only authorization, use --simctl with a booted 46 mm Watch UDID."
    "$HERE/compose.swift" --list Watch
    exit 0
fi
export WATCH_SCREENSHOT_SOURCE=t3
if [[ ${1:-} == --simctl ]]; then
    export WATCH_SCREENSHOT_SOURCE=simctl
    shift
fi
if [[ -z ${UDID:-} || ( $WATCH_SCREENSHOT_SOURCE == t3 && ! -x ${AGENT_DEVICE:-} ) ]]; then
    print -u2 "Missing Watch device session"
    exit 2
fi
if ! xcrun simctl list devices booted | awk -v id="$UDID" '
    /^-- / { watch = ($2 == "watchOS") }
    watch && index($0, "(" id ") (Booted)") { found = 1 }
    END { exit !found }
'; then
    print -u2 "Choose a booted Watch simulator by its UDID."
    exit 2
fi
languages=("$@")
(( $# )) || languages=(en ja)
for lang in $languages; do
    [[ $lang == en || $lang == ja ]] || exit 2
done
if [[ ${SKIP_BUILD:-0} != 1 ]]; then
    "$HERE/prepare-watch.sh"
fi
[[ -f "$DERIVED_DATA/isolated-watch-path" ]] || { print -u2 "Run prepare-watch.sh before reusing a build."; exit 2; }
app=$(<"$DERIVED_DATA/isolated-watch-path")
id="com.tsubuzaki.AtelierScreenshots.Dazzle.watchkitapp"
[[ $app == "$DERIVED_DATA"/Watch.*/Dazzle.app && $(plutil -extract CFBundleIdentifier raw "$app/Info.plist") == "$id" ]] || exit 1
[[ $(plutil -extract AtelierScreenshotBuild raw "$app/Info.plist") == true ]] || exit 1
[[ $(plutil -extract WKWatchOnly raw "$app/Info.plist") == true ]] || exit 1
codesign --verify --deep "$app"
inventory=$(xcrun simctl listapps "$UDID")
if [[ $inventory == *"$id"* ]]; then
    existing=$(xcrun simctl get_app_container "$UDID" "$id" app)
    [[ -n $existing && $(plutil -extract AtelierScreenshotBuild raw "$existing/Info.plist") == true ]] || exit 2
fi
xcrun simctl install "$UDID" "$app"
DEVELOPER="$(xcode-select -p)/Platforms/MacOSX.platform/Developer"
for lang in $languages; do
    export SCREENSHOT_LANGUAGE=$lang
    export SCREENSHOT_DIR="$SCREENSHOT_ROOT/Watch/$lang"
    DYLD_FRAMEWORK_PATH="$DEVELOPER/Library/Frameworks" DYLD_LIBRARY_PATH="$DEVELOPER/usr/lib" \
        xcrun swift -F "$DEVELOPER/Library/Frameworks" -I "$DEVELOPER/usr/lib" -L "$DEVELOPER/usr/lib" \
        -lXCTestSwiftSupport "$HERE/Capture/AppStoreScreenshots.swift"
done
