#!/usr/bin/env bash
# Pack initramfs/init and a static busybox into an initramfs for the RAM test image.
set -euo pipefail
cd "$(dirname "$0")/../.."
. tools/dev/variant.sh
busybox=work/busybox/usr/bin/busybox
[ -f $busybox ] || {
    echo "no $busybox: run tools/fetch-sources.sh" >&2
    exit 1
}

rm -rf $root
mkdir -p $root/{bin,dev,proc,sys,tmp}
install -m 755 $busybox $root/bin/busybox
install -m 755 initramfs/init $root/init

# Firmware pulled from this phone (work/firmware, never committed).
if [ -d work/firmware ]; then
    mkdir -p $root/lib/firmware
    cp work/firmware/* $root/lib/firmware/
fi

# The chip's firmware and the test programs; the kernel boots the chip by itself.
mkdir -p $root/lib/firmware/mediatek/mt6768
cp aports/firmware-motorola-lagos/{soc1_0_*_hdr,WIFI_RAM_CODE_soc1_0_1a_1}.bin \
    $root/lib/firmware/mediatek/mt6768/

# The radio rules, from this computer's wireless-regdb.
cp /usr/lib/firmware/regulatory.db /usr/lib/firmware/regulatory.db.p7s $root/lib/firmware/
cp work/connsys/test-bin/* $root/bin/ # tools/dev/build-connsys-helpers.sh

# iw, to drive the Wi-Fi test (tools/dev/build-iw.sh).
if [ -f work/iw-build/iw.aarch64 ]; then
    install -m755 work/iw-build/iw.aarch64 $root/bin/iw
fi

# wpa_supplicant and wpa_cli (tools/dev/build-wpa.sh).
for program in wpa_supplicant wpa_cli; do
    if [ -f work/wpa-build/$program ]; then
        install -m755 work/wpa-build/$program $root/bin/$program
    fi
done
(cd $root && find . | LC_ALL=C sort | busybox cpio -o -H newc -R 0:0 2>/dev/null) |
    gzip -9n >$initramfs
