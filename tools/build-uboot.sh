#!/usr/bin/env bash
# Build U-Boot for lagos into work/build-lagos.
set -euo pipefail
cd "$(dirname "$0")/.."
tools/in-docker.sh sh -ec '
    m="make -C work/u-boot O=../build-lagos CROSS_COMPILE=aarch64-linux-gnu-"
    $m lagos_defconfig
    $m -j$(nproc)'
