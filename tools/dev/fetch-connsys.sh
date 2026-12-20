#!/usr/bin/env bash
# Fetch the connectivity driver sources that are not in linux-lagos yet (Wi-Fi and
# Bluetooth; GPL, published by Motorola) into work/connsys/src, to be ported.
# The WMT common driver, the BTIF driver and the glue are already in
# linux-lagos/vendor/mediatek/connectivity.
set -euo pipefail
cd "$(dirname "$0")/../.."
B=andriod-15-release-vvob35
G=https://github.com/MotorolaMobilityLLC
mkdir -p work/connsys/src
for r in wlan-adaptor bt-mt66xx wlan-core-gen4m; do
    d=work/connsys/src/$r
    [ -d $d ] || git clone -q --depth 1 -b $B $G/vendor-mediatek-kernel_modules-connectivity-$r $d
done
