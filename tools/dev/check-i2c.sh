#!/usr/bin/env bash
# Check the SoC's I2C controller (i2c-mt65xx) on the charger's bus, on a phone
# running the RAM kernel (telnet shell). Reads only.
# Usage: check-i2c.sh
set -uo pipefail
cd "$(dirname "$0")/../.."
p() { tools/dev/phone-sh.py "$1"; }
die() { echo "FAIL: $*" >&2; exit 1; }
p true >/dev/null 2>&1 || die "no shell on the phone: run tools/dev/boot-linux.sh"
n=$(p 'ls /sys/bus/platform/devices/11004000.i2c/ | grep "^i2c-"' | sed 's/i2c-//')
[ -n "$n" ] || die "i2c7 (11004000) is not there"

# Twenty rounds, with idle time between them: the driver switches its clocks
# off after each transfer. 0x1a is the charger (SGM41512SD, part register 0x0b
# reads 0x71); nothing answers at 0x10, so reading it must fail.
out=$(p "i=0; while [ \$i -lt 20 ]; do
    i2cget -y -f $n 0x1a 0x0b 2>/dev/null || echo noread
    i2cget -y -f $n 0x10 0x00 >/dev/null 2>&1 && echo ghost
    i2cget -y -f $n 0x1a 0x0b 2>/dev/null || echo noread
    i=\$((i + 1)); sleep 0.1; done")
good=$(grep -c '^0x71' <<< "$out"); ghosts=$(grep -c ghost <<< "$out")
[ "$ghosts" = 0 ] || die "the empty address answered $ghosts of 20 times"
[ "$good" = 40 ] || die "the charger's part register read right $good of 40 times: $(sort <<< "$out" | uniq -c | tr '\n' ' ')"
# The charger driver runs on this bus, with our limits.
v=$(p "readlink /sys/bus/i2c/devices/$n-001a/driver")
[[ $v == *sgm4154* ]] || die "no charger driver on bus $n"
c=/sys/class/power_supply/sgm4154x-charger
v=$(p "cat $c/constant_charge_voltage"); [ "${v:-0}" -gt 0 ] && [ "$v" -le 4400000 ] || die "charge voltage is '$v'"
v=$(p "cat $c/constant_charge_current"); [ "${v:-0}" -gt 0 ] && [ "$v" -le 480000 ] || die "charge current is '$v'"
echo "PASS: i2c7 reads the charger 40 times, reports the empty address, and runs the charger driver"
