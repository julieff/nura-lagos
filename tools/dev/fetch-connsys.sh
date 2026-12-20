#!/usr/bin/env bash
# Fetch MediaTek's connectivity driver sources (GPL, published by Motorola) into
# work/connsys/src and apply our patches on a "lagos" branch.
# The kernel-side glue headers come from the Android 14 kernel of the same vendor.
set -euo pipefail
cd "$(dirname "$0")/../.."
B=andriod-15-release-vvob35
G=https://github.com/MotorolaMobilityLLC
mkdir -p work/connsys/src
for r in common wlan-adaptor bt-mt66xx wlan-core-gen4m; do
    d=work/connsys/src/$r
    [ -d $d ] || git clone -q --depth 1 -b $B $G/vendor-mediatek-kernel_modules-connectivity-$r $d
done
if [ -d patches/connsys/common ] && ! git -C work/connsys/src/common rev-parse -q --verify lagos >/dev/null; then
    git -C work/connsys/src/common checkout -q -b lagos
    git -C work/connsys/src/common -c user.name=julieff -c user.email=julieff@users.noreply.github.com \
        am -q "$PWD"/patches/connsys/common/*.patch
fi
mkdir -p work/connsys/src/glue
R=android-14-release-u1tl34.115-13
k() { gh api "repos/MotorolaMobilityLLC/kernel-mtk/contents/$1?ref=$R" -q .content | base64 -d > "work/connsys/src/glue/$(basename "$1")"; }
for f in include/mt-plat/mtk_wcn_cmb_stub.h connectivity/common/connectivity_build_in_adapter.h \
         connectivity/common/connectivity_build_in_adapter.c connectivity/common/wmt_build_in_adapter.h \
         connectivity/common/wmt_build_in_adapter.c; do k drivers/misc/mediatek/$f; done
for f in mtk_btif_exp.h mtk_btif.h; do k drivers/misc/mediatek/btif/common/inc/$f; done
cp -r patches/connsys/glue/. work/connsys/src/glue/
