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
    found=$(p "i2cdetect -y -r $n" | tail -n +2 | cut -c5- | grep -oE '\b([0-9a-f]{2}|UU)\b' | wc -l)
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
    r0=$(r 0x00) || exit 1; r1=$(r 0x01) || exit 1; r2=$(r 0x02) || exit 1; r3=$(r 0x03) || exit 1
    r4=$(r 0x04) || exit 1; r5=$(r 0x05) || exit 1; rf=$(r 0x0f) || exit 1
    in_ma=$(((r0 & 0x1f) * 100 + 100))
    # The SGM41512's own encodings, as the stock driver reads this part: the
    # charge current is not in even steps, and 0x0f trims the charge voltage.
    c=$((r2 & 0x3f))
    if   [ $c -le 8 ];  then ichg_ma=$((c * 5))
    elif [ $c -le 15 ]; then ichg_ma=$((40 + (c - 8) * 10))
    elif [ $c -le 23 ]; then ichg_ma=$((110 + (c - 15) * 20))
    elif [ $c -le 32 ]; then ichg_ma=$((270 + (c - 23) * 30))
    elif [ $c -le 48 ]; then ichg_ma=$((540 + (c - 32) * 60))
    else ichg_ma=$((1500 + (c - 48) * 120)); fi
    trim=(0 8 -8 -16)
    mv=$((3856 + (r4 >> 3) * 32 + ${trim[rf >> 6]}))
    [ $((r0 & 0x80)) = 0 ] || die "the input is disconnected (HIZ)"
    [ $in_ma -le 500 ] || die "input limit ${in_ma} mA, over 500"
    [ $ichg_ma -le 1000 ] || die "charge current ${ichg_ma} mA, over 1000"
    [ $mv -le 4400 ] || die "charge voltage ${mv} mV, over 4400"
    [ $((rf >> 6)) = 0 ] || die "the charge voltage is trimmed (0x0f=$rf)"
    [ $((r3)) = $((0xdd)) ] || die "precharge/termination register 0x03 is $r3, not stock's 180 mA (0xdd)"
    [ $((r5 & 0x30)) = 0 ] || die "the chip's watchdog is on: it would restore 2 A defaults"
    said=$(p 'cat /sys/class/power_supply/sgm4154x-charger/constant_charge_current' | tail -n 1)
    [ "$said" = $((ichg_ma * 1000)) ] || die "the driver says $said uA, the register means $ichg_ma mA"

    # Charging is on exactly when the battery is inside the allowed temperatures.
    read -r lo hi < <(p 'od -An -tu1 /proc/device-tree/battery/operating-range-celsius 2>/dev/null' |
        awk 'NF==8 {print $4, $8}')
    [ -n "${hi:-}" ] || die "no operating-range-celsius: nothing limits charging by temperature"
    s=/sys/class/power_supply/mt6358-battery
    read -r temp pct < <(p "cat $s/temp $s/capacity" | tr '\n' ' ')
    [[ ${temp:-} =~ ^-?[0-9]+$ ]] || die "no battery temperature"
    if [ "$temp" -lt $((lo * 10)) ] || [ "$temp" -gt $((hi * 10)) ]; then
        [ $((r1 & 0x10)) = 0 ] || die "charging is on at $((temp / 10)) C, outside $lo..$hi C"
        echo "PASS: charging off at $((temp / 10)) C, outside $lo..$hi C"
        exit 0
    fi
    [ $((r1 & 0x10)) != 0 ] || die "charging is switched off at $((temp / 10)) C, inside $lo..$hi C"
    # The current swings by tens of mA, so judge an average.
    ua=$(p "i=0; while [ \$i -lt 15 ]; do cat $s/current_now; sleep 1; i=\$((i+1)); done" |
        awk '{s += $1; n++} END {if (n) printf "%d", s / n}')
    [ "${ua:-0}" -gt 20000 ] || [ "${pct:-0}" -ge 95 ] || die "not charging: ${ua:-?} uA at ${pct:-?} %"
    echo "PASS: ${mv} mV, ${ichg_ma} mA limit, ${in_ma} mA input, $((temp / 10)) C in $lo..$hi; battery $((ua / 1000)) mA at ${pct} %"
    ;;
*) die "usage: check-power.sh chip|gauge|charger" ;;
esac
