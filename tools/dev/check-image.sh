#!/usr/bin/env bash
# Assert that a Nura image can be booted by our U-Boot. Needs no root.
# Usage: check-image.sh <image>
set -uo pipefail

img=${1:?usage: check-image.sh <image>}
[ -f "$img" ] || {
    echo "FAIL: no image $img" >&2
    exit 1
}

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail=0

bad() {
    echo "FAIL: $*" >&2
    fail=1
}

# Sector size, partition count and where the first partition is.
read -r sector count start size < <(sfdisk -J "$img" 2>/dev/null | python3 -c '
import json, sys
t = json.load(sys.stdin)["partitiontable"]
p = t["partitions"]
print(t.get("sectorsize", 512), len(p), p[0]["start"], p[0]["size"])') || {
    echo "FAIL: no partition table" >&2
    exit 1
}

[ "$count" = 2 ] || bad "expected 2 partitions, found $count"
dd if="$img" of="$tmp/p1" bs="$sector" skip="$start" count="$size" status=none
[ "$(e2label "$tmp/p1" 2>/dev/null)" = pmOS_boot ] || bad "partition 1 is not an ext pmOS_boot"
mkdir "$tmp/boot"
debugfs -R "rdump / $tmp/boot" "$tmp/p1" >/dev/null 2>&1
boot=$tmp/boot
conf=$boot/extlinux/extlinux.conf
[ -f "$conf" ] || {
    bad "no extlinux/extlinux.conf"
    exit 1
}

entry() {
    awk -v k="$1" 'tolower($1) == k { $1 = ""; sub(/^ /, ""); print; exit }' "$conf"
}

for key in kernel initrd fdt; do
    file=$(entry $key)
    [ -n "$file" ] || file=$([ $key = kernel ] && entry linux)
    [ -n "$file" ] && [ -f "$boot/${file#/}" ] || bad "$key '$file' is missing"
    declare "file_$key=$boot/${file#/}"
done
[[ $(entry fdt) == *mt6768-motorola-lagos.dtb ]] || bad "the device tree is not lagos"
append=$(entry append)
[[ " $append" != *" root="* && " $append" != *" panic="* ]] || bad "append sets root= or panic="

# The initramfs starts plymouthd on "splash", whatever plymouth.enable says.
[[ " $append " != *" splash "* ]] ||
    bad "splash starts Plymouth: its crash on quit can keep the greeter away"
[[ " $append " == *" plymouth.enable=0 "* ]] ||
    bad "Plymouth is on: its crash on quit can keep the greeter away"
[[ " $append " == *" mem_sleep_default=s2idle "* ]] ||
    bad "suspend defaults to deep, which never wakes up"
"$(dirname "$0")/check-kernel-size.sh" "$file_kernel" || fail=1

# The touch driver is built in: its firmware must be in the initramfs.
python3 -I - "$file_initrd" <<'PY' || bad "the initramfs lacks the touch firmware"
import subprocess, sys
data = open(sys.argv[1], "rb").read()
tool = {b"\x1f\x8b": "gzip", b"\x28\xb5": "zstd"}.get(data[:2])
if tool:
    data = subprocess.run([tool, "-dc"], input=data, capture_output=True).stdout
names, i = set(), 0
while (i := data.find(b"070701", i)) >= 0:
    try:
        size, nlen = int(data[i + 54:i + 62], 16), int(data[i + 94:i + 102], 16)
    except ValueError:
        i += 6
        continue
    names.add(data[i + 110:i + 110 + nlen - 1].decode(errors="replace"))
    i += 6
sys.exit(not any(n.endswith("lib/firmware/csot_novatek_ts_fw.bin") for n in names))
PY

# Without our repository line the phone could never be updated.
read -r start size < <(sfdisk -J "$img" | python3 -c '
import json, sys
p = json.load(sys.stdin)["partitiontable"]["partitions"][1]
print(p["start"], p["size"])')
dd if="$img" of="$tmp/p2" bs="$sector" skip="$start" count="$size" conv=sparse status=none
debugfs -R "cat /etc/apk/repositories.d/motorola-lagos.list" "$tmp/p2" 2>/dev/null |
    grep -qx 'https://julieff.github.io/nura-lagos/edge' ||
    bad "the image does not use our package repository"

# Only systemd feeds the watchdog here: with another init the phone resets
# every 3 minutes.
debugfs -R "stat /usr/bin/init" "$tmp/p2" 2>/dev/null | grep -q 'Fast link dest: ".*systemd/systemd"' ||
    bad "init is not systemd"

# The speaker amplifier loads its file on first use, and PipeWire finds the
# audio routing by the card's driver name.
for file in /usr/lib/firmware/spk-fs1800.bin /usr/share/alsa/ucm2/Motorola/lagos/HiFi.conf \
    /usr/share/alsa/ucm2/conf.d/mt6768-sound/mt6768-sound.conf; do
    debugfs -R "stat $file" "$tmp/p2" 2>/dev/null | grep -q 'Inode:' || bad "the image has no $file"
done

# On the first start the root filesystem must grow to fill userdata: try it on
# our copy (last, because it changes that). See finish-image.sh.
truncate -s +256M "$tmp/p2"
resize2fs "$tmp/p2" >/dev/null 2>"$tmp/resize" ||
    bad "the root filesystem would not grow on the phone, run tools/finish-image.sh:" \
        "$(grep -m1 . <(grep -v '^resize2fs ' "$tmp/resize"))"
[ $fail = 0 ] && echo "PASS: image boots with: $append"
exit $fail
