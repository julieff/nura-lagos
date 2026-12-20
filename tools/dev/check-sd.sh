#!/usr/bin/env bash
# Check the microSD slot, with a card in it, on a phone running the RAM kernel
# (telnet shell). Reads only: the card's filesystem is mounted read-only.
# Usage: check-sd.sh
set -uo pipefail
cd "$(dirname "$0")/../.."
p() { tools/dev/phone-sh.py "$1"; }
die() { echo "FAIL: $*" >&2; exit 1; }
p true >/dev/null 2>&1 || die "no shell on the phone: run tools/dev/boot-linux.sh"
d=$(p 'ls /sys/bus/platform/devices/11240000.mmc/mmc_host/*/*/block 2>/dev/null')
[ -n "$d" ] || die "no card on the slot's controller (11240000.mmc)"
type=$(p "cat /sys/block/$d/device/type")
[ "$type" = SD ] || die "$d is '$type', not an SD card"
# The same 16 MiB twice, from the card and not the cache.
read16() { p "echo 3 > /proc/sys/vm/drop_caches; dd if=/dev/$d bs=1M count=16 2>/dev/null | md5sum"; }
a=$(read16); b=$(read16)
[ -n "$a" ] && [ "$a" = "$b" ] || die "two reads of $d differ: '$a' '$b'"
# Only since this card appeared: pulling one out logs errors, as it should.
err=$(p 'dmesg | awk "/mmc1: new .* card/ { n = 0; delete e; next } tolower(\$0) ~ /(mmc1|11240000|mtk-msdc).*(error|timeout|fail)/ { e[++n] = \$0 } END { for (i = 1; i <= n && i <= 3; i++) print e[i] }"')
[ -z "$err" ] || die "errors from the slot: $err"
part=$(p "ls /dev/${d}p1 2>/dev/null || echo /dev/$d")
fs=$(p "mkdir -p /tmp/sd && mount -o ro $part /tmp/sd && awk '\$2 == \"/tmp/sd\" { print \$3 }' /proc/mounts; umount /tmp/sd 2>/dev/null")
[ -n "$fs" ] || die "cannot mount $part"
ios=$(p 'mount -t debugfs none /sys/kernel/debug 2>/dev/null; grep -E "^(clock|timing spec)" /sys/kernel/debug/mmc1/ios' | tr -s ' \t' ' ' | tr '\n' ' ')
echo "PASS: $d reads steadily, $fs mounts; $ios"
