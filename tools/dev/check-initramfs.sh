#!/usr/bin/env bash
# Assert that the initramfs can start on the phone and leaves the eMMC alone.
set -euo pipefail
cd "$(dirname "$0")/../.."
. tools/dev/variant.sh
img=$initramfs
[ -f $img ] || { echo "no $img" >&2; exit 1; }
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
fail=0
bad() { echo "FAIL: $*" >&2; fail=1; }
gzip -dc $img | (cd "$t" && busybox cpio -id 2>/dev/null)
[ "$(stat -c %a "$t/init" 2>/dev/null)" = 755 ] || bad "/init is missing or not mode 0755"
file -b "$t/bin/busybox" 2>/dev/null | grep -q 'ARM aarch64.*statically linked' \
    || bad "/bin/busybox is not a static aarch64 binary"
# The host's busybox has the same ash parser as the one on the phone.
busybox sh -n "$t/init" 2>/dev/null || bad "/init has a syntax error"
! grep -vE '^[[:space:]]*#' "$t/init" 2>/dev/null | grep -q mmcblk || bad "/init names the eMMC"
# A phone nobody can reach must reset itself: stop feeding the watchdog after a
# while, unless the computer has left its mark.
fn=$(sed -n '/^deadman() {/,/^}/p' "$t/init")
deadman() { # stay-file
    busybox sh -c 'log() { :; }; sleep() { :; }; killall() { echo "killall $*"; }; reboot() { echo "reboot $*"; }
'"$fn"'
deadman "$1"' sh "$1" 2>/dev/null || true
}
[ "$(deadman "$t/absent")" = $'killall -9 watchdog\nreboot -f' ] || bad "no reset without host contact"
touch "$t/present"
[ -n "$fn" ] && [ -z "$(deadman "$t/present")" ] || bad "resets although the host made contact"
grep -q '^deadman /tmp/stay &' "$t/init" || bad "/init does not start the dead-man timer"
if [ "${CONNSYS:-vendor}" = mainline ]; then
    [ -z "$(find "$t" -name '*.ko')" ] || bad "MediaTek's modules are in the image"
    [ ! -e "$t/bin/wmtlaunch" ] || bad "a chip start-up helper is in the image"
    for f in soc1_0_patch_mcu_1a_1_hdr soc1_0_ram_bt_1a_1_hdr soc1_0_ram_mcu_1a_1_hdr soc1_0_ram_wifi_1a_1_hdr WIFI_RAM_CODE_soc1_0_1a_1; do
        [ -s "$t/lib/firmware/mediatek/mt6768/$f.bin" ] || bad "no firmware $f"
    done
    for f in lagos-btaddr bt-scan-test bt-loop-test; do
        file -b "$t/bin/$f" 2>/dev/null | grep -q 'ARM aarch64.*statically linked' || bad "/bin/$f is missing or not a static aarch64 binary"
    done
fi
[ $fail = 0 ] && echo "PASS: initramfs"
exit $fail
