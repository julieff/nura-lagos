#!/usr/bin/env bash
# Assert that the built kernel can do what a first boot on lagos needs.
set -euo pipefail
cd "$(dirname "$0")/../.."
. tools/dev/variant.sh
b=$build
img=$b/arch/arm64/boot/Image
dtb=$b/arch/arm64/boot/dts/mediatek/mt6768-motorola-lagos.dtb
[ -f $img ] && [ -f $img.gz ] && [ -f $b/.config ] && [ -f $dtb ] || { echo "no kernel build in $b" >&2; exit 1; }
fail=0
bad() { echo "FAIL: $*" >&2; fail=1; }
# A kernel that half-works must panic, so that it restarts and leaves a log.
for o in PANIC_ON_OOPS=y SOFTLOCKUP_DETECTOR=y BOOTPARAM_SOFTLOCKUP_PANIC=1 \
         DETECT_HUNG_TASK=y BOOTPARAM_HUNG_TASK_PANIC=1; do
    grep -qx "CONFIG_$o" $b/.config || bad "CONFIG_$o is not set"
done
# The controller takes dr_mode from the device tree in either of these modes.
grep -qxE 'CONFIG_USB_MUSB_(GADGET|DUAL_ROLE)=y' $b/.config || bad "the USB controller cannot act as a device"
. tools/dev/kernel-config-checks.sh
check_config $b/.config

fdt() { tools/in-docker.sh fdtget "$@" 2>/dev/null || true; }
want() { local exp=$1; shift; local got; got=$(fdt "$@"); [ "$got" = "$exp" ] || bad "$* is '$got', not '$exp'"; }
r=/reserved-memory/ramoops@4d010000
want ramoops $dtb $r compatible
want "0 4d010000 0 e0000" -t x $dtb $r reg
want 65536 $dtb $r record-size
want 262144 $dtb $r console-size
want 524288 $dtb $r pmsg-size
f=/chosen/framebuffer@781b0000
want simple-framebuffer $dtb $f compatible
want "0 781b0000 0 1050000" -t x $dtb $f reg
want 720 $dtb $f width
want 1640 $dtb $f height
want 2944 $dtb $f stride
want a8r8g8b8 $dtb $f format
want okay $dtb /soc/mmc@11230000 status
# The USB-C controller picks the role. Without it the port never becomes a
# device, and the shell over USB is gone.
want otg $dtb /soc/usb@11200000 dr_mode
for o in USB_MUSB_DUAL_ROLE=y TYPEC_TCPM=y TYPEC_FUSB302=y USB_ROLE_SWITCH=y; do
    grep -qx "CONFIG_$o" $b/.config || bad "CONFIG_$o is not set"
done
t=/soc/i2c@1100d000/typec@24
want "awinic,aw35615 fcs,fusb302" $dtb $t compatible
want dual $dtb $t/connector data-role
want dual $dtb $t/connector power-role
# Either MediaTek's modules own the connectivity chip or our driver does, never both.
if [ "${CONNSYS:-vendor}" = mainline ]; then
    want "mediatek,mt6768-btif mediatek,mtk-btif" $dtb /soc/serial@1100c000 compatible
    want mediatek,mt6768-connectivity $dtb /soc/serial@1100c000/mcu compatible
    want okay $dtb /soc/serial@1100c000 status
    grep -qx CONFIG_MTK_CONSYS=y $b/.config || bad "CONFIG_MTK_CONSYS is not set"
else
    want mediatek,btif $dtb /soc/serial@1100c000 compatible
fi
# What the port puts out: 5 V, 1.2 A, as stock.
v=/soc/i2c@11004000/charger@1a/regulators/otg-vbus
want 5000000 $dtb $v regulator-max-microvolt
want 1200000 $dtb $v regulator-max-microamp

# U-Boot unpacks the kernel into a 64 MiB buffer.
size=$(od -An -tu8 -j16 -N8 $img | tr -d ' ')
[ "$size" -le $((64 * 1024 * 1024)) ] || bad "kernel needs $size bytes, over 64 MiB"

[ $fail = 0 ] && echo "PASS: lagos kernel ($((size / 1024 / 1024)) MiB unpacked)"
exit $fail
