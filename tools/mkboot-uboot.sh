#!/usr/bin/env bash
# Wrap U-Boot as the "kernel" of an Android boot image, which LK will load.
set -euo pipefail
cd "$(dirname "$0")/.."
tools/check-uboot.sh
gzip -n9c work/build-lagos/u-boot.bin > work/u-boot.bin.gz
tools/in-docker.sh mkbootimg --header_version 4 --kernel work/u-boot.bin.gz -o work/uboot-boot.img
