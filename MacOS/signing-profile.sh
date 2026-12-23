#!/bin/zsh
# 让签名设置和构建沿用同一个本机身份。签名身份不影响功能或构建路径。
installed_plist="$HOME/Applications/BetterFI.app/Contents/Info.plist"
signing_profile=${BETTERFI_BUILD_VARIANT:-}
if [[ -z "$signing_profile" && -f "$installed_plist" ]]; then
    if [[ "$(plutil -extract CFBundleIdentifier raw -o - "$installed_plist" 2>/dev/null)" == io.bettergi.mac.tcg ]]; then
        signing_profile=tcg
    fi
fi

# 兼容之前使用独立钥匙串的安装，保留对应的应用标识和授权。
if [[ "$signing_profile" == tcg ]]; then
    identity="BetterFI TCG Local Development"
    signing_root="$HOME/Library/Application Support/BetterFI TCG Signing"
    keychain="$HOME/Library/Keychains/BetterFI-TCG-Signing.keychain-db"
else
    identity="BetterGI Local Development"
    signing_root="$HOME/Library/Application Support/BetterGI Mac Signing"
    keychain="$HOME/Library/Keychains/BetterGI-Mac-Signing.keychain-db"
fi
password_file="$signing_root/keychain-password"
