#!/usr/bin/env bash
# Which sensor chips are fitted? Scans the two sensor buses of a phone running a
# RAM test kernel (telnet shell) and prints the ID registers of what answers.
# Reads only. Usage: find-sensors.sh
set -uo pipefail
cd "$(dirname "$0")/../.."

phone() { tools/dev/phone-sh.py "$1"; }
phone true >/dev/null 2>&1 || {
    echo "no shell on the phone: run tools/dev/boot-linux.sh" >&2
    exit 1
}

phone 'dmesg | grep -i "i2c-sensor\|i2c-gpio"'
found=0
for bus in i2c-sensor0 i2c-sensor1; do
    bus_number=$(phone "ls /sys/bus/platform/devices/$bus/ | grep '^i2c-[0-9]'" | tr -d '\r' | sed 's/i2c-//')
    [ -n "$bus_number" ] || {
        echo "FAIL: no bus $bus" >&2
        exit 1
    }
    echo "== $bus (i2c-$bus_number)"
    map=$(phone "i2cdetect -y -r $bus_number" | tr -d '\r')
    echo "$map"
    addresses=$(awk '
        NR > 1 { for (i = 2; i <= NF; i++) if ($i ~ /^[0-9a-f][0-9a-f]$/) print $i }' <<<"$map")
    # An idle line stuck low answers everywhere.
    [ "$(wc -w <<<"$addresses")" -le 12 ] || {
        echo "too many answers: the lines are stuck"
        continue
    }
    for address in $addresses; do
        found=$((found + 1))
        # The ID registers of the chips the stock firmware knows: 00 (mmc/qmc and
        # SensorTek style), 0f (ST), 18 and 3b (mCube), 39 (mmc5603), 86/87 (Lite-On).
        echo "0x$address: $(phone "
            for r in 0x00 0x01 0x0f 0x18 0x39 0x3b 0x3e 0x86 0x87; do
                echo -n \"\$r=\$(i2cget -y -f $bus_number 0x$address \$r 2>/dev/null) \"
            done" | tr -d '\r')"
    done
done
[ $found -gt 0 ] && echo "PASS: $found chip(s) answer" || {
    echo "FAIL: nothing answers"
    exit 1
}
