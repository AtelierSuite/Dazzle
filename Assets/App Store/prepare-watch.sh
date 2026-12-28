#!/bin/zsh
set -euo pipefail
HERE=${0:A:h}
BASE="$HERE/../.."
NAME="Dazzle"
ID="com.tsubuzaki.AtelierScreenshots.${NAME}.watchkitapp"
DD=${DERIVED_DATA:-/tmp/${NAME}ScreenshotsDD}
[[ $DD == /* && ${DD:A} != / && ${DD:A} != ${BASE:A} && ${DD:A} != ${BASE:A}/* ]] || exit 2
mkdir -p "$DD"
if [[ ${SKIP_BUILD:-0} != 1 ]]; then
    "$HERE/prepare.sh" build
fi
SOURCE="$DD/Build/Products/Debug-watchsimulator/Dazzle Mini.app"
[[ -f "$SOURCE/Info.plist" ]] || { print -u2 "Missing $SOURCE"; exit 1; }
DEST=$(mktemp -d "$DD/Watch.XXXXXX")
APP="$DEST/$NAME.app"
rsync -a --exclude='/PlugIns' --exclude='/Extensions' "$SOURCE/" "$APP/"
plutil -replace CFBundleIdentifier -string "$ID" "$APP/Info.plist"
plutil -insert AtelierScreenshotBuild -bool YES "$APP/Info.plist"
for key in WKCompanionAppBundleIdentifier WKAppBundleIdentifier WKRunsIndependentlyOfCompanionApp CFBundleURLTypes; do
    if plutil -extract "$key" raw "$APP/Info.plist" >/dev/null 2>&1; then
        plutil -remove "$key" "$APP/Info.plist"
    fi
done
plutil -replace WKWatchOnly -bool YES "$APP/Info.plist"
MAC_DERIVED_DATA=${MAC_DERIVED_DATA:-/tmp/DazzleScreenshotsMacDD}
if [[ ${SKIP_BUILD:-0} != 1 ]]; then
    MAC_DERIVED_DATA="$MAC_DERIVED_DATA" "$HERE/prepare-mac.sh"
fi
frameworks="$MAC_DERIVED_DATA/Build/Products/Debug"
xcrun swiftc -parse-as-library -F "$frameworks" -Xlinker -rpath -Xlinker "$frameworks" \
    "$HERE/Capture/WatchDeck.swift" "$BASE/Shared/RemoteProtocol.swift" -o "$DEST/WatchDeck"
for lang in en ja; do
    sampleDir=$(TMPDIR="$DEST" uv run --offline --quiet --with python-pptx python3 "$HERE/samples.py" "$lang")
    [[ -n $sampleDir && -d $sampleDir && ${sampleDir:A} == ${DEST:A}/* ]] || exit 1
    decks=("$sampleDir"/*.pptx(.N))
    [[ ${#decks} == 1 ]] || exit 1
    mkdir -p "$APP/$lang.lproj"
    "$DEST/WatchDeck" "$decks[1]" "$APP/$lang.lproj"
done
codesign --force --sign - --deep "$APP"
codesign --verify --deep "$APP"
print -r -- "$APP" >"$DD/isolated-watch-path"
