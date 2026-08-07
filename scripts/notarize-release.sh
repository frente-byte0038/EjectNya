#!/bin/zsh
set -euo pipefail

# Build, Developer ID sign, notarize, staple, and produce Dist/EjectNya-<version>.zip
#
# Credentials (one of):
#   1) Keychain profile:
#        NOTARY_PROFILE=NAME   (default: HideakiMacNotary)
#   2) Apple ID:
#        APPLE_ID / APPLE_APP_SPECIFIC_PASSWORD / APPLE_TEAM_ID
#   3) App Store Connect API key:
#        APPLE_API_KEY_PATH (.p8) / APPLE_API_KEY_ID / APPLE_API_ISSUER

script_dir="${0:A:h}"
project_dir="${script_dir:h}"
app_dir="${project_dir}/Dist/EjectNya.app"
signing_identity="${SIGNING_IDENTITY:-${CODESIGN_IDENTITY:-Developer ID Application: Hideaki Miyakawa (TUNVV23K35)}}"
team_id="${APPLE_TEAM_ID:-TUNVV23K35}"
notary_profile="${NOTARY_PROFILE:-HideakiMacNotary}"

"${script_dir}/build-app.sh"

if [[ ! -d "$app_dir" ]]; then
  echo "error: app not found at $app_dir" >&2
  exit 1
fi

bundle_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app_dir/Contents/Info.plist")"
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app_dir/Contents/Info.plist")"
archive_path="${project_dir}/Dist/EjectNya-${version}.zip"

if [[ "$bundle_id" != "com.dev-nya.ejectnya" ]]; then
  echo "error: unexpected bundle id: $bundle_id (expected com.dev-nya.ejectnya)" >&2
  exit 1
fi

echo "==> Signing with Developer ID (hardened runtime + timestamp)"
codesign --force --options runtime --timestamp --sign "$signing_identity" "$app_dir/Contents/MacOS/EjectNya"
codesign --force --options runtime --timestamp --sign "$signing_identity" "$app_dir"
codesign --verify --deep --strict --verbose=2 "$app_dir"

rm -f "$archive_path"
ditto -c -k --sequesterRsrc --keepParent "$app_dir" "$archive_path"

notary_args=()
if [[ -n "${APPLE_API_KEY_PATH:-}" && -n "${APPLE_API_KEY_ID:-}" && -n "${APPLE_API_ISSUER:-}" ]]; then
  notary_args=(--key "$APPLE_API_KEY_PATH" --key-id "$APPLE_API_KEY_ID" --issuer "$APPLE_API_ISSUER")
elif [[ -n "${APPLE_ID:-}" && -n "${APPLE_APP_SPECIFIC_PASSWORD:-}" ]]; then
  notary_args=(--apple-id "$APPLE_ID" --password "$APPLE_APP_SPECIFIC_PASSWORD" --team-id "$team_id")
else
  notary_args=(--keychain-profile "$notary_profile")
fi

echo "==> Submitting for notarization"
xcrun notarytool submit "$archive_path" --wait "${notary_args[@]}"

echo "==> Stapling ticket"
xcrun stapler staple "$app_dir"
xcrun stapler validate "$app_dir"
spctl --assess --type execute --verbose=4 "$app_dir"

# Recreate the distributable archive after stapling so it includes the ticket and terms.
rm -f "$archive_path"
ditto -c -k --sequesterRsrc --keepParent "$app_dir" "$archive_path"

# Also place terms beside the ZIP for the distribution page package.
cp "$project_dir/利用条件.txt" "${project_dir}/Dist/利用条件.txt"

echo "Notarized app: $app_dir"
echo "Bundle ID: $bundle_id"
echo "Distributable ZIP: $archive_path"
echo "Terms: ${project_dir}/Dist/利用条件.txt"
codesign -dv --verbose=4 "$app_dir" 2>&1 | rg 'Identifier|Authority|TeamIdentifier|Timestamp|Runtime|Signature=|Notarization' || true
