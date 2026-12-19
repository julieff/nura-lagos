# Recovery (lagos)

The backup is in `backup/` (private, not in git). Check it with `tools/verify-backup.sh`.

## Normal way back: fastboot
Power off, unplug, hold **Volume Down + Power**, then plug in USB. From Android, `adb reboot bootloader` does the same.

**The bootloader refuses most images at flash time** (`No permission, failed to flash this image in secure phone` in `expdb`), with `fastboot` reporting only `unknown reason`:

| Image | Result |
|---|---|
| `boot_a.img` (release VVOB35.78-158) | accepted |
| `boot_b.img` (release VVOBS35.78-158-1, the running one) | **refused** |
| unsigned U-Boot image | **refused** |

The accepted image carries the older release's fingerprint. So `backup/boot_b.img` cannot be flashed back with fastboot.
`boot_a.img` was tried on `boot_b` too and is **also refused**. So there is currently **no proven fastboot restore of `boot_b`**; only `boot_a` has ever accepted a flash.

Booting is a different matter: kaeru forces LK's verification policy off (`board/motorola/board-lagos.c`, `get_vfy_policy`), so unsigned images written by other means should start.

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
