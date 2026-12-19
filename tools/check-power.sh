#!/usr/bin/env bash
# Check the power hardware on a phone running the RAM kernel (telnet shell).
# Usage: check-power.sh chip|gauge|charger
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
gauge)
    s=$(p 'for d in /sys/class/power_supply/*; do grep -qx Battery $d/type 2>/dev/null && echo $d; done' | head -n 1)
    [ -n "$s" ] || die "no battery in /sys/class/power_supply"
    read -r uv pct temp ua < <(p "cat $s/voltage_now $s/capacity $s/temp $s/current_now 2>&1" | tr '\n' ' ')
    [[ $uv =~ ^[0-9]+$ ]] && [ "$uv" -ge 3000000 ] && [ "$uv" -le 4550000 ] || die "voltage reads '$uv'"
    [[ $pct =~ ^[0-9]+$ ]] && [ "$pct" -le 100 ] || die "capacity reads '$pct'"
    [[ $temp =~ ^-?[0-9]+$ ]] && [ "$temp" -ge 50 ] && [ "$temp" -le 500 ] || die "temperature reads '$temp' (tenths of a degree)"
    [[ $ua =~ ^-?[0-9]+$ ]] && [ "${ua#-}" -le 3000000 ] || die "current reads '$ua'"
    echo "PASS: $((uv / 1000)) mV, $pct %, $((temp / 10)) C, $((ua / 1000)) mA"
    ;;
charger)
    n=$(bus); [ -n "$n" ] || die "the charger's bus is not there"
    p 'grep -qx 1 /sys/class/power_supply/sgm4154x-charger/online' || die "no charger supply that is online"
    r() { local v; v=$(p "i2cget -y -f $n 0x1a $1" | tail -n 1); [[ $v == 0x* ]] || die "cannot read register $1"; echo $((v)); }
    r0=$(r 0x00) || exit 1; r1=$(r 0x01) || exit 1; r2=$(r 0x02) || exit 1; r4=$(r 0x04) || exit 1
    r5=$(r 0x05) || exit 1; rd=$(r 0x0d) || exit 1
    in_ma=$(((r0 & 0x1f) * 100 + 100)); ichg_ma=$(((r2 & 0x3f) * 60)); mv=$((3856 + (r4 >> 3) * 32))
    [ $((r0 & 0x80)) = 0 ] || die "the input is disconnected (HIZ)"
    [ $((r1 & 0x10)) != 0 ] || die "charging is switched off"
    [ $in_ma -le 500 ] || die "input limit ${in_ma} mA, over 500"
    [ $ichg_ma -le 1000 ] || die "charge current ${ichg_ma} mA, over 1000"
    [ $mv -le 4400 ] || die "charge voltage ${mv} mV, over 4400"
    [ $((r5 & 0x30)) = 0 ] || die "the chip's watchdog is on: it would restore 2 A defaults"
    [ $((rd & 0x01)) != 0 ] || die "temperature protection (JEITA) is off"
    s=/sys/class/power_supply/mt6358-battery
    read -r ua pct < <(p "cat $s/current_now $s/capacity" | tr '\n' ' ')
    [ "${ua:-0}" -gt 20000 ] || [ "${pct:-0}" -ge 95 ] || die "not charging: ${ua:-?} uA at ${pct:-?} %"
    echo "PASS: ${mv} mV, ${ichg_ma} mA limit, ${in_ma} mA input; battery $((ua / 1000)) mA at ${pct} %"
    ;;
*) die "usage: check-power.sh chip|gauge|charger" ;;
esac
