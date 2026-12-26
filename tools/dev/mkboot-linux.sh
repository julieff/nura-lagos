#!/usr/bin/env bash
# Pack kernel, initramfs and device tree into work/linux-boot.img for `fastboot boot`.
set -euo pipefail
cd "$(dirname "$0")/../.."
. tools/dev/variant.sh
tools/dev/check-kernel.sh
tools/dev/build-initramfs.sh
tools/dev/check-initramfs.sh
# CMDLINE overrides it for experiments, e.g. without clk_ignore_unused.
cmdline="${CMDLINE:-clk_ignore_unused console=tty0}"
[ "${CONNSYS:-vendor}" != mainline ] || cmdline+=" cfg80211.ieee80211_regdom=SK"
# A root= would point the kernel at one of the phone's own partitions.
[[ " $cmdline" != *" root="* ]] || { echo "command line must not set root=" >&2; exit 1; }
b=$build/arch/arm64/boot
tools/in-docker.sh mkbootimg --header_version 2 --pagesize 2048 --base 0x40078000 \
    --kernel_offset 0x8000 --ramdisk_offset 0x07c08000 --tags_offset 0x0bc08000 \
    --dtb_offset 0x0bc08000 --cmdline "$cmdline" \
    --kernel $b/Image.gz --ramdisk $initramfs \
    --dtb $b/dts/mediatek/mt6768-motorola-lagos.dtb -o "${OUT:-$bootimg}"
