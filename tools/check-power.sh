#!/usr/bin/env bash
# Check the power hardware on a phone running the RAM kernel (telnet shell).
# Usage: check-power.sh chip
set -uo pipefail
cd "$(dirname "$0")/.."
p() { tools/phone-sh.py "$1"; }
die() { echo "FAIL: $*" >&2; exit 1; }
p true >/dev/null 2>&1 || die "no shell on the phone: run tools/boot-linux.sh"

# The bus the charger is on, found by its controller's address, not its number.
bus() {
    p 'ls -d /sys/bus/platform/devices/11004000.i2c/i2c-* 2>/dev/null' | sed -n 's/.*i2c-\([0-9]*\).*/\1/p' | head -n 1
}

case ${1:-} in
chip)
    n=$(bus); [ -n "$n" ] || die "i2c7 (11004000) is not there"
    # A read only: -y skips the question, nothing is written but the register number.
    id=$(p "i2cget -y -f $n 0x6b 0x0b") || die "no answer from the charger at 0x6b on bus $n"
    echo "PASS: charger on bus $n, register 0x0b = $(echo "$id" | tail -n 1)"
    ;;
*) die "usage: check-power.sh chip" ;;
esac
