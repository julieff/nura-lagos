# Options a lagos kernel config must have. Sourced; the caller defines bad().
# check_config: config file
check_config() {
    local config=$1 option gadgets legacy
    # No modules in the initramfs, so everything needed is built in.
    for option in MMC_MTK USB_MUSB_MEDIATEK PHY_MTK_TPHY USB_CONFIGFS USB_CONFIGFS_NCM \
        DRM_SIMPLEDRM FRAMEBUFFER_CONSOLE PSTORE_RAM PSTORE_CONSOLE MEDIATEK_WATCHDOG \
        DEVTMPFS BLK_DEV_INITRD PACKET UNIX98_PTYS PINCTRL_MT6768 COMMON_CLK_MT6768 \
        MTK_PMIC_WRAP REGULATOR_MT6358; do
        grep -qx "CONFIG_$option=y" "$config" || bad "CONFIG_$option is not built in"
    done
    # A built-in gadget driver takes the only USB controller before /init can.
    gadgets='ETH|G_NCM|G_SERIAL|G_MULTI|G_ACM_MS|G_HID|G_PRINTER|G_DBGP|G_WEBCAM|ZERO|AUDIO'
    gadgets+='|GADGETFS|MASS_STORAGE|MIDI_GADGET|CDC_COMPOSITE|G_NOKIA'
    legacy=$(grep -E "^CONFIG_USB_($gadgets)=y" "$config" || true)
    [ -z "$legacy" ] || bad "built-in gadget driver: $legacy"
    ! grep -qx 'CONFIG_WATCHDOG_HANDLE_BOOT_ENABLED=y' "$config" ||
        bad "the kernel would keep a hung boot alive"
    grep -qx 'CONFIG_CMDLINE=""' "$config" || bad "the kernel has a built-in command line"
    # Idle CPUs power down through PSCI; s2idle saves power only through these.
    grep -qx 'CONFIG_ARM_PSCI_CPUIDLE=y' "$config" || bad "CPU idle states are off"
    # Wi-Fi and Bluetooth, built in (test images) or as modules (the package).
    for option in CFG80211 MAC80211 MTK_CONSYS BT_MTKCONSYS MT6768_WMAC; do
        grep -qE "^CONFIG_$option=[ym]$" "$config" || bad "CONFIG_$option is not set"
    done
    # The modem's driver. The module does not touch the modem before a program asks.
    for option in WWAN=y MTK_CCCI=m; do
        grep -qx "CONFIG_$option" "$config" || bad "CONFIG_$option is not set"
    done
}
