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
cli="$app/Contents/MacOS/Kabe"
boot=$(sysctl -n kern.bootsessionuuid)
echo "Guest boot $boot"

login() {
    local actual
    actual=$("$cli" login "$1")
    echo "login $1 -> $actual"
    [[ "$actual" == "$2" ]]
}

companion() {
    ps -ax -o pid=,comm= | awk -v cli="$cli" '$2 == cli { print $1 }'
}

if [[ -f first-boot ]]; then
    [[ "$boot" != "$(cat first-boot)" ]]
    pid=$(companion)
    [[ "$pid" =~ ^[0-9]+$ ]] || { echo "Expected one Kabe companion at login, found: $pid"; exit 1; }
    ps -p "$pid" -o pid,lstart,command
    cp /Users/Shared/Kabe/desktop.json login.json
    [[ $(plutil -extract videoID raw -o - login.json) == "$(plutil -extract video.id raw -o - wake.request)" ]]
    login status on
    login off off
    login status off
    echo "Verified companion at login"
    exit 0
fi
echo "$boot" > first-boot
/usr/bin/log stream --style compact --level info --predicate 'subsystem == "com.zillydev.kabe.wallpaper" OR process == "KabeWallpaperExtension" OR eventMessage CONTAINS[c] "com.zillydev.kabe.wallpaper"' > extension.log &
logger_pid=$!
trap 'echo $? > exit-code; kill "$logger_pid"' EXIT
bash "$share/install" "$share/Kabe.zip"
sleep 2
pluginkit -m -v -p com.apple.wallpaper | grep -F com.zillydev.kabe.wallpaper
login status off
login on on
login on on
login status on
login off off
login off off
login status off
login on on
login status on
pmset -g batt | tee power.log
pmset -g cap >> power.log

cp guest-cover "$HOME/guest-cover"
chmod +x "$HOME/guest-cover"
for step in poster coral indigo play pause resume battery off low cover manual expose restart cover2 uncover lock sleep wake; do
    case "$step" in
        cover|cover2) "$HOME/guest-cover" & cover_pid=$! ;;
        expose|uncover) kill "$cover_pid"; wait "$cover_pid" || true ;;
        sleep) pmset displaysleepnow ;;
    esac
    case "$step" in
        coral|indigo) "$cli" probe "$step" ;;
        poster|play) "$cli" play "$share/loop.mp4" ;;
        battery|off|low) "$cli" power "$step" ;;
        pause|manual|lock) "$cli" pause ;;
        resume|restart) "$cli" resume ;;
        *) cat /Users/Shared/Kabe/control.json ;;
    esac | tee request.tmp
    mv request.tmp "$step.request"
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
        if [[ -f /Users/Shared/Kabe/status.json ]] && "$cli" status --json > status.tmp 2>/dev/null; then
            pid=$(plutil -extract pid raw -o - status.tmp)
            if ps -p "$pid" -o comm= | grep -q '/KabeWallpaperExtension$'; then
                mv status.tmp status.json
            fi
        fi
        sleep 0.25
    done
    [[ ! -f finish ]] || break
    cat status.json
    ps -p "$pid" -o pid,comm
done

# Exclude window restoration and stale observations as evidence of launch at login.
pid=$(companion)
[[ "$pid" =~ ^[0-9]+$ ]]
kill "$pid"
for ((i=0; i<50; i++)); do
    [[ -z "$(companion)" ]] && break
    sleep 0.1
done
[[ -z "$(companion)" ]]
rm /Users/Shared/Kabe/desktop.json
