#!/bin/bash
set -euo pipefail

archive=${1:?Pass the locally built Kabe.zip}
apps="${HOME:?}/Applications"
destination="$apps/Kabe.app"
if [[ -L "$apps" || -e "$destination" || -L "$destination" ]]; then
    echo "Use a real Applications folder and remove any existing Kabe.app before installing." >&2
    exit 1
fi
mkdir -p "$apps"
stage=$(mktemp -d "$apps/.kabe.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
ditto -x -k "$archive" "$stage"
app="$stage/Kabe.app"
extension="$app/Contents/Extensions/KabeWallpaperExtension.appex"
codesign --verify --strict -R='identifier "com.zillydev.kabe.wallpaper"' "$extension"
codesign --verify --strict --deep -R='identifier "com.zillydev.kabe"' "$app"
mv -n "$app" "$apps/"
[[ ! -e "$app" ]] || { echo "Refusing to replace $destination." >&2; exit 1; }
open -g "$destination"
echo "Installed $destination"
echo "Run $destination/Contents/MacOS/Kabe --help for playback and login controls."
