#!/usr/bin/env bash
# Assert that the lagos U-Boot build is the one we are willing to boot.
set -euo pipefail
cd "$(dirname "$0")/../.."
out=work/build-lagos
[ -f $out/u-boot.bin ] && [ -f $out/.config ] && [ -f $out/u-boot.dtb ] || {
    echo "no build in $out" >&2
    exit 1
}
fail=0

bad() {
    echo "FAIL: $*" >&2
    fail=1
}

on() {
    grep -qx "CONFIG_$1=y" $out/.config || bad "CONFIG_$1 is not enabled"
}

off() {
    ! grep -qx "CONFIG_$1=y" $out/.config || bad "CONFIG_$1 must be off"
}

# U-Boot writes the eMMC only on "fastboot flash" or "fastboot erase", and only
# boot_a or boot_b (itself) and userdata (Nura): never the GPT, preloader, lk or seccfg.
on FASTBOOT_FLASH
on FASTBOOT_FLASH_MMC
grep -qx 'CONFIG_FASTBOOT_MMC_PARTITIONS="boot_a boot_b userdata"' $out/.config ||
    bad "fastboot must flash boot_a, boot_b and userdata, nothing else"
grep -q 'fb_mmc_allowed((const char \*)info.name' work/u-boot/drivers/fastboot/fb_mmc.c ||
    bad "fastboot does not check the partition an alias resolves to"
off FASTBOOT_CMD_OEM_FORMAT
off FASTBOOT_MMC_BOOT_SUPPORT
off FASTBOOT_MMC_USER_SUPPORT
off FASTBOOT_UUU_SUPPORT

# Flashing builds the eMMC write path in, and `fastboot oem run:` runs any
# command: so no command that writes a block device may be built at all.
for option in CMD_MMC MMC_HW_PARTITIONING SUPPORT_EMMC_BOOT SUPPORT_EMMC_RPMB CMD_MMC_RPMB \
    CMD_BKOPS_ENABLE CMD_GPT CMD_MBR CMD_BCB CMD_AB_SELECT CMD_AVB CMD_DFU CMD_WRITE \
    FAT_WRITE EXT4_WRITE CMD_USB_MASS_STORAGE EFI_LOADER CMD_NVEDIT_EFI; do
    off $option
done

# A button press must not drop to a prompt that has no keyboard.
off CMD_FASTBOOT_ABORT_KEYED
on HUSH_PARSER
on ENV_IS_NOWHERE
off ENV_IS_IN_MMC
on LINUX_KERNEL_IMAGE_HEADER
on VIDEO_SIMPLE
on VIDEO_DT_SIMPLEFB
off VIDEO_LCD_NOVATEK_NT36672A
grep -qx 'CONFIG_DEFAULT_DEVICE_TREE="mt6768-motorola-lagos"' $out/.config ||
    bad "wrong device tree"

fdt() { tools/in-docker.sh fdtget "$@" 2>/dev/null || true; }
node=/chosen/framebuffer@781b0000
[ "$(fdt $out/u-boot.dtb $node compatible)" = simple-framebuffer ] || bad "no framebuffer node"
[ "$(fdt -t x $out/u-boot.dtb $node reg)" = "0 781b0000 0 1050000" ] || bad "framebuffer reg"
[ "$(fdt $out/u-boot.dtb $node width)" = 720 ] || bad "framebuffer width"
[ "$(fdt $out/u-boot.dtb $node height)" = 1640 ] || bad "framebuffer height"
[ "$(fdt $out/u-boot.dtb $node stride)" = 2944 ] || bad "framebuffer stride"
[ "$(fdt $out/u-boot.dtb $node format)" = a8r8g8b8 ] || bad "framebuffer format"

env=$(strings $out/u-boot.bin | grep -E '^[A-Za-z_0-9]+=' || true)

# Boot Nura unless volume up (the "Home Button") is held; whatever happens, end in fastboot.
boot='sleep 3; button "Home Button" || run boot_nura; while true; do run do_fastboot; done'
grep -q "^bootcmd=.*$boot\$" <<<"$env" || bad "bootcmd must try Nura, then stay in fastboot"
! grep -q '^button_cmd_' <<<"$env" || bad "a held button is taken over before bootcmd"
grep -qx 'bootdelay=-2' <<<"$env" || bad "a held key must not skip bootcmd"
grep -qx 'bootmenu_0=Fastboot mode=run do_fastboot' <<<"$env" ||
    bad "menu timeout must land in fastboot"
! grep -q saveenv <<<"$env" || bad "environment calls saveenv"
! grep -qE '(^|[ =;])ums ' <<<"$env" || bad "environment exposes storage over USB"
[ "$(head -c 60 $out/u-boot.bin | tail -c 4)" = ARMd ] || bad "no arm64 Image header"

# The stride U-Boot passes to Linux must be the padded one it draws with.
grep -q 'stride = uc_priv->line_length;' work/u-boot/arch/arm/mach-mediatek/mt6768/init.c ||
    bad "Linux would be given an unpadded framebuffer stride"

# Nura lives in an image inside userdata: blkmap makes its partitions visible.
on BLKMAP
on CMD_BLKMAP
on CMD_SYSBOOT

# Load addresses above the fastboot buffer (0x50000000 + 0x10000000).
for setting in scriptaddr=0x62000000 fdt_addr_r=0x64000000 ramdisk_addr_r=0x66000000 \
    kernel_comp_addr_r=0x6c000000 kernel_comp_size=0x4000000; do
    grep -qx "$setting" <<<"$env" || bad "environment lacks $setting"
done

# blkmap reads the start block as decimal, but part start prints hex.
on CMD_SETEXPR_FMT
grep -q '^boot_nura=.*setexpr ud_dec fmt %d ${ud_start} && .*linear mmc 0 ${ud_dec} ' <<<"$env" ||
    bad "blkmap would be given a hex start block"
grep -q '^boot_nura=.*blkmap map nura .*sysboot blkmap 0:1 ' <<<"$env" ||
    bad "no way to boot Nura from userdata"

# A comment right after a value line is glued onto the value.
! grep -q ' # ' <<<"$env" || bad "a comment ended up inside a variable"
[ $fail = 0 ] && echo "PASS: lagos U-Boot"
exit $fail
