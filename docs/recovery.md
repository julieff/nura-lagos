# Recovery (lagos)

The backup is in `backup/` (private, not in git). Check it with `tools/verify-backup.sh`.

## Normal way back: fastboot
Power off, unplug, hold **Volume Down + Power**, then plug in USB. From Android, `adb reboot bootloader` does the same.

Restore Android's kernel, which U-Boot replaces:

    fastboot flash boot_b backup/boot_b.img
    fastboot reboot

Any other partition restores the same way: `fastboot flash <partition> backup/<partition>.img`. Flashing was verified by rewriting `boot_a` with its own contents.

## Last resort: download mode
Power off, unplug, start the command below, then plug in with no buttons held. Verified by reading `misc`; **writing this way is untested**.

    B=tanuki-lagos-v1.1.0/bin
    $B/antumbra -v --disable-exploits carbonara upload --da $B/lagos.bin --pl $B/preloader_lagos.bin <partition> out.img

- Do not use `lamulg.bin` here: the preloader rejects it (status 7024).
- The same tool's `download` command writes a partition.
- Needs a udev rule for USB vendor `0e8d` (group `plugdev`).
- If the phone is stuck, hold all three buttons for 10 seconds.
- **Never run `tanuki.sh`**: it erases the preloader.

## Facts from the drill
- `fastboot boot` is not supported (`unknown command`).
- We stay on slot B. Slot A's preloader and firmware differ from B's (only `lk` matches) and have not been booted since an update; slot A retry count is 0.
- `adb reboot bootloader` leaves `bootonce-bootloader` at the start of `misc`.
