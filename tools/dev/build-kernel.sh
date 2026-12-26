#!/usr/bin/env bash
# Build the lagos kernel and device tree into work/build-linux, or with
# CONNSYS=mainline or nura into work/build-connsys or -nura (see variant.sh).
set -euo pipefail
cd "$(dirname "$0")/../.."
. tools/dev/variant.sh
extra=
case "${CONNSYS:-vendor}" in
mainline) extra=../linux/connsys-mainline.config ;;
nura)
    extra="../linux/pmos.config ../linux/connsys-mainline.config ../linux/connsys-nura.config"
    mkdir -p work/connsys/extra-firmware/mediatek/mt6768
    cp aports/firmware-motorola-lagos/{soc1_0_*_hdr,WIFI_RAM_CODE_soc1_0_1a_1}.bin work/connsys/extra-firmware/mediatek/mt6768/ ;;
esac
tools/in-docker.sh env o=/src/$build extra="$extra" variant="${CONNSYS:-vendor}" bash -ec '
    export ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu-
    mkdir -p $o
    cd linux-lagos
    scripts/kconfig/merge_config.sh -m -O $o arch/arm64/configs/mt6768_defconfig ../linux/lagos.config $extra > $o/merge.log
    make O=$o olddefconfig
    [ $variant != nura ] || make O=$o mod2yesconfig
    make O=$o -j$(nproc) Image.gz mediatek/mt6768-motorola-lagos.dtb'
