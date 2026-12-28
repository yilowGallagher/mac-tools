#!/bin/zsh
# 改完程式碼後執行這個，重新產生「相簿小工具.app」
set -e
cd "${0:A:h}"
APP="${PWD:h}/相簿小工具.app" # App 放在外面那一層
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -O -swift-version 5 -target arm64-apple-macos14.0 *.swift -o "$APP/Contents/MacOS/AlbumTool"
cp Info.plist "$APP/Contents/Info.plist"
[[ -f AppIcon.icns ]] && cp AppIcon.icns "$APP/Contents/Resources/"
xattr -cr "$APP"
codesign --force --sign - "$APP"
echo "完成：$APP"
