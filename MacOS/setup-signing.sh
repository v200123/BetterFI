#!/bin/zsh
set -eu

# 创建仅供本机 BetterGI Mac 开发构建使用的固定签名身份。
# 私钥保存在独立钥匙串中；仓库只保存脚本，不保存密码或私钥。
source "${0:A:h}/signing-profile.sh"
certificate="$signing_root/cert.pem"
umask 077
mkdir -p "$signing_root"

if [[ ! -f "$password_file" ]]; then
    openssl rand -hex 32 > "$password_file"
fi
password=$(<"$password_file")

if [[ ! -f "$keychain" ]]; then
    security create-keychain -p "$password" "$keychain"
fi
security unlock-keychain -p "$password" "$keychain"

# 本地自签身份不需要设为系统受信任根证书。重跑时也要识别已导入的身份，避免更换密钥。
if ! security find-identity -p codesigning "$keychain" | grep -Fq "\"$identity\""; then
    work=$(mktemp -d "$signing_root/.cert.XXXXXXXX")
    trap 'rm -rf -- "$work"' EXIT
    /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -sha256 \
        -keyout "$work/key.pem" -out "$certificate" -days 3650 \
        -subj "/CN=$identity" \
        -addext "basicConstraints=critical,CA:false" \
        -addext "keyUsage=critical,digitalSignature" \
        -addext "extendedKeyUsage=critical,codeSigning" >/dev/null 2>&1
    # macOS 自带的 LibreSSL 已支持钥匙串需要的 PKCS#12 格式，没有 OpenSSL 3 的 -legacy 参数。
    /usr/bin/openssl pkcs12 -export -descert -inkey "$work/key.pem" -in "$certificate" \
        -out "$work/identity.p12" -passout "file:$password_file"
    security import "$work/identity.p12" -x -k "$keychain" -P "$password" \
        -T /usr/bin/codesign >/dev/null
    security set-key-partition-list -S apple-tool:,apple:,codesign: \
        -s -k "$password" "$keychain" >/dev/null
fi

# 只在专用钥匙串中查找证书，构建时也显式指定该钥匙串。
security find-identity -p codesigning "$keychain" | grep -Fq "\"$identity\""
printf '签名身份已就绪：%s\n' "$identity"
