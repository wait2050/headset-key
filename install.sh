#!/bin/zsh
# 编译 → 打包成 .app → 安装 LaunchAgent
set -e

cd "$(dirname "$0")"

APP_NAME="HeadsetKey"
APP_DIR="$HOME/Applications/$APP_NAME.app"
AGENT_PLIST="$HOME/Library/LaunchAgents/com.songzz.headsetkey.plist"
LOG_DIR="$HOME/Library/Logs"


IDENTITY="headset-key local signing"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

if ! security find-identity -p codesigning "$KEYCHAIN" 2>/dev/null | grep -qF "$IDENTITY"; then
  echo "▸ 尚未创建签名身份，先运行 make-cert.sh"
  ./make-cert.sh || { echo "  证书创建失败，本次退回 ad-hoc 签名（重建后需重新授权）"; IDENTITY=""; }
  echo
fi

if [ -n "${IDENTITY:-}" ] && security find-identity -p codesigning "$KEYCHAIN" 2>/dev/null | grep -qF "$IDENTITY"; then
  SIGN_ARGS=(--force --sign "$IDENTITY")
  echo "▸ 使用固定身份签名: $IDENTITY"
else
  SIGN_ARGS=(--force --sign -)
  echo "▸ 使用 ad-hoc 签名（重建后需重新授权）"
fi

echo "▸ 编译"
mkdir -p build
swiftc -O -target arm64-apple-macos14.0 -o build/headset-key Sources/main.swift

echo "▸ 打包 $APP_DIR"
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
cp build/headset-key "$APP_DIR/Contents/MacOS/$APP_NAME"
[ -f AppIcon.icns ] && cp AppIcon.icns "$APP_DIR/Contents/Resources/AppIcon.icns"

cat > "$APP_DIR/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>HeadsetKey</string>
    <key>CFBundleIdentifier</key><string>com.songzz.headsetkey</string>
    <key>CFBundleName</key><string>HeadsetKey</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

codesign "${SIGN_ARGS[@]}" "$APP_DIR" 2>/dev/null || echo "  (签名失败)"

echo "▸ 安装 LaunchAgent"
mkdir -p "$LOG_DIR" "$(dirname "$AGENT_PLIST")"
cat > "$AGENT_PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key><string>com.songzz.headsetkey</string>
    <key>ProgramArguments</key>
    <array>
        <string>$APP_DIR/Contents/MacOS/$APP_NAME</string>
        <string>run</string>
    </array>
    <key>RunAtLoad</key><true/>
    <key>KeepAlive</key><true/>
    <key>StandardOutPath</key><string>$LOG_DIR/HeadsetKey.log</string>
    <key>StandardErrorPath</key><string>$LOG_DIR/HeadsetKey.log</string>
    <key>ProcessType</key><string>Interactive</string>
</dict>
</plist>
PLIST

launchctl bootout "gui/$(id -u)/com.songzz.headsetkey" 2>/dev/null || true
if launchctl bootstrap "gui/$(id -u)" "$AGENT_PLIST" 2>/dev/null; then
  AGENT_OK=1
else
  AGENT_OK=0
fi

echo
if [ "$AGENT_OK" = "1" ]; then
  echo "✓ 已注册开机自启"
else
  echo "! 自启注册失败，改为手动添加：系统设置 → 通用 → 登录项 → 添加 $APP_DIR"
fi

echo "✓ 安装完成"
echo "  程序:  $APP_DIR"
echo "  配置:  $HOME/.config/headset-key/config.json"
echo "  日志:  $LOG_DIR/HeadsetKey.log"
echo
echo "首次使用需要在「系统设置 → 隐私与安全性」里给 $APP_NAME 授权："
echo "  · 输入监控（读取耳机按键，必须）"
echo "  · 辅助功能（模拟按键，必须）"
