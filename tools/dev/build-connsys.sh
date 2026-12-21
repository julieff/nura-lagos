#!/usr/bin/env bash
# Build MediaTek's connectivity "common" (WMT) driver out of tree against the
# lagos kernel build, for the RAM test loop. Sources: linux-lagos/vendor/mediatek/connectivity.
# Usage: [MOD=common|btif|selftest] build-connsys.sh [make arguments...]   (e.g. -k to keep going)
set -euo pipefail
cd "$(dirname "$0")/../.."
tools/in-docker.sh env MOD=${MOD:-common} bash -ec '
    export ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu-
    o=/src/work/build-linux
    make -s -C /src/linux-lagos O=$o modules_prepare
    syms=/src/work/build-linux/vmlinux.symvers
    bs=/src/linux-lagos/vendor/mediatek/connectivity/btif/Module.symvers
    [ "$MOD" = btif ] || syms="$syms $bs"   # btif is built first and has no such file yet
    ko=KO_CODE_PATH=/src/linux-lagos/vendor/mediatek/connectivity/common   # wlan-* find their own path
    case "$MOD" in wlan*|bt-*) ko=; syms="$syms /src/linux-lagos/vendor/mediatek/connectivity/common/Module.symvers"
        [ "$MOD" = wlan-core-gen4m ] && syms="$syms /src/linux-lagos/vendor/mediatek/connectivity/wlan-adaptor/build/connac1x/Module.symvers";; esac
    make -C /src/linux-lagos O=$o M=$(case $MOD in selftest) echo /src/tools/connsys/btif-selftest;; spm-probe) echo /src/tools/connsys/spm-probe;; *) false;; esac || echo /src/linux-lagos/vendor/mediatek/connectivity/$MOD) CONFIG_MTK_BTIF=m \
        KBUILD_EXTRA_SYMBOLS="$syms" $ko MTK_PLATFORM=mt6768 CONFIG_MTK_COMBO=y "$@" modules' - "$@"
