#!/usr/bin/env bash
# Pack the installed Nura's own initramfs and command line with our test kernel
# into work/nura-boot-connsys.img for `fastboot boot`:
# Nura then runs from the phone's storage, and nothing is installed.
# With --fetch, first copy Nura's boot partition from the phone, which must run
# a test image (boot-linux.sh); the phone's storage is only read.
set -euo pipefail
cd "$(dirname "$0")/../.."
export CONNSYS=nura
. tools/dev/variant.sh
part=work/nura-boot-partition.img
if [ "${1:-}" = --fetch ]; then
    # The first partition of the GPT inside userdata: read its limits, then it.
    tools/dev/phone-sh.py '
        u=$(grep -l "^PARTNAME=userdata$" /sys/class/block/mmcblk0p*/uevent)
        u=/dev/$(basename $(dirname $u))
        [ "$(dd if=$u bs=512 skip=1 count=1 2>/dev/null | head -c 8)" = "EFI PART" ] || {
            echo "no partition table in userdata"
            exit 1
        }
        # number OFFSET: a field of the first partition table entry
        number() {
            dd if=$u bs=1 skip=$((1024 + $1)) count=4 2>/dev/null | hexdump -e "1/4 \"%u\""
        }
        first=$(number 32) last=$(number 40)
        (dd if=$u bs=512 skip=$first count=$((last - first + 1)) 2>/dev/null |
            gzip -1 | nc -l -p 9001) >/dev/null 2>&1 </dev/null &'
    sleep 1
    nc -d 172.16.42.1 9001 </dev/null | gunzip >$part.new
    mv $part.new $part
fi
[ -s $part ] || {
    echo "no $part: use --fetch" >&2
    exit 1
}

[ "$(/usr/sbin/blkid -p -o value -s LABEL $part)" = pmOS_boot ] || {
    echo "$part is not Nura's boot partition" >&2
    exit 1
}

tmp=$(mktemp -d work/mkboot-nura.XXXXXX)
trap 'rm -rf "$tmp"' EXIT

get() {
    /usr/sbin/debugfs -R "dump $1 $tmp/$2" $part 2>/dev/null
    [ -s "$tmp/$2" ] || {
        echo "no $1 in $part" >&2
        exit 1
    }
}

get /initramfs initramfs
get /extlinux/extlinux.conf extlinux.conf
cmdline=$(sed -n 's/^[[:space:]]*append //p' "$tmp/extlinux.conf")
[[ $cmdline == *pmos_root_uuid=* ]] || {
    echo "no pmos_root_uuid in Nura's command line" >&2
    exit 1
}

tools/dev/check-kernel.sh
kernel_dir=$build/arch/arm64/boot
tools/in-docker.sh mkbootimg --header_version 2 --pagesize 2048 --base 0x40078000 \
    --kernel_offset 0x8000 --ramdisk_offset 0x07c08000 --tags_offset 0x0bc08000 \
    --dtb_offset 0x0bc08000 --cmdline "$cmdline" \
    --kernel $kernel_dir/Image.gz --ramdisk "$tmp/initramfs" \
    --dtb $kernel_dir/dts/mediatek/mt6768-motorola-lagos.dtb -o $bootimg
echo "$bootimg: $(stat -c %s $bootimg) bytes"
