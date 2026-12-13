#!/bin/bash
set -euo pipefail

archive=${1:?Pass the locally built Kabe.zip}
apps="${HOME:?}/Applications"
destination="$apps/Kabe.app"
if [[ -L "$apps" || -L "$destination" ]]; then
    echo "Use a real Applications folder and a real Kabe.app bundle before installing." >&2
    exit 1
fi
if [[ -e "$destination" && ! -d "$destination" ]]; then
    echo "Refusing to replace non-bundle file at $destination." >&2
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

binary="$destination/Contents/MacOS/Kabe"
extension_bin="$destination/Contents/Extensions/KabeWallpaperExtension.appex/Contents/MacOS/KabeWallpaperExtension"
wallpaper_store="$HOME/Library/Application Support/com.apple.wallpaper/Store/Index.plist"
reinstall=0
reload_wallpaper=0

matching_pids() {
    local target=$1
    ps -ax -o pid=,comm= | awk -v bin="$target" '
        {
            pid = $1
            sub(/^[[:space:]]*[0-9]+[[:space:]]+/, "")
            if ($0 == bin) print pid
        }
    '
}

if [[ -d "$destination" ]]; then
    reinstall=1
    if [[ "${KABE_INSTALL_SKIP_LAUNCH:-}" != "1" ]] && ps -ax -o comm= | grep -Fqx "$extension_bin"; then
        reload_wallpaper=1
    elif [[ -f "$wallpaper_store" ]] && plutil -p "$wallpaper_store" 2>/dev/null | grep -Fq "com.zillydev.kabe.wallpaper"; then
        reload_wallpaper=1
    fi
fi

if [[ "$reinstall" == "1" && "${KABE_INSTALL_SKIP_LAUNCH:-}" != "1" ]]; then
    pids=$(matching_pids "$binary")
    if [[ -n "$pids" ]]; then
        while IFS= read -r pid; do
            [[ -n "$pid" ]] && kill "$pid" 2>/dev/null || true
        done <<< "$pids"
        for ((i=0; i<50; i++)); do
            [[ -z "$(matching_pids "$binary")" ]] && break
            sleep 0.1
        done
        remaining=$(matching_pids "$binary")
        if [[ -n "$remaining" ]]; then
            while IFS= read -r pid; do
                [[ -n "$pid" ]] && kill -9 "$pid" 2>/dev/null || true
            done <<< "$remaining"
            sleep 0.2
            if [[ -n "$(matching_pids "$binary")" ]]; then
                echo "Failed to stop running Kabe companion before replacing $destination." >&2
                exit 1
            fi
        fi
    fi
fi

previous="$stage/previous.app"
rollback() {
    rm -rf "$destination"
    if [[ -d "$previous" ]]; then
        mv "$previous" "$destination"
    fi
}

if [[ "$reinstall" == "1" ]]; then
    mv "$destination" "$previous"
fi
if ! mv "$app" "$destination"; then
    rollback
    echo "Failed to install $destination." >&2
    exit 1
fi

if [[ "${KABE_INSTALL_SKIP_LAUNCH:-}" != "1" ]]; then
    if ! "$binary" --enable-login; then
        rollback
        echo "Failed to enable launch at login; restored previous bundle." >&2
        exit 1
    fi
    open -g "$destination"
fi

if [[ "$reload_wallpaper" == "1" ]]; then
    echo "Reloading WallpaperAgent for updated Kabe wallpaper extension."
    if [[ "${KABE_INSTALL_SKIP_LAUNCH:-}" != "1" ]]; then
        for ((i=0; i<30; i++)); do
            if pluginkit -m -p com.apple.wallpaper 2>/dev/null | grep -Fq "com.zillydev.kabe.wallpaper"; then
                break
            fi
            sleep 0.1
        done
        killall WallpaperAgent 2>/dev/null || true
    fi
fi

echo "Installed $destination"
echo "Edit ~/.config/kabe/config.json to configure video, coverage_threshold and power_policy."
