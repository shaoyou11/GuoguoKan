#!/bin/bash
# Runs only inside the protected release environment on a hosted Mac.
set -euo pipefail
umask 077
[[ "$GITHUB_REF_TYPE" = tag && "$GITHUB_REF_NAME" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]
: "$MAC_CERT_P12" "$MAC_CERT_PASSWORD"
for value in "$MAC_CERT_P12" "$MAC_CERT_PASSWORD"; do
    [[ -n "$value" ]] || { echo "缺少签名或公证凭据，停止发布"; exit 1; }
done
out="$GUOGUOKAN_OUTPUT_DIR"
app="$out/特好看.app"
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")
[[ "$GITHUB_REF_NAME" = "v$version" ]]
zip="$out/GuoguoKan-$version-arm64.zip"
temp=$(mktemp -d "$RUNNER_TEMP/sign.XXXXXXXX")
chain="$temp/release.keychain-db"
original=$(security default-keychain -d user | sed 's/^[[:space:]]*"//;s/"$//')
cleanup_signing() {
    security default-keychain -d user -s "$original" >/dev/null 2>&1 || true
    security delete-keychain "$chain" >/dev/null 2>&1 || true
    if [[ -f "$temp/dist.p12" ]]; then unlink "$temp/dist.p12"; fi
}
trap cleanup_signing EXIT
password=$(openssl rand -hex 32)
security create-keychain -p "$password" "$chain"
security set-keychain-settings -lut 7200 "$chain"
security unlock-keychain -p "$password" "$chain"
security default-keychain -d user -s "$chain"
printf %s "$MAC_CERT_P12" | base64 -D > "$temp/dist.p12"
security import "$temp/dist.p12" -P "$MAC_CERT_PASSWORD" -k "$chain" -T /usr/bin/codesign >/dev/null
unset MAC_CERT_P12 MAC_CERT_PASSWORD
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$password" "$chain" >/dev/null
identity=$(security find-identity -v -p codesigning "$chain" | awk '/Developer ID Application:/{print $2}')
[[ "$identity" =~ ^[A-Fa-f0-9]{40}$ ]] || { echo "需提供唯一有效的 Developer ID Application 身份"; exit 1; }
framework="$app/Contents/Frameworks/Sparkle.framework"
for part in "$framework"/Versions/B/XPCServices/{Downloader,Installer}.xpc "$framework/Versions/B/Autoupdate" "$framework/Versions/B/Updater.app" "$framework" "$app"; do
    codesign --force --options runtime --timestamp --keychain "$chain" --sign "$identity" "$part"
done
codesign --verify --deep --strict "$app"
ditto -c -k --norsrc --noextattr --noacl --keepParent "$app" "$temp/signed.zip"
mv "$temp/signed.zip" "$zip"
