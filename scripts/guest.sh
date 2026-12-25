#!/bin/bash
set -euo pipefail

share='/Volumes/My Shared Files/kabe'
[[ $(sysctl -n kern.hv_vmm_present) == 1 && -f "$share/Kabe.zip" && "$0" == "$share/start" ]] || {
    echo 'Run make proofs to start the disposable guest.' >&2
    exit 1
}
cd "$share"
exec >> guest.log 2>&1
trap 'echo $? > exit-code' EXIT

wait_for() {
    for ((i=0; i<240; i++)); do
        [[ -e "$1" ]] && return
        sleep 0.5
    done
    echo "Timed out waiting for $1"
    exit 1
}

sw_vers
csrutil status | grep 'status: enabled'
spctl --status || [[ $? == 1 ]]

app="$HOME/Applications/Kabe.app"
binary="$app/Contents/MacOS/Kabe"
config_dir="$HOME/.config/kabe"
config="$config_dir/config.json"
boot=$(sysctl -n kern.bootsessionuuid)
echo "Guest boot $boot"

companion() {
    ps -ax -o pid=,comm= | awk -v bin="$binary" '
        {
            pid = $1
            sub(/^[[:space:]]*[0-9]+[[:space:]]+/, "")
            if ($0 == bin) print pid
        }
    '
}

write_config() {
    local policy=$1
    local threshold=${2:-90}
    mkdir -p "$config_dir"
    local tmp="$config_dir/config.tmp"
    printf '{"video":"%s/loop.mp4","coverage_threshold":%s,"power_policy":"%s"}\n' \
        "$share" "$threshold" "$policy" > "$tmp"
    mv "$tmp" "$config"
}

wait_control_change() {
    local previous_id=$1
    for ((i=0; i<120; i++)); do
        if [[ -f /Users/Shared/Kabe/control.json ]]; then
            local current_id
            current_id=$(plutil -extract id raw -o - /Users/Shared/Kabe/control.json 2>/dev/null || true)
            if [[ -n "$current_id" && "$current_id" != "$previous_id" ]]; then
                return 0
            fi
        fi
        sleep 0.2
    done
    echo "Timed out waiting for control.json to update from $previous_id"
    exit 1
}

if [[ -f first-boot ]]; then
    [[ "$boot" != "$(cat first-boot)" ]]
    pid=$(companion)
    [[ "$pid" =~ ^[0-9]+$ ]] || { echo "Expected one Kabe companion at login, found: $pid"; exit 1; }
    ps -p "$pid" -o pid,lstart,command
    wait_for /Users/Shared/Kabe/desktop.json
    cp /Users/Shared/Kabe/desktop.json login.json
    [[ $(plutil -extract videoID raw -o - login.json) == "$(plutil -extract video.id raw -o - wake.request)" ]]
    echo "Verified companion launched automatically at login"
    exit 0
fi

echo "$boot" > first-boot
/usr/bin/log stream --style compact --level info --predicate 'subsystem == "com.zillydev.kabe.wallpaper" OR process == "KabeWallpaperExtension" OR eventMessage CONTAINS[c] "com.zillydev.kabe.wallpaper"' > extension.log &
logger_pid=$!
trap 'echo $? > exit-code; kill "$logger_pid" 2>/dev/null || true' EXIT

mkdir -p -m 700 /Users/Shared/Kabe
touch /Users/Shared/Kabe/diagnostics

bash "$share/install" "$share/Kabe.zip"
sleep 2
pluginkit -m -v -p com.apple.wallpaper | grep -F com.zillydev.kabe.wallpaper
pmset -g batt | tee power.log
pmset -g cap >> power.log

cp guest-cover "$HOME/guest-cover"
chmod +x "$HOME/guest-cover"

prev_id=""
for step in poster play battery off low cover uncover lock sleep wake; do
    case "$step" in
        cover) "$HOME/guest-cover" & cover_pid=$! ;;
        uncover) kill "$cover_pid"; wait "$cover_pid" || true ;;
        lock) "$HOME/guest-cover" & cover_pid=$! ;;
        sleep) pmset displaysleepnow ;;
    esac
    case "$step" in
        poster)
            write_config low
            wait_control_change "$prev_id"
            ;;
        battery|off|low)
            write_config "$step"
            wait_control_change "$prev_id"
            ;;
    esac
    prev_id=$(plutil -extract id raw -o - /Users/Shared/Kabe/control.json)
    cp /Users/Shared/Kabe/control.json "$step.request"
    if [[ "$step" == poster ]]; then
        cp /Users/Shared/Kabe/*.mp4.png poster.png
        wait_for open-settings
        open 'x-apple.systempreferences:com.apple.Wallpaper-Settings.extension'
    fi
    while [[ ! -f "$step.seen" && ! -f finish ]]; do
        if [[ -f /Users/Shared/Kabe/desktop.json && ( "$step" == lock || "$step" == sleep || "$step" == wake ) ]]; then
            cp /Users/Shared/Kabe/desktop.json desktop.tmp
            mv desktop.tmp desktop.json
        fi
        if [[ -f /Users/Shared/Kabe/status.json ]] && cp /Users/Shared/Kabe/status.json status.tmp 2>/dev/null; then
            pid=$(plutil -extract pid raw -o - status.tmp 2>/dev/null || true)
            if [[ -n "$pid" ]] && ps -p "$pid" -o comm= | grep -q '/KabeWallpaperExtension$'; then
                mv status.tmp status.json
            fi
        fi
        sleep 0.25
    done
    [[ ! -f finish ]] || break
    cat status.json
    ps -p "$pid" -o pid,comm
done

if [[ -n "${cover_pid:-}" ]]; then
    kill "$cover_pid" 2>/dev/null || true
    wait "$cover_pid" 2>/dev/null || true
fi

pid=$(companion)
[[ "$pid" =~ ^[0-9]+$ ]]
kill -9 "$pid"
for ((i=0; i<60; i++)); do
    reopened=$(companion)
    [[ "$reopened" =~ ^[0-9]+$ && "$reopened" != "$pid" ]] && break
    sleep 0.5
done
[[ "$reopened" =~ ^[0-9]+$ && "$reopened" != "$pid" ]] || {
    echo "The wallpaper did not reopen the companion within 30 s"
    exit 1
}
echo "Verified the wallpaper reopened companion $pid as $reopened"

# Exclude window restoration, stale observations and the wallpaper as evidence of launch at login.
# A fresh extension has seen no companion, so it reopens none.
kill "$logger_pid"
kill "$reopened"
for ((i=0; i<50; i++)); do
    kill -0 "$reopened" 2>/dev/null || break
    sleep 0.1
done
if kill -0 "$reopened" 2>/dev/null; then
    echo "Companion $reopened did not exit within 5 s of SIGTERM"
    exit 1
fi
killall -9 KabeWallpaperExtension || true
sleep 15
[[ -z "$(companion)" ]]
rm -f /Users/Shared/Kabe/desktop.json
