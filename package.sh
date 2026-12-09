#!/bin/zsh
# 生成可发布的预编译包：dist/HeadsetKey-<version>.zip
# 用法: ./package.sh [版本号]
set -euo pipefail

cd "$(dirname "$0")"

VERSION="${1:-1.0.0}"
APP_NAME="HeadsetKey"
DIST="dist"
APP="$DIST/$APP_NAME.app"
IDENTITY="headset-key local signing"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

echo "▸ 编译"
mkdir -p build
swiftc -O -target arm64-apple-macos14.0 -o build/headset-key Sources/main.swift

echo "▸ 组装 $APP"
rm -rf "$APP" "$DIST/$APP_NAME-$VERSION.zip"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp build/headset-key "$APP/Contents/MacOS/$APP_NAME"
[ -f AppIcon.icns ] && cp AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>$APP_NAME</string>
    <key>CFBundleIdentifier</key><string>com.songzz.headsetkey</string>
    <key>CFBundleName</key><string>$APP_NAME</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

if security find-identity -p codesigning "$KEYCHAIN" 2>/dev/null | grep -qF "$IDENTITY"; then
  echo "▸ 签名: $IDENTITY"
  codesign --force --sign "$IDENTITY" "$APP"
else
  echo "▸ 签名: ad-hoc（接收方首次启动需在 隐私与安全性 里点「仍要打开」）"
  codesign --force --sign - "$APP"
fi

echo "▸ 打包"
ditto -c -k --keepParent "$APP" "$DIST/$APP_NAME-$VERSION.zip"

echo
echo "✓ $DIST/$APP_NAME-$VERSION.zip"
ls -lh "$DIST/$APP_NAME-$VERSION.zip" | awk '{print "  大小:", $5}'
echo "  SHA256: $(shasum -a 256 "$DIST/$APP_NAME-$VERSION.zip" | awk '{print $1}')"
