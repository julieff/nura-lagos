#!/usr/bin/env bash
# Assert that the initramfs can start on the phone and leaves the eMMC alone.
set -euo pipefail
cd "$(dirname "$0")/../.."
. tools/dev/variant.sh
img=$initramfs
[ -f $img ] || {
    echo "no $img" >&2
    exit 1
}

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail=0

bad() {
    echo "FAIL: $*" >&2
    fail=1
}

gzip -dc $img | (cd "$tmp" && busybox cpio -id 2>/dev/null)
[ "$(stat -c %a "$tmp/init" 2>/dev/null)" = 755 ] || bad "/init is missing or not mode 0755"
file -b "$tmp/bin/busybox" 2>/dev/null | grep -q 'ARM aarch64.*statically linked' ||
    bad "/bin/busybox is not a static aarch64 binary"

# The host's busybox has the same ash parser as the one on the phone.
busybox sh -n "$tmp/init" 2>/dev/null || bad "/init has a syntax error"
! grep -vE '^[[:space:]]*#' "$tmp/init" 2>/dev/null | grep -q mmcblk || bad "/init names the eMMC"

# A phone nobody can reach must reset itself: stop feeding the watchdog after a
# while, unless the computer has left its mark.
deadman_code=$(sed -n '/^deadman() {/,/^}/p' "$tmp/init")

# deadman STAY_FILE: what that function does, with stand-ins that only print
deadman() {
    busybox sh -c '
log() { :; }
sleep() { :; }
killall() { echo "killall $*"; }
reboot() { echo "reboot $*"; }
'"$deadman_code"'
deadman "$1"' sh "$1" 2>/dev/null || true
}

[ "$(deadman "$tmp/absent")" = $'killall -9 watchdog\nreboot -f' ] ||
    bad "no reset without host contact"
touch "$tmp/present"
[ -n "$deadman_code" ] && [ -z "$(deadman "$tmp/present")" ] ||
    bad "resets although the host made contact"
grep -q '^deadman /tmp/stay &' "$tmp/init" || bad "/init does not start the dead-man timer"
for file in soc1_0_patch_mcu_1a_1_hdr soc1_0_ram_bt_1a_1_hdr soc1_0_ram_mcu_1a_1_hdr \
    soc1_0_ram_wifi_1a_1_hdr WIFI_RAM_CODE_soc1_0_1a_1; do
    [ -s "$tmp/lib/firmware/mediatek/mt6768/$file.bin" ] || bad "no firmware $file"
done
for file in lagos-btaddr bt-scan-test bt-loop-test; do
    file -b "$tmp/bin/$file" 2>/dev/null | grep -q 'ARM aarch64.*statically linked' ||
        bad "/bin/$file is missing or not a static aarch64 binary"
done
[ $fail = 0 ] && echo "PASS: initramfs"
exit $fail
