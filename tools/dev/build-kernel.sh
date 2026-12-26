#!/usr/bin/env bash
# Build the lagos kernel and device tree into work/build-linux, or with
# CONNSYS=mainline into work/build-connsys (see variant.sh).
set -euo pipefail
cd "$(dirname "$0")/../.."
. tools/dev/variant.sh
extra=
[ "${CONNSYS:-vendor}" = vendor ] || extra=../linux/connsys-mainline.config
tools/in-docker.sh env o=/src/$build extra=$extra bash -ec '
    export ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu-
    mkdir -p $o
    cd linux-lagos
    scripts/kconfig/merge_config.sh -m -O $o arch/arm64/configs/mt6768_defconfig ../linux/lagos.config $extra > $o/merge.log
    make O=$o olddefconfig
    make O=$o -j$(nproc) Image.gz mediatek/mt6768-motorola-lagos.dtb'
