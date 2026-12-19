# Recovery (lagos)

The backup is in `backup/` (private, not in git). Check it with `tools/verify-backup.sh`.

## Restoring Android: download mode (verified)
Power off, unplug, start the command, then plug in with no buttons held. Writes `boot_b` in seconds; verified by writing the backup and matching its SHA-256 from Android.

    B=tanuki-lagos-v1.1.0/bin
    $B/antumbra -v --disable-exploits carbonara download --da $B/lagos.bin --pl $B/preloader_lagos.bin boot_b backup/boot_b.img

Afterwards hold all three buttons for 10 seconds, then power on.

- `upload <partition> out.img` in place of `download` reads a partition.
- Do not use `lamulg.bin` here: the preloader rejects it (status 7024).
- Needs a udev rule for USB vendor `0e8d` (group `plugdev`).
- **Never run `tanuki.sh`**: it erases the preloader.

## Fastboot: cannot restore `boot_b`
Enter it with **Volume Down + Power** from off, or `adb reboot bootloader`.

The bootloader refuses images at flash time (`No permission, failed to flash this image in secure phone` in `expdb`; `fastboot` only says `unknown reason`). Refused on `boot_b`: its own backup, `boot_a.img`, and unsigned U-Boot. Accepted: `boot_a.img` on `boot_a`.

kaeru does force verification at boot off (`get_vfy_policy`), so unsigned images written in download mode should start.

## Facts from the drill
- `fastboot boot` is not supported (`unknown command`).
- We stay on slot B. Slot A's preloader and firmware differ from B's (only `lk` matches) and have not been booted since an update; slot A retry count is 0.
- `adb reboot bootloader` leaves `bootonce-bootloader` at the start of `misc`.
