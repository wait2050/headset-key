#!/bin/zsh
# 一次性创建自签名代码签名身份。
# 目的：让 App 的签名指纹固定下来，重建后系统里授过的权限不会失效。
# 证书不进任何信任设置，只允许 /usr/bin/codesign 使用它的私钥。
set -euo pipefail

NAME="headset-key local signing"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

if security find-identity -p codesigning "$KEYCHAIN" 2>/dev/null | grep -qF "$NAME"; then
  echo "✓ 签名身份已存在，无需重复创建"
  security find-identity -p codesigning "$KEYCHAIN" | grep -F "$NAME"
  exit 0
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
PASS="$(openssl rand -hex 16)"

echo "▸ 生成证书"
openssl req -x509 -newkey rsa:2048 \
  -keyout "$WORK/k.pem" -out "$WORK/c.pem" \
  -days 3650 -nodes -subj "/CN=$NAME" \
  -addext "keyUsage=critical,digitalSignature" \
  -addext "extendedKeyUsage=critical,codeSigning" 2>/dev/null

echo "▸ 打包 p12（用 3DES 兼容算法，避免 security import 拒绝）"
openssl pkcs12 -export -out "$WORK/i.p12" \
  -inkey "$WORK/k.pem" -in "$WORK/c.pem" \
  -passout "pass:$PASS" -name "$NAME" \
  -macalg sha1 -certpbe PBE-SHA1-3DES -keypbe PBE-SHA1-3DES

echo "▸ 导入登录钥匙串（如提示输入密码，请输入你的登录密码）"
security import "$WORK/i.p12" -k "$KEYCHAIN" -P "$PASS" -T /usr/bin/codesign -A

echo
if security find-identity -p codesigning "$KEYCHAIN" 2>/dev/null | grep -qF "$NAME"; then
  echo "✓ 签名身份创建成功："
  security find-identity -p codesigning "$KEYCHAIN" | grep -F "$NAME"
  echo
  echo "下一步：运行 ./install.sh，它会用这个身份签名。"
  echo "之后在系统设置里授权一次，以后重建都不会再掉权限。"
else
  echo "✗ 仍然找不到签名身份，请把上面的输出发给我"
  exit 1
fi
