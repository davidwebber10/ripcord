#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
swift build -c release
binary="$(swift build -c release --show-bin-path)/Ripcord"
app="$PWD/dist/Ripcord.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Resources/Info.plist "$app/Contents/Info.plist"
install -m 755 "$binary" "$app/Contents/MacOS/Ripcord"
swift scripts/DrawIcon.swift .build/Ripcord.iconset
/usr/bin/iconutil -c icns .build/Ripcord.iconset -o "$app/Contents/Resources/Ripcord.icns"
/usr/bin/codesign -s - --force --identifier dev.local.ripcord "$app"
/usr/bin/codesign --verify --strict "$app"
echo "$app"
