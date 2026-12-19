#!/usr/bin/env bash
# Assert that a Nura image can be booted by our U-Boot. Needs no root.
# Usage: check-image.sh <image>
set -uo pipefail
img=${1:?usage: check-image.sh <image>}
[ -f "$img" ] || { echo "FAIL: no image $img" >&2; exit 1; }
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
fail=0
bad() { echo "FAIL: $*" >&2; fail=1; }

# Sector size, partition count and where the first partition is.
read -r sector count start size < <(sfdisk -J "$img" 2>/dev/null | python3 -c '
import json, sys
t = json.load(sys.stdin)["partitiontable"]
p = t["partitions"]
print(t.get("sectorsize", 512), len(p), p[0]["start"], p[0]["size"])') || { echo "FAIL: no partition table" >&2; exit 1; }
[ "$count" = 2 ] || bad "expected 2 partitions, found $count"
dd if="$img" of="$t/p1" bs="$sector" skip="$start" count="$size" status=none
[ "$(e2label "$t/p1" 2>/dev/null)" = pmOS_boot ] || bad "partition 1 is not an ext pmOS_boot"
mkdir "$t/boot"
debugfs -R "rdump / $t/boot" "$t/p1" >/dev/null 2>&1
b=$t/boot
conf=$b/extlinux/extlinux.conf
[ -f "$conf" ] || { bad "no extlinux/extlinux.conf"; exit 1; }

entry() { awk -v k="$1" 'tolower($1) == k { $1 = ""; sub(/^ /, ""); print; exit }' "$conf"; }
for k in kernel initrd fdt; do
    f=$(entry $k)
    [ -n "$f" ] || f=$([ $k = kernel ] && entry linux)
    [ -n "$f" ] && [ -f "$b/${f#/}" ] || bad "$k '$f' is missing"
    declare "file_$k=$b/${f#/}"
done
[[ $(entry fdt) == *mt6768-motorola-lagos.dtb ]] || bad "the device tree is not lagos"
append=$(entry append)
[[ " $append" != *" root="* && " $append" != *" panic="* ]] || bad "append sets root= or panic="
if [ "$(head -c 2 "$file_kernel" 2>/dev/null | od -An -tx1 | tr -d ' ')" = 1f8b ]; then
    need=$(gzip -dc "$file_kernel" | head -c 24 | od -An -tu8 -j16 -N8 | tr -d ' ')
    [ "${need:-0}" -gt 0 ] && [ "$need" -le $((64 * 1024 * 1024)) ] ||
        bad "kernel needs ${need:-?} bytes, over U-Boot's 64 MiB"
else
    bad "the kernel is not gzip"
fi
# Without our repository line the phone could never be updated.
read -r start size < <(sfdisk -J "$img" | python3 -c '
import json, sys
p = json.load(sys.stdin)["partitiontable"]["partitions"][1]
print(p["start"], p["size"])')
dd if="$img" of="$t/p2" bs="$sector" skip="$start" count="$size" conv=sparse status=none
debugfs -R "cat /etc/apk/repositories.d/motorola-lagos.list" "$t/p2" 2>/dev/null |
    grep -qx 'https://julieff.github.io/nura-lagos/edge' || bad "the image does not use our package repository"
# Only systemd feeds the watchdog here: with another init the phone resets
# every 3 minutes.
debugfs -R "stat /usr/bin/init" "$t/p2" 2>/dev/null | grep -q 'Fast link dest: ".*systemd/systemd"' ||
    bad "init is not systemd"
[ $fail = 0 ] && echo "PASS: image boots with: $append"
exit $fail
