#!/usr/bin/env bash
# Assert that work/uboot-boot.img is a header-v4 image holding the checked U-Boot.
set -euo pipefail
cd "$(dirname "$0")/../.."
img=work/uboot-boot.img
bin=work/build-lagos/u-boot.bin
[ -f $img ] || {
    echo "no image $img" >&2
    exit 1
}

[ "$(stat -c %s $img)" -le $((64 * 1024 * 1024)) ] || {
    echo "FAIL: larger than boot_a and boot_b" >&2
    exit 1
}

rm -rf work/unpacked
info=$(tools/in-docker.sh unpack_bootimg --boot_img $img --out work/unpacked)
grep -q 'boot image header version: 4' <<<"$info" || {
    echo "FAIL: not header v4" >&2
    exit 1
}

[ "$(head -c 2 work/unpacked/kernel | od -An -tx1 | tr -d ' ')" = 1f8b ] || {
    echo "FAIL: kernel not gzip" >&2
    exit 1
}

gzip -dc work/unpacked/kernel | cmp - $bin || {
    echo "FAIL: kernel is not $bin" >&2
    exit 1
}

echo "PASS: $img"
