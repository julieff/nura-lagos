#!/usr/bin/env bash
# Assert that the lagos U-Boot build is the one we are willing to boot.
set -euo pipefail
cd "$(dirname "$0")/.."
b=work/build-lagos
[ -f $b/u-boot.bin ] && [ -f $b/.config ] && [ -f $b/u-boot.dtb ] ||
    { echo "no build in $b" >&2; exit 1; }
fail=0
bad() { echo "FAIL: $*" >&2; fail=1; }
on()  { grep -qx "CONFIG_$1=y" $b/.config || bad "CONFIG_$1 is not enabled"; }
off() { ! grep -qx "CONFIG_$1=y" $b/.config || bad "CONFIG_$1 must be off"; }

# Nothing may let U-Boot write the eMMC on its own or on a USB command.
off FASTBOOT_CMD_OEM_FORMAT
off FASTBOOT_MMC_BOOT_SUPPORT
off FASTBOOT_FLASH
on  ENV_IS_NOWHERE
off ENV_IS_IN_MMC
on  LINUX_KERNEL_IMAGE_HEADER
on  VIDEO_SIMPLE
on  VIDEO_DT_SIMPLEFB
off VIDEO_LCD_NOVATEK_NT36672A
grep -qx 'CONFIG_DEFAULT_DEVICE_TREE="mt6768-motorola-lagos"' $b/.config || bad "wrong device tree"

fdt() { tools/in-docker.sh fdtget "$@" 2>/dev/null || true; }
node=/chosen/framebuffer@781b0000
[ "$(fdt $b/u-boot.dtb $node compatible)" = simple-framebuffer ] || bad "no framebuffer node"
[ "$(fdt -t x $b/u-boot.dtb $node reg)" = "0 781b0000 0 1050000" ] || bad "framebuffer reg"
[ "$(fdt $b/u-boot.dtb $node width)" = 720 ] || bad "framebuffer width"
[ "$(fdt $b/u-boot.dtb $node height)" = 1640 ] || bad "framebuffer height"
[ "$(fdt $b/u-boot.dtb $node stride)" = 2944 ] || bad "framebuffer stride"
[ "$(fdt $b/u-boot.dtb $node format)" = a8r8g8b8 ] || bad "framebuffer format"

env=$(strings $b/u-boot.bin | grep -E '^[A-Za-z_0-9]+=' || true)
grep -qx 'bootcmd_normal=run do_fastboot' <<< "$env" || bad "default boot must wait in fastboot"
grep -qx 'bootmenu_0=Fastboot mode=run do_fastboot' <<< "$env" || bad "menu timeout must land in fastboot"
! grep -q saveenv <<< "$env" || bad "environment calls saveenv"
! grep -qE 'ums 0 mmc 0' <<< "$env" || bad "environment exposes the eMMC over USB"
[ "$(head -c 60 $b/u-boot.bin | tail -c 4)" = ARMd ] || bad "no arm64 Image header"

[ $fail = 0 ] && echo "PASS: lagos U-Boot"
exit $fail
