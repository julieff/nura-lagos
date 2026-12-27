# Options a lagos kernel config must have. Sourced; the caller defines bad().
check_config() { # config file
    local c=$1 o legacy
# No modules in the initramfs, so everything needed is built in.
for o in MMC_MTK USB_MUSB_MEDIATEK PHY_MTK_TPHY USB_CONFIGFS USB_CONFIGFS_NCM \
         DRM_SIMPLEDRM FRAMEBUFFER_CONSOLE PSTORE_RAM PSTORE_CONSOLE MEDIATEK_WATCHDOG \
         DEVTMPFS BLK_DEV_INITRD PACKET UNIX98_PTYS PINCTRL_MT6768 COMMON_CLK_MT6768 MTK_PMIC_WRAP REGULATOR_MT6358; do
    grep -qx "CONFIG_$o=y" "$c" || bad "CONFIG_$o is not built in"
done
# A built-in gadget driver takes the only USB controller before /init can.
legacy=$(grep -E '^CONFIG_USB_(ETH|G_NCM|G_SERIAL|G_MULTI|G_ACM_MS|G_HID|G_PRINTER|G_DBGP|G_WEBCAM|ZERO|AUDIO|GADGETFS|MASS_STORAGE|MIDI_GADGET|CDC_COMPOSITE|G_NOKIA)=y' "$c" || true)
[ -z "$legacy" ] || bad "built-in gadget driver: $legacy"
! grep -qx 'CONFIG_WATCHDOG_HANDLE_BOOT_ENABLED=y' "$c" || bad "the kernel would keep a hung boot alive"
grep -qx 'CONFIG_CMDLINE=""' "$c" || bad "the kernel has a built-in command line"
# Idle CPUs power down through PSCI; s2idle saves power only through these.
grep -qx 'CONFIG_ARM_PSCI_CPUIDLE=y' "$c" || bad "CPU idle states are off"
# Wi-Fi and Bluetooth, built in (test images) or as modules (the package).
for o in CFG80211 MAC80211 MTK_CONSYS BT_MTKCONSYS MT6768_WMAC; do
    grep -qE "^CONFIG_$o=[ym]$" "$c" || bad "CONFIG_$o is not set"
done
}
