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
previous="$stage/previous.app"
clean_up() {
    # An interrupted swap leaves the only copy of the old bundle in the stage.
    if [[ -d "$previous" && ! -e "$destination" ]]; then
        mv "$previous" "$destination"
    fi
    rm -rf "$stage"
}
trap clean_up EXIT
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
companion_stopped=0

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
        companion_stopped=1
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

open_companion() {
    open -g "$destination"
}

print_open_hint() {
    echo "Open $destination yourself to start Kabe." >&2
}

reload_wallpaper_agent() {
    [[ "$reload_wallpaper" == "1" ]] || return 0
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
}

# Leave the Mac as it was found: previous bundle in place, its companion running, its wallpaper live.
roll_back() {
    if [[ -d "$previous" ]]; then
        rm -rf "$destination"
        mv "$previous" "$destination"
    elif [[ "$reinstall" == "0" ]]; then
        rm -rf "$destination"
    fi
    if [[ "$companion_stopped" == "1" ]]; then
        open_companion || print_open_hint
    fi
    reload_wallpaper_agent
    echo "$1" >&2
    exit 1
}

if [[ "$reinstall" == "1" ]]; then
    mv "$destination" "$previous" || roll_back "Failed to replace $destination."
fi
mv "$app" "$destination" || roll_back "Failed to install $destination."

companion_opened=1
if [[ "${KABE_INSTALL_SKIP_LAUNCH:-}" != "1" ]]; then
    "$binary" --enable-login ||
        roll_back "Failed to enable launch at login; restored previous bundle."
    open_companion || companion_opened=0
fi

reload_wallpaper_agent

if [[ "$companion_opened" == "0" ]]; then
    print_open_hint
    exit 1
fi

echo "Installed $destination"
echo "Edit ~/.config/kabe/config.json to configure video, coverage_threshold and power_policy."
