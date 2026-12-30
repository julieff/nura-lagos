#!/usr/bin/env bash
# Build the lagos kernel and device tree into work/build-connsys, or with
# CONNSYS=nura into work/build-nura (see variant.sh).
set -euo pipefail
cd "$(dirname "$0")/../.."
. tools/dev/variant.sh
extra=
case "$CONNSYS" in
    mainline) extra="../linux/connsys-mainline.config ../linux/modem.config" ;;
    nura)
        extra="../linux/pmos.config ../linux/connsys-mainline.config ../linux/connsys-nura.config"
        mkdir -p work/connsys/extra-firmware/mediatek/mt6768
        cp aports/firmware-motorola-lagos/{soc1_0_*_hdr,WIFI_RAM_CODE_soc1_0_1a_1}.bin \
            work/connsys/extra-firmware/mediatek/mt6768/
        cp /usr/lib/firmware/regulatory.db{,.p7s} work/connsys/extra-firmware/
        ;;
esac
tools/in-docker.sh env o=/src/$build extra="$extra" variant="$CONNSYS" bash -ec '
    export ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu-
    mkdir -p $o
    cd linux-lagos
    scripts/kconfig/merge_config.sh -m -O $o \
        arch/arm64/configs/mt6768_defconfig ../linux/lagos.config $extra > $o/merge.log
    make O=$o olddefconfig
    t=
    if [ $variant = nura ]; then
        # All built in but Wi-Fi, which nura-wifi.sh loads: nothing is to be
        # sent before the power limits have been read back.
        make O=$o mod2yesconfig
        scripts/config --file $o/.config -m MT6768_WMAC
        make O=$o olddefconfig
        grep -qx CONFIG_MT76_CORE=m $o/.config
        t=modules
    fi
    make O=$o -j$(nproc) Image.gz $t mediatek/mt6768-motorola-lagos.dtb'
