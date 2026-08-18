#!/bin/zsh
set -euo pipefail

# Build, Developer ID sign, package a read-only DMG, notarize the DMG, and staple it.
# Public distribution artifact is Dist/EjectNya-<version>.dmg only.
#
# Credential: Keychain profile HideakiMacNotary (override with NOTARY_PROFILE).

script_dir="${0:A:h}"
project_dir="${script_dir:h}"
app_dir="${project_dir}/Dist/EjectNya.app"
terms_src="${project_dir}/利用条件.txt"
signing_identity="${SIGNING_IDENTITY:-${CODESIGN_IDENTITY:-Developer ID Application: Hideaki Miyakawa (TUNVV23K35)}}"
notary_profile="${NOTARY_PROFILE:-HideakiMacNotary}"
expected_bundle_id="com.dev-nya.ejectnya"
expected_authority="Developer ID Application: Hideaki Miyakawa (TUNVV23K35)"

verify_dir=""
mount_point=""
notary_log=""

cleanup() {
  if [[ -n "${mount_point:-}" ]]; then
    hdiutil detach "$mount_point" -quiet 2>/dev/null || hdiutil detach "$mount_point" -force >/dev/null 2>&1 || true
    mount_point=""
  fi
  if [[ -n "${verify_dir:-}" ]]; then
    rm -rf "$verify_dir"
    verify_dir=""
  fi
  if [[ -n "${notary_log:-}" ]]; then
    rm -f "$notary_log"
    notary_log=""
  fi
}
trap cleanup EXIT

"${script_dir}/build-app.sh"

if [[ ! -d "$app_dir" ]]; then
  echo "error: app not found at $app_dir" >&2
  exit 1
fi
if [[ ! -f "$terms_src" ]]; then
  echo "error: terms not found at $terms_src" >&2
  exit 1
fi

bundle_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app_dir/Contents/Info.plist")"
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app_dir/Contents/Info.plist")"
dmg_path="${project_dir}/Dist/EjectNya-${version}.dmg"

if [[ "$bundle_id" != "$expected_bundle_id" ]]; then
  echo "error: unexpected bundle id: $bundle_id (expected $expected_bundle_id)" >&2
  exit 1
fi

echo "==> Signing with Developer ID (hardened runtime + timestamp)"
codesign --force --options runtime --timestamp --sign "$signing_identity" "$app_dir/Contents/MacOS/EjectNya"
codesign --force --options runtime --timestamp --sign "$signing_identity" "$app_dir"
codesign --verify --deep --strict --verbose=4 "$app_dir"

sign_info="$(codesign -dv --verbose=4 "$app_dir" 2>&1)"
if print -r -- "$sign_info" | grep -q 'Signature=adhoc'; then
  echo "error: app is still ad hoc signed; refusing to create a public DMG" >&2
  exit 1
fi
if ! print -r -- "$sign_info" | grep -F "Authority=$expected_authority" >/dev/null; then
  echo "error: app is not signed with $expected_authority" >&2
  exit 1
fi
if ! print -r -- "$sign_info" | grep -q 'Timestamp='; then
  echo "error: signed app is missing a secure timestamp" >&2
  exit 1
fi
if [[ ! -f "$app_dir/Contents/Info.plist" ]]; then
  echo "error: Info.plist missing from signed app" >&2
  exit 1
fi
if [[ ! -f "$app_dir/Contents/Resources/利用条件.txt" ]]; then
  echo "error: bundled 利用条件.txt missing from signed app" >&2
  exit 1
fi

echo "==> Creating read-only DMG from Developer ID signed app"
dmg_path="$("${script_dir}/build-dmg.sh")"

echo "==> Signing DMG with Developer ID and timestamp"
codesign --force --sign "$signing_identity" --timestamp "$dmg_path"
codesign --verify --verbose=4 "$dmg_path"

echo "==> Submitting DMG for notarization"
notary_log="$(mktemp /private/tmp/EjectNya-notary.XXXXXX)"
xcrun notarytool submit "$dmg_path" --keychain-profile "$notary_profile" --wait | tee "$notary_log"
if ! grep -E 'status:[[:space:]]*Accepted' "$notary_log" >/dev/null; then
  echo "error: notarization was not Accepted" >&2
  exit 1
