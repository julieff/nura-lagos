# Recovery notes (lagos)

Status: drill in progress. Button combo, download-mode read and flashing are not verified yet.

## Findings
- kaeru fastboot: unlocked, current slot `b`. `adb reboot bootloader` enters it, `fastboot reboot` leaves it.
- `fastboot boot` is **not** supported (`unknown command`), so anything new must be flashed.
- Slot A retry count is 0 and it is not marked successful.
- Slot A and slot B differ in preloader, tee, gz, sspm, scp, spmfw, dtbo, vbmeta*, boot, vendor_boot, init_boot, logo and modem. Only `lk` is identical.
- The full backup is in `backup/` (private, not in git). Check it with `tools/verify-backup.sh`.

## Restoring a partition from fastboot (untested)
    fastboot flash <partition> backup/<partition>.img
