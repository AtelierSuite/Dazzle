#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
WEB="$PWD"
SWIFT="${SWIFT_TOOLCHAIN:-$HOME/Library/Developer/Toolchains/swift-6.4.2-RELEASE.xctoolchain}/usr/bin/swift"
SDK="${SWIFT_SDK:-swift-6.4.2-RELEASE_wasm}"
cd engine/swift
"$SWIFT" run -c release strings-tool "$WEB/build/strings" \
    "app=$WEB/strings/Localizable.xcstrings,$WEB/../Common/Localizable.xcstrings,$WEB/../Engine/DazzleEngine/Localizable.xcstrings"
"$SWIFT" build --swift-sdk "$SDK" --build-tests --disable-xctest -Xswiftc -gnone -Xlinker -z -Xlinker stack-size=16777216
BIN=$("$SWIFT" build --swift-sdk "$SDK" --show-bin-path)
cd "$WEB"
node --stack-size=3900 engine/tests/wasi.mjs "$BIN/DazzleTests-test-runner.wasm" "$@"
