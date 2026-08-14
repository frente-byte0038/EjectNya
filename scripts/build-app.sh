#!/bin/zsh
set -euo pipefail

script_dir="${0:A:h}"
project_dir="${script_dir:h}"
build_dir="${project_dir}/.build/release"
app_dir="${project_dir}/Dist/EjectNya.app"
build_arch="$(uname -m)"

cd "$project_dir"
mkdir -p "$build_dir" "${project_dir}/.build/module-cache"
CLANG_MODULE_CACHE_PATH="${project_dir}/.build/module-cache" swiftc -O -target "${build_arch}-apple-macosx13.0" -framework SwiftUI \
  "$project_dir"/Sources/EjectNyaCore/*.swift "$project_dir"/Sources/EjectNya/*.swift -o "$build_dir/EjectNya"
rm -rf "$app_dir"
mkdir -p "$app_dir/Contents/MacOS" "$app_dir/Contents/Resources"
cp "$build_dir/EjectNya" "$app_dir/Contents/MacOS/"
cp "$project_dir/Resources/Info.plist" "$app_dir/Contents/"
cp "$project_dir/Resources/EjectNya.icns" "$app_dir/Contents/Resources/"
cp "$project_dir/Resources/利用条件.txt" "$app_dir/Contents/Resources/"
codesign --force --sign - "$app_dir"
echo "$app_dir"
