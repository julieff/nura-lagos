#!/usr/bin/env bash
# Build MediaTek's connectivity "common" (WMT) driver out of tree against the
# lagos kernel build. Sources: work/connsys/src (see tools/dev/fetch-connsys.sh).
# Usage: [MOD=common|btif|selftest] build-connsys.sh [make arguments...]   (e.g. -k to keep going)
set -euo pipefail
cd "$(dirname "$0")/../.."
tools/in-docker.sh env MOD=${MOD:-common} bash -ec '
    export ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu-
    o=/src/work/build-linux
    make -s -C /src/work/linux O=$o modules_prepare
    make -C /src/work/linux O=$o M=$([ "$MOD" = selftest ] && echo /src/tools/connsys/btif-selftest || echo /src/work/connsys/src/$MOD) CONFIG_MTK_BTIF=m \
        KBUILD_EXTRA_SYMBOLS="/src/work/build-linux/vmlinux.symvers /src/work/connsys/src/btif/Module.symvers" KO_CODE_PATH=/src/work/connsys/src/common MTK_PLATFORM=mt6768 CONFIG_MTK_COMBO=y "$@" modules' - "$@"
