#!/usr/bin/env bash
# Ask the running U-Boot (in fastboot) whether its text can actually be seen:
# only overlay layer 0 on (SRC_CON=1) and per-pixel alpha off (L0 CON bit 8).
set -euo pipefail
timeout 20 fastboot oem run:"md.l 0x1400b02c 2" >/dev/null 2>&1 || { echo "no U-Boot fastboot" >&2; exit 1; }
regs=$(timeout 20 fastboot oem console 2>&1 | sed -n 's/^(bootloader) 1400b02c: \([0-9a-f]*\) \([0-9a-f]*\).*/\1 \2/p' | tail -1)
[ "$regs" = "00000001 000020ff" ] && echo "PASS: screen layers $regs" || { echo "FAIL: SRC_CON, L0 CON = $regs" >&2; exit 1; }
