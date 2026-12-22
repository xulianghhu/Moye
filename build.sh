#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
if [[ -z "${DEVELOPER_DIR:-}" && -x /Library/Developer/CommandLineTools/usr/bin/swiftc ]]; then
    export DEVELOPER_DIR=/Library/Developer/CommandLineTools
fi
output="${1:-$PWD/build}"
mkdir -p "$output"
output=$(cd "$output" && pwd)
app="$output/墨叶.app"
contents="$app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources" "$output/InkLeaf.iconset"
plutil -lint Info.plist
cp Info.plist "$contents/Info.plist"
cp Resources/*.ttf Resources/*.txt "$contents/Resources/"
python3 Tools/Kindle/build_reader.py "$contents/MacOS/KindleReader" --sources "$contents/Resources/Kindle"
codesign --force --sign - --timestamp=none "$contents/MacOS/KindleReader"
swift Tools/icon.swift "$output/InkLeaf.iconset"
iconutil --convert icns "$output/InkLeaf.iconset" --output "$contents/Resources/InkLeaf.icns"
flags=()
if [[ "${UI_TEST:-0}" == 1 ]]; then
    flags+=(-D UI_TEST Tools/Exercise.swift)
fi
swiftc -swift-version 5 -O -whole-module-optimization -target arm64-apple-macos13.0 \
    -import-objc-header Sources/Zip.h Sources/*.swift ${flags[@]+"${flags[@]}"} \
    -larchive -lz -o "$contents/MacOS/InkLeaf"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --deep --strict "$app"
if [[ "${UI_TEST:-0}" != 1 ]]; then
    version=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Info.plist)
    (cd "$output" && python3 -m zipfile -c "墨叶-$version-Mac.zip" 墨叶.app)
fi
