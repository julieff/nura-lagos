#!/usr/bin/env bash
# Ask the running U-Boot (in fastboot) that its text can be seen and it cannot write:
# only overlay layer 0 on (SRC_CON=1) and per-pixel alpha off (L0 CON bit 8).
set -euo pipefail
timeout 20 fastboot oem run:"md.l 0x1400b02c 2" >/dev/null 2>&1 || { echo "no U-Boot fastboot" >&2; exit 1; }
regs=$(timeout 20 fastboot oem console 2>&1 | sed -n 's/^(bootloader) 1400b02c: \([0-9a-f]*\) \([0-9a-f]*\).*/\1 \2/p' | tail -1)
[ "$regs" = "00000001 000020ff" ] && echo "PASS: screen layers $regs" || { echo "FAIL: SRC_CON, L0 CON = $regs" >&2; exit 1; }

# `oem run` runs any command, so the eMMC writers must not exist.
timeout 20 fastboot oem run:"help mmc" >/dev/null 2>&1 || true
help=$(timeout 30 fastboot oem console 2>&1)
grep -q 'mmc read' <<< "$help" || { echo "FAIL: could not read mmc help" >&2; exit 1; }
! grep -qE 'mmc (write|erase|hwpartition|bootpart|rpmb|bkops)' <<< "$help" || { echo "FAIL: U-Boot can still write the eMMC" >&2; exit 1; }
echo "PASS: no eMMC write commands"
