#!/usr/bin/env bash
# Build the lagos kernel and device tree into work/build-linux.
set -euo pipefail
cd "$(dirname "$0")/../.."
tools/in-docker.sh bash -ec '
    export ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu-
    o=/src/work/build-linux
    mkdir -p $o
    cd work/linux
    scripts/kconfig/merge_config.sh -m -O $o arch/arm64/configs/mt6768_defconfig ../../linux/lagos.config > $o/merge.log
    make O=$o olddefconfig
    make O=$o -j$(nproc) Image.gz mediatek/mt6768-motorola-lagos.dtb'
