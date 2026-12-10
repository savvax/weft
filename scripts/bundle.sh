#!/bin/bash
# Builds build/Weft.app: the app and the root helper inside, ad-hoc signed with the hardened runtime.
# The helper later recognises the app by the code directory hash printed at the end.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${VERSION:-0.1.0}"
APP_ID="org.weft.app"
# The launchd label and the helper paths derive from HelperProtocol.label: read it, keep one copy.
HELPER_ID="$(sed -nE 's/^  public static let label = "(.*)"$/\1/p' Sources/WeftShared/HelperProtocol.swift)"
[ -n "$HELPER_ID" ] || { echo "bundle.sh: HelperProtocol.label not found" >&2; exit 1; }

APP="build/Weft.app"
MACOS="$APP/Contents/MacOS"
RESOURCES="$APP/Contents/Resources"

swift build -c release --product Weft
swift build -c release --product weft-helper
BIN="$(swift build -c release --show-bin-path)"

rm -rf "$APP"
mkdir -p "$MACOS" "$RESOURCES"
cp "$BIN/Weft" "$BIN/weft-helper" "$MACOS/"
# `Bundle.module` (SwiftPM's generated resource_bundle_accessor.swift) tries `Bundle.main.resourceURL`
# first. For an executable inside `Contents/MacOS`, `Bundle.main` is the `.app` bundle even when it is
# started from a terminal, so `Contents/Resources` is where it must be. (Its last candidate,
# `Bundle.main.bundleURL`, is for `swift run`, where the bundle lies next to the executable.)
cp -R "$BIN"/Weft_*.bundle "$RESOURCES/"
sed "s/@VERSION@/$VERSION/g" packaging/Info.plist > "$APP/Contents/Info.plist"

# The helper first: the app is signed without --deep, so the helper keeps its own identifier.
codesign --force --sign - --options runtime --timestamp=none --identifier "$HELPER_ID" "$MACOS/weft-helper"
codesign --force --sign - --options runtime --timestamp=none --identifier "$APP_ID" "$APP"

codesign --verify --strict --deep "$APP"
# 0x10000 is the runtime flag; an ad-hoc signature adds 0x2 (adhoc). Read to the end: `grep -q` exits
# at the first match and codesign would then die of SIGPIPE under pipefail.
codesign -dv "$APP" 2>&1 | grep -E 'flags=0x[0-9a-f]+\([^)]*runtime\)' >/dev/null
codesign -dvvv "$APP" 2>&1 | grep '^CDHash='
