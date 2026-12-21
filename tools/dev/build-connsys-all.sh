#!/usr/bin/env bash
# Build every connectivity module for the RAM test kernel and install the
# stripped files into work/connsys/modules (the initramfs picks them up).
# Run after the kernel build, from the same linux-lagos commit.
set -euo pipefail
cd "$(dirname "$0")/../.."
V=linux-lagos/vendor/mediatek/connectivity
M=work/connsys/modules
mkdir -p $M
for m in btif common selftest wlan-adaptor/build/connac1x; do MOD=$m tools/dev/build-connsys.sh > work/bc-x.log 2>&1 || { tail -20 work/bc-x.log; exit 1; }; done
MOD=wlan-core-gen4m tools/dev/build-connsys.sh -j"$(nproc)" MODULE_NAME=wlan_drv_gen4m_6768 SEGMENT=SP > work/bc-x.log 2>&1 || { tail -20 work/bc-x.log; exit 1; }
MOD=bt-mt66xx/wmt tools/dev/build-connsys.sh -j"$(nproc)" BT_PLATFORM=connac1x > work/bc-x.log 2>&1 || { tail -20 work/bc-x.log; exit 1; }
cp $V/btif/btif_drv.ko $V/common/wmt_drv.ko tools/connsys/btif-selftest/btif_selftest.ko \
   $V/wlan-adaptor/build/connac1x/wmt_chrdev_wifi.ko $V/wlan-core-gen4m/wlan_drv_gen4m_6768.ko $V/bt-mt66xx/wmt/bt_drv_connac1x.ko $M/
tools/in-docker.sh aarch64-linux-gnu-strip --strip-debug $M/wmt_chrdev_wifi.ko $M/wlan_drv_gen4m_6768.ko $M/bt_drv_connac1x.ko
tools/dev/build-connsys-helpers.sh >/dev/null
ls -l $M
