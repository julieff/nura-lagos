# Shared by flash-boot.sh and read-part.sh; source it, do not run it.
# MediaTek download mode through the preloader, without touching the phone:
# start antumbra, then make the running system (our U-Boot or Android) restart.

repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
ANTUMBRA=${ANTUMBRA:-$repo/tanuki-lagos-v1.1.0/bin/antumbra}
DA_OPTS=(--da "$repo/tanuki-lagos-v1.1.0/bin/lagos.bin" --pl "$repo/tanuki-lagos-v1.1.0/bin/preloader_lagos.bin")
DL_TIMEOUT=${DL_TIMEOUT:-500}
DL_WORK=${DL_WORK:-$repo/work/flash}

tool() { # timeout, antumbra arguments...
    timeout "$1" script -q -e -c "$(printf '%q ' "$ANTUMBRA" -v --disable-exploits carbonara "${@:2}")" /dev/null
}

# download_mode <log name> <antumbra arguments...>: run one transfer.
download_mode() {
    local log=$1 pid; shift
    rm -rf "$DL_WORK"; mkdir -p "$DL_WORK"
    (cd "$DL_WORK" && tool "$DL_TIMEOUT" "$@" > "$log" 2>&1) &
    pid=$!
    sleep 1
    if timeout 5 adb get-state >/dev/null 2>&1; then
        timeout 20 adb reboot
    elif [ -n "$(timeout 5 fastboot devices 2>/dev/null)" ]; then
        # The phone drops off USB while answering, so this "fails" when it works.
        timeout 20 fastboot oem run:"reset" >/dev/null 2>&1 || true
    else
        echo "Phone not found: hold all three buttons for 10 s, then plug in USB." >&2
    fi
    wait $pid
}

restart_phone() {
    (cd "$DL_WORK" && tool 60 reboot "${DA_OPTS[@]}" normal > reboot.log 2>&1) ||
        echo "reboot failed: hold all three buttons, then power on" >&2
}
