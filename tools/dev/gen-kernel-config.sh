#!/usr/bin/env bash
# Write the packaged kernel's config: mt6768_defconfig + lagos.config + pmos.config.
# Usage: gen-kernel-config.sh <output file inside the repository>
set -euo pipefail
cd "$(dirname "$0")/../.."
tools/in-docker.sh bash -ec '
    export ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu-
    o=/src/work/build-config
    rm -rf $o && mkdir -p $o
    cd work/linux
    scripts/kconfig/merge_config.sh -m -O $o arch/arm64/configs/mt6768_defconfig \
        ../../linux/lagos.config ../../linux/pmos.config >/dev/null
    make -s O=$o olddefconfig
    cp $o/.config "/src/$1"' - "$1"
