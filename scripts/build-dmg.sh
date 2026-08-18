#!/bin/zsh
set -euo pipefail

# Package a Developer ID signed Dist/EjectNya.app into Dist/EjectNya-<version>.dmg.
# Refuses ad hoc signed apps. Public notarization is done by notarize-release.sh.

script_dir="${0:A:h}"
project_dir="${script_dir:h}"
app_dir="${project_dir}/Dist/EjectNya.app"
terms_src="${project_dir}/利用条件.txt"
expected_bundle_id="com.dev-nya.ejectnya"
expected_authority="Developer ID Application: Hideaki Miyakawa (TUNVV23K35)"

if [[ ! -d "$app_dir" ]]; then
  echo "error: app not found at $app_dir" >&2
  echo "run scripts/notarize-release.sh for a public DMG" >&2
  exit 1
fi
if [[ ! -f "$terms_src" ]]; then
  echo "error: terms not found at $terms_src" >&2
  exit 1
fi

bundle_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app_dir/Contents/Info.plist")"
if [[ "$bundle_id" != "$expected_bundle_id" ]]; then
  echo "error: unexpected bundle id: $bundle_id (expected $expected_bundle_id)" >&2
  exit 1
fi

sign_info="$(codesign -dv --verbose=4 "$app_dir" 2>&1)"
if print -r -- "$sign_info" | grep -q 'Signature=adhoc'; then
  echo "error: refusing to package an ad hoc signed app into a public DMG" >&2
  exit 1
fi
if ! print -r -- "$sign_info" | grep -F "Authority=$expected_authority" >/dev/null; then
  echo "error: app is not signed with $expected_authority" >&2
  exit 1
fi
if [[ ! -f "$app_dir/Contents/Info.plist" ]]; then
  echo "error: Info.plist missing" >&2
  exit 1
fi

version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app_dir/Contents/Info.plist")"
dmg_path="${project_dir}/Dist/EjectNya-${version}.dmg"
stage="$(mktemp -d "${TMPDIR:-/tmp}/EjectNya-dmg.XXXXXX")"
trap 'rm -rf "$stage"' EXIT

ditto "$app_dir" "$stage/EjectNya.app"
ln -s /Applications "$stage/Applications"
cp "$terms_src" "$stage/利用条件.txt"

if [[ ! -d "$stage/EjectNya.app" || ! -L "$stage/Applications" || ! -f "$stage/利用条件.txt" ]]; then
  echo "error: DMG staging is missing required items" >&2
  exit 1
fi

rm -f "$dmg_path"
hdiutil create -volname "EjectNya ${version}" -srcfolder "$stage" -ov -format UDZO "$dmg_path" >/dev/null
echo "$dmg_path"
