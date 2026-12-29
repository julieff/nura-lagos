# Recovery (lagos)

This page was written on a phone that runs from slot `b`. **If yours runs from slot `a`, read `boot_a` for `boot_b`, and give `a` instead of `b` to `flash-boot.sh`.** [install.md](install.md#between-the-stages-find-the-slot-save-the-boot-partition) shows how to find out.

## If the phone does not start or does nothing
This works whatever `boot_b` contains, because it uses the preloader, which we never write.

1. Unplug the phone.
2. Hold **all three buttons for 10 seconds**, then release. This switches it off, even when U-Boot is hung or the screen is black. If it starts again, repeat.
3. Run the restore command below.
4. Plug the USB cable in with no buttons held. The command picks the phone up by itself.
5. When it says `Download complete!`, hold all three buttons for 10 seconds, release, and power on.

Restore Android (writes your own `boot_b` backup, a few seconds):

    B=tanuki-lagos-v1.1.0/bin
    $B/antumbra -v --disable-exploits carbonara download --da $B/lagos.bin --pl $B/preloader_lagos.bin boot_b backup/boot_b.img

Verified on this phone: Android booted and `boot_b` matched the backup's SHA-256.

## Once on the computer
Allow access to the phone in download mode:

    echo 'SUBSYSTEM=="usb", ATTR{idVendor}=="0e8d", MODE="0660", GROUP="plugdev"' | sudo tee /etc/udev/rules.d/52-mediatek.rules && sudo udevadm control --reload

The tools come from the unlock package in `tanuki-lagos-v1.1.0/`, which is **not in git**. Keep a copy of it and of `backup/`. These are the files that worked (SHA-256):

    1c519c4e7e0e6ad152444cadfce87dbc0de8fe649564215abcb74aabacb8ddc2  bin/antumbra
    e564554d2188d8b4b74cbb6e8ad6d5602ab51915f7b0d819ae28b9f846144a93  bin/lagos.bin
    ef4918b7a97aa9656612c91a3a546025db380116bcee021f614091fef2f626aa  bin/preloader_lagos.bin

## Do not
- Run `tanuki.sh` on a phone that is already unlocked: it erases the preloader. Unlocking a new phone is in [install.md](install.md).
- Change the slot with `fastboot set_active`: the other slot's firmware may be stale (on the first test phone, slot `a` is). If it was ever done, set the old slot again.
- Use `lamulg.bin` with a preloader present: it is rejected (status 7024).

## What is installed now
`boot_b` holds our U-Boot (built as in the [README](../README.md)), so Android does not start. Three seconds after power-on it maps `userdata` and boots the Nura image in it. **Hold volume up** during those seconds for fastboot; with nothing bootable it ends up there by itself. In fastboot it shows text and waits over USB:

- `fastboot oem run:"<command>"` runs a U-Boot command, `fastboot oem console` prints the output.
- `fastboot oem run:"reset"` restarts it.
- `fastboot flash userdata <image>` writes Nura (raw or sparse; images larger than the 256 MiB buffer are sent in sparse pieces). `fastboot reboot` restarts it.
- Only `fastboot flash` and `fastboot erase` write the eMMC, and only `boot_a`, `boot_b` and `userdata`; no U-Boot command does. This is not a security boundary: `fastboot stage` plus `go` or `booti` runs any code. (The U-Boot in `work/known-good/` predates this and cannot flash.)
- Do not use `fastboot reboot bootloader` from U-Boot (expected to fail); for LK fastboot use the key combo.

To write the boot partition (the script tells you when to switch the phone off and when to plug it in):

    tools/flash-boot.sh work/uboot-boot.img b   # install U-Boot
    tools/flash-boot.sh backup/boot_b.img b     # back to Android

Both directions were run on this phone: Android booted and matched the backup, then U-Boot came up in fastboot.

## Installing Nura
    tools/nura-build.sh                                       # asks for sudo; work/nura/motorola-lagos.img
    tools/dev/check-image.sh work/nura/motorola-lagos.img     # optional: will U-Boot boot it?

With the phone in U-Boot's fastboot (hold volume up at power-on):

    fastboot flash userdata work/nura/motorola-lagos.img      # ERASES userdata
    fastboot reboot

After it boots, `tools/dev/check-nura.sh` checks the system over USB.

The build must use a user interface (`UI=phosh`, the default, or `UI=console`): with `ui = none` the system runs OpenRC, nothing feeds the watchdog, and the phone resets every 3 minutes. If that happens, hold volume up at the next restart to stay in fastboot.

Going back to Android takes `boot_b` (`tools/flash-boot.sh backup/boot_b.img b`) **and then a factory reset**, because `userdata` no longer holds Android's data.

## Battery and charging
- Battery level, voltage, current and temperature: `/sys/class/power_supply/mt6358-battery/`. Positive current is charging.
- The charger (SGM41512SD) is set to 4.40 V, 480 mA charge current and 500 mA input, all below stock's limits.
- There is no charger-type detection, so a wall charger also gives 500 mA in and charges slowly. Idle on a computer's port the battery gains about 50 mA (measured at 89 %); a busy phone can drain while plugged in.
- While Linux runs, charging stops outside 0 to 45 °C battery temperature, or when the temperature cannot be read, and while asleep.
- **Do not leave it charging unattended.** The guard needs a running Linux. Powered off, in U-Boot or after a crash the charger keeps its last setting, and it is not proven that the chip's own temperature protection is connected to the battery.
- Kernel packages before `7.4_rc7-r2` charge at about 130 mA while reporting 960 mA, with no temperature limit.
- Not there yet: fast charging, Type-C/PD, OTG, suspend, shutdown on low battery.
- Kernel packages before `7.4_rc7-r7` drive the charger's bus in software (`i2c-gpio`): mainline's `i2c-mt65xx` needs the `IRQ_SEL` bit set on this SoC (patch 0017).

## Debugging a mainline kernel (nothing is written to the phone)
With the phone in U-Boot's fastboot (hold volume up while U-Boot starts):

    tools/dev/build-kernel.sh && tools/dev/mkboot-linux.sh   # work/linux-boot.img
    tools/dev/boot-linux.sh                              # run it from RAM
    tools/dev/phone-sh.py "dmesg"                        # any command on the phone

The current U-Boot boots Nura by itself after a restart. For many runs without touching buttons, install the U-Boot that stays in fastboot, and put the current one back afterwards. It is a local file, not in git:

    tools/flash-boot.sh work/known-good/uboot-boot-phase2.img b   # stays in fastboot
    tools/flash-boot.sh work/uboot-boot.img b                     # boots Nura again

The ways back to U-Boot, none needing a button:

- `tools/dev/phone-sh.py "reboot -f"` (8 s).
- A panic, an oops, a locked CPU or a stuck task: the kernel panics and stops, and the watchdog resets it (43 s measured for a panic).
- A kernel that hangs before `/init` runs: the watchdog resets it.
- Do not add `panic=10` to the command line: that restart leaves no log in `expdb`.
- A phone the computer never reaches: after 3 minutes `/init` stops feeding the watchdog. `boot-linux.sh` cancels this by creating `/tmp/stay`; do the same by hand in the phone's shell if you boot without the script.
- `tools/dev/phone-sh.py "killall -9 watchdog"` forces it (83 s). A plain `killall` switches the watchdog off instead.

The log of the last run is then in `expdb`:

    tools/dev/read-part.sh expdb work/expdb.img && tools/dev/extract-pstore.py work/expdb.img

After a `reboot -f`, the next Linux boot also shows it in `/sys/fs/pstore/`.

A hang these detectors miss (for example a dead USB link while the rest runs) still needs the three-button hold once `/tmp/stay` exists.

## The bootloader's fastboot (kaeru/LK)
Enter it with **Volume Down + Power** from off, or `adb reboot bootloader` from Android.

It refuses most images at flash time (`No permission, failed to flash this image in secure phone` in `expdb`; `fastboot` only says `unknown reason`). Refused on `boot_b`: its own backup, `boot_a.img`, and unsigned U-Boot. **It cannot restore Android.** `fastboot boot` is not supported.

To force the phone into it from download mode (from the tool's documentation, **untested here**):
`... download --da $B/lagos.bin --pl $B/preloader_lagos.bin misc $B/boot-bootloader.bin`

## Facts
- `tools/verify-backup.sh` checks `backup/`.
- Slot b reported `slot-successful:b: yes` (retry count 1) on 2026-12-19, so LK has no reason to fall back to slot A. Check it again with `fastboot getvar slot-successful:b` when next in LK's fastboot.
- LK hands over with per-pixel alpha on the framebuffer layer, so zero-alpha pixels are invisible. U-Boot switches it off (`patches/u-boot/`).
- Loading a new U-Boot into RAM with `fastboot stage` + `booti` resets the phone instead.
- U-Boot reset once while `oem console` was printing a long `dm tree`; not reproduced or explained.
