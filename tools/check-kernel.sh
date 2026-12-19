#!/usr/bin/env bash
# Assert that the built kernel can do what a first boot on lagos needs.
set -euo pipefail
cd "$(dirname "$0")/.."
b=work/build-linux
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
# No modules in the initramfs, so everything needed is built in.
for o in MMC_MTK USB_MUSB_MEDIATEK PHY_MTK_TPHY USB_CONFIGFS USB_CONFIGFS_NCM \
         DRM_SIMPLEDRM FRAMEBUFFER_CONSOLE PSTORE_RAM PSTORE_CONSOLE MEDIATEK_WATCHDOG \
         DEVTMPFS BLK_DEV_INITRD PACKET UNIX98_PTYS PINCTRL_MT6768 COMMON_CLK_MT6768 MTK_PMIC_WRAP REGULATOR_MT6358; do
    grep -qx "CONFIG_$o=y" $b/.config || bad "CONFIG_$o is not built in"
done
# A built-in gadget driver takes the only USB controller before /init can.
legacy=$(grep -E '^CONFIG_USB_(ETH|G_NCM|G_SERIAL|G_MULTI|G_ACM_MS|G_HID|G_PRINTER|G_DBGP|G_WEBCAM|ZERO|AUDIO|GADGETFS|MASS_STORAGE|MIDI_GADGET|CDC_COMPOSITE|G_NOKIA)=y' $b/.config || true)
[ -z "$legacy" ] || bad "built-in gadget driver: $legacy"
! grep -qx 'CONFIG_WATCHDOG_HANDLE_BOOT_ENABLED=y' $b/.config || bad "the kernel would keep a hung boot alive"
grep -qx 'CONFIG_CMDLINE=""' $b/.config || bad "the kernel has a built-in command line"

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
want peripheral $dtb /soc/usb@11200000 dr_mode

# U-Boot unpacks the kernel into a 64 MiB buffer.
size=$(od -An -tu8 -j16 -N8 $img | tr -d ' ')
[ "$size" -le $((64 * 1024 * 1024)) ] || bad "kernel needs $size bytes, over 64 MiB"

[ $fail = 0 ] && echo "PASS: lagos kernel ($((size / 1024 / 1024)) MiB unpacked)"
exit $fail
