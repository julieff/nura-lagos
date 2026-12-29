#!/usr/bin/env bash
# Check the microSD slot, with a card in it, on a phone running the RAM kernel
# (telnet shell). Reads only: the card's filesystem is mounted read-only.
# Usage: check-sd.sh
set -uo pipefail
cd "$(dirname "$0")/../.."
. tools/dev/phone-lib.sh
need_phone
disk=$(phone 'ls /sys/bus/platform/devices/11240000.mmc/mmc_host/*/*/block 2>/dev/null')
[ -n "$disk" ] || die "no card on the slot's controller (11240000.mmc)"
type=$(phone "cat /sys/block/$disk/device/type")
[ "$type" = SD ] || die "$disk is '$type', not an SD card"

# The same 16 MiB twice, from the card and not the cache.
read16() {
    phone "echo 3 > /proc/sys/vm/drop_caches; dd if=/dev/$disk bs=1M count=16 2>/dev/null | md5sum"
}

first_read=$(read16)
second_read=$(read16)
[ -n "$first_read" ] && [ "$first_read" = "$second_read" ] ||
    die "two reads of $disk differ: '$first_read' '$second_read'"

# Only since this card appeared: pulling one out logs errors, as it should.
errors=$(phone 'dmesg | awk "
    /mmc1: new .* card/ { n = 0; delete e; next }
    tolower(\$0) ~ /(mmc1|11240000|mtk-msdc).*(error|timeout|fail)/ { e[++n] = \$0 }
    END { for (i = 1; i <= n && i <= 3; i++) print e[i] }"')
[ -z "$errors" ] || die "errors from the slot: $errors"
part=$(phone "ls /dev/${disk}p1 2>/dev/null || echo /dev/$disk")
fs=$(phone "
    mkdir -p /tmp/sd && mount -o ro $part /tmp/sd && awk '\$2 == \"/tmp/sd\" { print \$3 }' /proc/mounts
    umount /tmp/sd 2>/dev/null")
[ -n "$fs" ] || die "cannot mount $part"
ios=$(phone '
    mount -t debugfs none /sys/kernel/debug 2>/dev/null
    grep -E "^(clock|timing spec)" /sys/kernel/debug/mmc1/ios' | tr -s ' \t' ' ' | tr '\n' ' ')
echo "PASS: $disk reads steadily, $fs mounts; $ios"
