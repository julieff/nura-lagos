#!/usr/bin/env bash
# Assert that the built kernel can do what a first boot on lagos needs.
set -euo pipefail
cd "$(dirname "$0")/../.."
. tools/dev/variant.sh
out=$build
img=$out/arch/arm64/boot/Image
dtb=$out/arch/arm64/boot/dts/mediatek/mt6768-motorola-lagos.dtb
[ -f $img ] && [ -f $img.gz ] && [ -f $out/.config ] && [ -f $dtb ] || {
    echo "no kernel build in $out" >&2
    exit 1
}

fail=0

bad() {
    echo "FAIL: $*" >&2
    fail=1
}

# A kernel that half-works must panic, so that it restarts and leaves a log.
for option in PANIC_ON_OOPS=y SOFTLOCKUP_DETECTOR=y BOOTPARAM_SOFTLOCKUP_PANIC=1 \
    DETECT_HUNG_TASK=y BOOTPARAM_HUNG_TASK_PANIC=1; do
    grep -qx "CONFIG_$option" $out/.config || bad "CONFIG_$option is not set"
done

# The controller takes dr_mode from the device tree in either of these modes.
grep -qxE 'CONFIG_USB_MUSB_(GADGET|DUAL_ROLE)=y' $out/.config ||
    bad "the USB controller cannot act as a device"
. tools/dev/kernel-config-checks.sh
check_config $out/.config

fdt() { tools/in-docker.sh fdtget "$@" 2>/dev/null || true; }

want() {
    local exp=$1
    shift
    local got
    got=$(fdt "$@")
    [ "$got" = "$exp" ] || bad "$* is '$got', not '$exp'"
}

ramoops=/reserved-memory/ramoops@4d010000
want ramoops $dtb $ramoops compatible
want "0 4d010000 0 e0000" -t x $dtb $ramoops reg
want 65536 $dtb $ramoops record-size
want 262144 $dtb $ramoops console-size
want 524288 $dtb $ramoops pmsg-size
framebuffer=/chosen/framebuffer@781b0000
want simple-framebuffer $dtb $framebuffer compatible
want "0 781b0000 0 1050000" -t x $dtb $framebuffer reg
want 720 $dtb $framebuffer width
want 1640 $dtb $framebuffer height
want 2944 $dtb $framebuffer stride
want a8r8g8b8 $dtb $framebuffer format
want okay $dtb /soc/mmc@11230000 status

# The USB-C controller picks the role. Without it the port never becomes a
# device, and the shell over USB is gone.
want otg $dtb /soc/usb@11200000 dr_mode
for option in USB_MUSB_DUAL_ROLE=y TYPEC_TCPM=y TYPEC_FUSB302=y USB_ROLE_SWITCH=y; do
    grep -qx "CONFIG_$option" $out/.config || bad "CONFIG_$option is not set"
done
typec=/soc/i2c@1100d000/typec@24
want "awinic,aw35615 fcs,fusb302" $dtb $typec compatible
want dual $dtb $typec/connector data-role
want dual $dtb $typec/connector power-role

# The modem switches these itself. With a node here Linux could, too, and would
# switch them off 30 s after a boot.
regulators=$(fdt -l $dtb /soc/pwrap@1000d000/pmic/regulators)
[ -n "$regulators" ] || bad "no regulators in the device tree"
for supply in vsim1 vsim2 vrf12 vrf18 vfe28; do
    grep -qx "ldo_$supply" <<<"$regulators" && bad "Linux could switch off the modem's $supply"
done

# The Wi-Fi/Bluetooth chip.
want "mediatek,mt6768-btif mediatek,mtk-btif" $dtb /soc/serial@1100c000 compatible
want mediatek,mt6768-connectivity $dtb /soc/serial@1100c000/mcu compatible
want okay $dtb /soc/serial@1100c000 status
grep -qx CONFIG_MTK_CONSYS=y $out/.config || bad "CONFIG_MTK_CONSYS is not set"

# The modem: described, but not powered before its driver asks. The platform bus
# would switch on a domain that the driver's own node names.
modem=/soc/modem@10209000
want mediatek,mt6768-ccci $dtb $modem compatible
want okay $dtb $modem status
[ -z "$(fdt $dtb $modem power-domains)" ] || bad "$modem has a power domain of its own"
[ -n "$(fdt $dtb $modem/modem-core power-domains)" ] || bad "$modem/modem-core has no power domain"
# The engine for mobile data: two register blocks, an interrupt that is active
# high unlike the modem's others, its clock and two resets.
[[ "$(fdt $dtb $modem reg-names)" == *" data-ao data"* ]] || bad "$modem has no registers for data"
[[ "$(fdt -t x $dtb $modem reg)" == *" 0 10014000 0 1000 0 1021b000 0 1000" ]] ||
    bad "$modem has other registers for data"
[[ "$(fdt $dtb $modem interrupts)" == *" 0 180 4" ]] || bad "$modem has no interrupt for data"
[[ "$(fdt $dtb $modem clock-names)" == *" data" ]] || bad "$modem has no clock for data"
want "ccif data-ao data" $dtb $modem reset-names
# The pins the modem drives itself, and where it measures its temperature:
# detect, clock, reset and data of each SIM.
pins() { fdt $dtb $modem "$1" | awk '{ for (i = 2; i <= NF; i += 3) printf "%s ", $i }'; }
[ "$(pins fdd-band-gpios)" = "37 38 40 12 " ] || bad "$modem has other band pins"
[ "$(pins sim1-gpios)" = "47 172 173 174 " ] || bad "$modem has other pins for SIM 1"
[ "$(pins sim2-gpios)" = "46 157 156 155 " ] || bad "$modem has other pins for SIM 2"
[[ "$(fdt $dtb $modem io-channels)" == *" 2" ]] || bad "$modem has another ADC channel"
if [ "$CONNSYS" = mainline ]; then
    for option in WWAN=y MTK_CCCI=m; do
        grep -qx "CONFIG_$option" $out/.config || bad "CONFIG_$option is not set"
    done
fi

# What the port puts out: 5 V, 1.2 A, as stock.
vbus=/soc/i2c@11004000/charger@1a/regulators/otg-vbus
want 5000000 $dtb $vbus regulator-max-microvolt
want 1200000 $dtb $vbus regulator-max-microamp

# U-Boot unpacks the kernel into a 64 MiB buffer.
size=$(od -An -tu8 -j16 -N8 $img | tr -d ' ')
[ "$size" -le $((64 * 1024 * 1024)) ] || bad "kernel needs $size bytes, over 64 MiB"

[ $fail = 0 ] && echo "PASS: lagos kernel ($((size / 1024 / 1024)) MiB unpacked)"
exit $fail
