#!/usr/bin/env bash
# Check the power hardware on a phone running the RAM kernel (telnet shell).
# Usage: check-power.sh chip
set -uo pipefail
cd "$(dirname "$0")/.."
p() { tools/phone-sh.py "$1"; }
die() { echo "FAIL: $*" >&2; exit 1; }
p true >/dev/null 2>&1 || die "no shell on the phone: run tools/boot-linux.sh"

# The charger's bus, found by its device tree node, not its number.
bus() {
    p 'for d in /sys/bus/i2c/devices/i2c-*; do [ -d $d/of_node ] && grep -qs i2c-gpio $d/of_node/compatible && echo ${d##*-}; done' | head -n 1
}

case ${1:-} in
chip)
    n=$(bus); [ -n "$n" ] || die "the charger's bus is not there"
    # Reads only. A broken bus answers at every address and reads back zeros,
    # so only a few responders and the right part number count as working.
    found=$(p "i2cdetect -y -r $n" | tail -n +2 | cut -c5- | grep -oE '\b[0-9a-f]{2}\b' | wc -l)
    [ "$found" -ge 1 ] && [ "$found" -le 8 ] || die "$found addresses answer on bus $n: the bus is not working"
    # SGM41512SD, as the stock kernel reads it.
    id=$(p "i2cget -y -f $n 0x1a 0x0b" | tail -n 1) || die "no answer from the charger at 0x1a on bus $n"
    [ "$id" = 0x71 ] || die "register 0x0b reads $id, not the SGM41512SD's 0x71"
    echo "PASS: charger 0x1a on bus $n, part 0x71"
    ;;
*) die "usage: check-power.sh chip" ;;
esac
