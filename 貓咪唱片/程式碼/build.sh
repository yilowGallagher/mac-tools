#!/bin/zsh
# 改完程式碼後執行這個，重新產生「貓咪唱片.app」
set -e
cd "${0:A:h}"
APP="${PWD:h}/貓咪唱片.app" # App 放在外面那一層
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -O -swift-version 5 -target arm64-apple-macos14.0 *.swift -o "$APP/Contents/MacOS/CatVinyl"
cp Info.plist "$APP/Contents/Info.plist"
[[ -f AppIcon.icns ]] && cp AppIcon.icns "$APP/Contents/Resources/"
rm -rf "$APP/Contents/Resources/貓咪"
cp -R 貓咪 "$APP/Contents/Resources/貓咪"
xattr -cr "$APP"
codesign --force --sign - "$APP"
echo "完成：$APP"