fi
submission_id="$(awk '/[[:space:]]id:[[:space:]]/{print $2; exit}' "$notary_log")"

echo "==> Stapling and validating DMG"
xcrun stapler staple "$dmg_path"
xcrun stapler validate "$dmg_path"
spctl --assess --type open --context context:primary-signature --verbose=4 "$dmg_path"

echo "==> Stapling ticket onto the app, then rebuilding the public DMG"
xcrun stapler staple "$app_dir"
xcrun stapler validate "$app_dir"
dmg_path="$("${script_dir}/build-dmg.sh")"
codesign --force --sign "$signing_identity" --timestamp "$dmg_path"
codesign --verify --verbose=4 "$dmg_path"

echo "==> Submitting rebuilt DMG for notarization"
: > "$notary_log"
xcrun notarytool submit "$dmg_path" --keychain-profile "$notary_profile" --wait | tee "$notary_log"
if ! grep -E 'status:[[:space:]]*Accepted' "$notary_log" >/dev/null; then
  echo "error: rebuilt DMG notarization was not Accepted" >&2
  exit 1
fi
submission_id="$(awk '/[[:space:]]id:[[:space:]]/{print $2; exit}' "$notary_log")"

echo "==> Stapling and validating rebuilt DMG"
xcrun stapler staple "$dmg_path"
xcrun stapler validate "$dmg_path"
spctl --assess --type open --context context:primary-signature --verbose=4 "$dmg_path"

echo "==> Verifying mounted DMG on internal SSD"
verify_dir="$(mktemp -d /private/tmp/EjectNya-dmg-verify.XXXXXX)"
verify_dmg="$verify_dir/EjectNya-${version}.dmg"
cp "$dmg_path" "$verify_dmg"
attach_output="$(hdiutil attach "$verify_dmg" -nobrowse -readonly -mountrandom /private/tmp)"
print -r -- "$attach_output"
mount_point="$(print -r -- "$attach_output" | awk '/\/private\/tmp\//{print $NF; exit}')"
if [[ -z "$mount_point" || ! -d "$mount_point" ]]; then
  echo "error: failed to mount verification DMG on internal SSD" >&2
  exit 1
fi

if [[ ! -d "$mount_point/EjectNya.app" ]]; then
  echo "error: EjectNya.app missing from DMG" >&2
  exit 1
fi
if [[ ! -L "$mount_point/Applications" || "$(readlink "$mount_point/Applications")" != "/Applications" ]]; then
  echo "error: Applications symlink to /Applications missing from DMG" >&2
  exit 1
fi
if [[ ! -f "$mount_point/利用条件.txt" ]]; then
  echo "error: 利用条件.txt missing from DMG" >&2
  exit 1
fi
if ! cmp -s "$terms_src" "$mount_point/利用条件.txt"; then
  echo "error: DMG 利用条件.txt does not match repository 利用条件.txt" >&2
  exit 1
fi

mounted_app="$mount_point/EjectNya.app"
mounted_bundle_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$mounted_app/Contents/Info.plist")"
if [[ "$mounted_bundle_id" != "$expected_bundle_id" ]]; then
  echo "error: mounted app bundle id is $mounted_bundle_id" >&2
  exit 1
fi

echo "==> codesign --verify (mounted app)"
codesign --verify --deep --strict --verbose=4 "$mounted_app"
echo "==> stapler validate (mounted app)"
xcrun stapler validate "$mounted_app"
echo "==> spctl --assess --type execute (mounted app)"
spctl --assess --type execute --verbose=4 "$mounted_app"

echo "Notarized DMG: $dmg_path"
echo "Bundle ID: $bundle_id"
echo "Submission ID: ${submission_id:-unknown}"
echo "Notarization status: Accepted"
echo "DMG contents: EjectNya.app, Applications -> /Applications, 利用条件.txt"
echo "Terms source: $terms_src"
codesign -dv --verbose=4 "$mounted_app" 2>&1 | grep -E 'Identifier|Authority|TeamIdentifier|Timestamp|Runtime|Signature=|Notarization' || true

hdiutil detach "$mount_point"
mount_point=""
