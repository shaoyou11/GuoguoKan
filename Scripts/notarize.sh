#!/bin/bash
# Runs only inside the protected release environment on a hosted Mac.
set -euo pipefail
umask 077
[[ "$GITHUB_REF_TYPE" = tag && "$GITHUB_REF_NAME" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]
: "$MAC_CERT_P12" "$MAC_CERT_PASSWORD" "$NOTARY_KEY" "$NOTARY_KEY_ID" "$NOTARY_ISSUER"
for value in "$MAC_CERT_P12" "$MAC_CERT_PASSWORD" "$NOTARY_KEY" "$NOTARY_KEY_ID" "$NOTARY_ISSUER"; do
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
    if [[ -f "$temp/key.p8" ]]; then unlink "$temp/key.p8"; fi
}
trap cleanup_signing EXIT
password=$(openssl rand -hex 32)
security create-keychain -p "$password" "$chain"
security set-keychain-settings -lut 7200 "$chain"
security unlock-keychain -p "$password" "$chain"
security default-keychain -d user -s "$chain"
printf %s "$MAC_CERT_P12" | base64 -D > "$temp/dist.p12"
printf %s "$NOTARY_KEY" | base64 -D > "$temp/key.p8"
security import "$temp/dist.p12" -P "$MAC_CERT_PASSWORD" -k "$chain" -T /usr/bin/codesign >/dev/null
unset MAC_CERT_P12 MAC_CERT_PASSWORD NOTARY_KEY
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$password" "$chain" >/dev/null
identity=$(security find-identity -v -p codesigning "$chain" | awk '/Developer ID Application:/{print $2}')
[[ "$identity" =~ ^[A-Fa-f0-9]{40}$ ]] || { echo "需提供唯一有效的 Developer ID Application 身份"; exit 1; }
framework="$app/Contents/Frameworks/Sparkle.framework"
for part in "$framework"/Versions/B/XPCServices/{Downloader,Installer}.xpc "$framework/Versions/B/Autoupdate" "$framework/Versions/B/Updater.app" "$framework" "$app"; do
    codesign --force --options runtime --timestamp --keychain "$chain" --sign "$identity" "$part"
done
codesign --verify --deep --strict "$app"
ditto -c -k --norsrc --noextattr --noacl --keepParent "$app" "$temp/submit.zip"
xcrun notarytool submit "$temp/submit.zip" --key "$temp/key.p8" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER" \
    --wait --timeout 45m --output-format json > "$temp/result.json" || { echo 'Apple 公证提交失败或超时，未发布'; exit 1; }
[[ "$(plutil -extract status raw "$temp/result.json")" = Accepted ]] || { echo 'Apple 未通过公证，停止发布'; exit 1; }
xcrun stapler staple "$app"
xcrun stapler validate "$app"
spctl --assess --type execute "$app"
ditto -c -k --norsrc --noextattr --noacl --keepParent "$app" "$temp/final.zip"
mv "$temp/final.zip" "$zip"
echo "Apple 公证和本机 Gatekeeper 验证通过"
