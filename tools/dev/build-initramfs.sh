#!/usr/bin/env bash
# Pack initramfs/init and a static busybox into work/initramfs.cpio.gz.
set -euo pipefail
cd "$(dirname "$0")/../.."
. tools/dev/variant.sh
bb=work/busybox/usr/bin/busybox
[ -f $bb ] || { echo "no $bb: run tools/fetch-sources.sh" >&2; exit 1; }
rm -rf $root
mkdir -p $root/{bin,dev,proc,sys,tmp}
install -m 755 $bb $root/bin/busybox
install -m 755 initramfs/init $root/init
# Firmware pulled from this phone (work/firmware, never committed).
if [ -d work/firmware ]; then mkdir -p $root/lib/firmware; cp work/firmware/* $root/lib/firmware/; fi
if [ "${CONNSYS:-vendor}" = mainline ]; then
    # Our driver boots the chip by itself: firmware and test programs only.
    mkdir -p $root/lib/firmware/mediatek/mt6768
    cp aports/firmware-motorola-lagos/{soc1_0_*_hdr,WIFI_RAM_CODE_soc1_0_1a_1}.bin $root/lib/firmware/mediatek/mt6768/
    # The radio rules, from this computer's wireless-regdb.
    cp /usr/lib/firmware/regulatory.db /usr/lib/firmware/regulatory.db.p7s $root/lib/firmware/
    cp work/connsys/test-bin/* $root/bin/	# tools/dev/build-connsys-helpers.sh
else
# Connectivity firmware unpacked from this phone's vendor image (work/connsys/ven, never committed).
if [ -d work/connsys/ven/vendor/firmware ]; then mkdir -p $root/lib/firmware; cp work/connsys/ven/vendor/firmware/* $root/lib/firmware/; fi
# Out-of-tree modules built for this kernel (work/connsys/modules, never committed).
if [ -d work/connsys/modules ]; then mkdir -p $root/lib/modules; cp work/connsys/modules/*.ko $root/lib/modules/; fi
# Helper programs for the connectivity bring-up (tools/connsys, built into work/connsys/bin).
if [ -d work/connsys/bin ]; then cp work/connsys/bin/* $root/bin/; fi
fi
# iw, to drive the Wi-Fi test (tools/dev/build-iw.sh).
if [ -f work/iw-build/iw.aarch64 ]; then install -m755 work/iw-build/iw.aarch64 $root/bin/iw; fi
# wpa_supplicant and wpa_cli (tools/dev/build-wpa.sh).
for f in wpa_supplicant wpa_cli; do
    if [ -f work/wpa-build/$f ]; then install -m755 work/wpa-build/$f $root/bin/$f; fi
done
(cd $root && find . | LC_ALL=C sort | busybox cpio -o -H newc -R 0:0 2>/dev/null) | gzip -9n > $initramfs
