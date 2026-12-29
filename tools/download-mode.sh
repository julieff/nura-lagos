# Shared by flash-boot.sh and read-part.sh; source it, do not run it.
# MediaTek download mode through the preloader. Start antumbra, then either
# - plug in a switched-off phone (download_mode_off): works on every phone tried, or
# - make the running system restart (download_mode): needs no hands, but some
#   phones go straight back to Android without showing download mode.

repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
ANTUMBRA=${ANTUMBRA:-$repo/tanuki-lagos-v1.1.0/bin/antumbra}
DA_OPTS=(--da "$repo/tanuki-lagos-v1.1.0/bin/lagos.bin"
    --pl "$repo/tanuki-lagos-v1.1.0/bin/preloader_lagos.bin")
DL_TIMEOUT=${DL_TIMEOUT:-500}
DL_WORK=${DL_WORK:-$repo/work/flash}

# Replaces the (sub)shell it runs in, so that its process id is that of timeout.
# Without /dev/null, script stops when it reads a terminal from the background.
# tool: timeout, antumbra arguments...
tool() {
    local command
    command=$(printf '%q ' "$ANTUMBRA" -v --disable-exploits carbonara "${@:2}")
    exec timeout "$1" script -q -e -c "$command" /dev/null </dev/null
}

# Is this the bootloader's fastboot (kaeru), not U-Boot's?
in_kaeru() {
    timeout 5 fastboot getvar kaeru-version 2>&1 | grep -q '^kaeru-version: *[0-9]'
}

# Print the slot the phone runs from, a or b; nothing if it cannot be asked.
# U-Boot's fastboot is not asked: it always answers a.
phone_slot() {
    local s=
    if timeout 5 adb get-state >/dev/null 2>&1; then
        s=$(timeout 5 adb shell -n getprop ro.boot.slot_suffix | tr -d '\r_') || true
    elif in_kaeru; then
        s=$(timeout 5 fastboot getvar current-slot 2>&1 | sed -n 's/^current-slot: *//p') || true
    fi
    case $s in a | b) echo "$s" ;; esac
}

# End antumbra itself first: `script` passes a signal on only seconds later.
stop_tool() {
    pkill -P "$(pgrep -P $pid)" 2>/dev/null || true
    kill $pid 2>/dev/null || true
    wait $pid 2>/dev/null || true
    echo "stopped" >&2
    exit 130
}

# start_tool <log name> <antumbra arguments...>: wait for the phone in the
# background, as process $pid. Ctrl+C ends it: it must not write later on.
start_tool() {
    local log=$1
    shift
    rm -rf "$DL_WORK"
    mkdir -p "$DL_WORK"
    (cd "$DL_WORK" && tool "$DL_TIMEOUT" "$@" >"$log" 2>&1) &
    pid=$!
    trap stop_tool INT TERM HUP
}

# Is a phone that is switched on connected? (Motorola, Google and netchip ids:
# Android and the bootloader, and Nura; U-Boot answers fastboot.)
phone_on_usb() {
    cat "${USB_DEVICES:-/sys/bus/usb/devices}"/*/idVendor 2>/dev/null | grep -qxE '22b8|18d1|0525' ||
        [ -n "$(timeout 5 fastboot devices 2>/dev/null)" ]
}

# download_mode_off <log name> <antumbra arguments...>: run one transfer with a
# phone that the user switches off and then plugs in.
download_mode_off() {
    local hint=
    cat >&2 <<'TEXT'
1. Switch the phone fully off. If it hangs, hold all three buttons for 10 seconds.
2. Unplug the USB cable.
TEXT
    while phone_on_usb; do sleep 1; done
    start_tool "$@"
    echo "3. Phone off and unplugged? Then plug the cable in now, with no buttons held." >&2
    while kill -0 $pid 2>/dev/null; do
        if [ -z "$hint" ] && ! grep -q "Download\|Upload" "$DL_WORK/$1" && phone_on_usb; then
            echo "The phone is on, not in download mode. Still waiting:" \
                "unplug it, switch it off, plug it in again." >&2
            hint=1
        fi
        sleep 1
    done
    wait $pid
}

# download_mode <log name> <antumbra arguments...>: run one transfer.
download_mode() {
    start_tool "$@"
    sleep 1
    if timeout 5 adb get-state >/dev/null 2>&1; then
        timeout 20 adb reboot
    elif in_kaeru; then
        timeout 20 fastboot reboot >/dev/null 2>&1 || true
    elif [ -n "$(timeout 5 fastboot devices 2>/dev/null)" ]; then
        # The phone drops off USB while answering, so this "fails" when it works.
        timeout 20 fastboot oem run:"reset" >/dev/null 2>&1 || true
    else
        echo "Phone not found: hold all three buttons for 10 s, then plug in USB." >&2
    fi
    wait $pid
}

restart_phone() {
    (cd "$DL_WORK" && tool 60 reboot "${DA_OPTS[@]}" normal >reboot.log 2>&1) ||
        echo "reboot failed: hold all three buttons, then power on" >&2
}
