#!/usr/bin/env bash
# Write the boot partition of one slot in download mode. You switch the phone off
# and plug it in when the script says so.
# Usage: flash-boot.sh <image> [a|b]
# The slot is the one the phone runs from. A phone that is still on, in Android
# with USB debugging or in the bootloader's fastboot, is asked for it; otherwise
# you must give it.
set -euo pipefail
. "$(dirname "$0")/download-mode.sh"
[ $# = 1 ] || [ $# = 2 ] || {
    echo "usage: flash-boot.sh <image> [a|b]" >&2
    exit 2
}

img=$(realpath -e "$1")
slot=${2:-}
case $slot in
    '' | a | b) ;;
    *)
        echo "the slot is a or b, not '$slot'" >&2
        exit 2
        ;;
esac

running=$(phone_slot)
if [ -n "$running" ] && [ -n "$slot" ] && [ "$running" != "$slot" ]; then
    echo "the phone runs from slot $running, not $slot: nothing written" >&2
    exit 1
fi
slot=${slot:-$running}
[ -n "$slot" ] || {
    echo "cannot ask the phone for its slot: add a or b (see docs/install.md)" >&2
    exit 2
}

echo "This writes $img to boot_$slot." \
    "You need a copy of the old boot_$slot to go back to Android." >&2
download_mode_off download.log download "${DA_OPTS[@]}" "boot_$slot" "$img" &&
    grep -q "Download complete" "$DL_WORK/download.log" || {
        echo "write failed, see $DL_WORK/download.log" >&2
        exit 1
    }
restart_phone
echo "boot_$slot written from $img"
