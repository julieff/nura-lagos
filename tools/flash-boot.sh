#!/usr/bin/env bash
# Write boot_b in download mode without touching the phone: start the writer,
# then make the running system (our U-Boot or Android) restart.
# Usage: flash-boot.sh <image>
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
img=$(realpath "$1")
B=$repo/tanuki-lagos-v1.1.0/bin
opts=(--da "$B/lagos.bin" --pl "$B/preloader_lagos.bin")
work=$repo/work/flash; rm -rf "$work"; mkdir -p "$work"; cd "$work"
tool() { timeout "$1" script -q -e -c "$(printf '%q ' "$B/antumbra" -v --disable-exploits carbonara "${@:2}")" /dev/null; }

tool 500 download "${opts[@]}" boot_b "$img" > download.log 2>&1 &
writer=$!
sleep 3
if timeout 5 adb get-state >/dev/null 2>&1; then
    timeout 20 adb reboot
elif [ -n "$(timeout 5 fastboot devices)" ]; then
    # The phone drops off USB while answering, so this "fails" when it works.
    timeout 20 fastboot oem run:"reset" >/dev/null 2>&1 || true
else
    echo "Phone not found: hold all three buttons for 10 s, then plug in USB." >&2
fi
wait $writer || { echo "write failed, see $work/download.log" >&2; exit 1; }
grep -q "Download complete" download.log || { echo "write not confirmed, see $work/download.log" >&2; exit 1; }
tool 60 reboot "${opts[@]}" normal > reboot.log 2>&1 || echo "reboot failed: hold all three buttons, then power on" >&2
echo "boot_b written from $img"
