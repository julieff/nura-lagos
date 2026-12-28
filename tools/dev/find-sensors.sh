#!/usr/bin/env bash
# Which sensor chips are fitted? Scans the two sensor buses of a phone running a
# RAM test kernel (telnet shell) and prints the ID registers of what answers.
# Reads only. Usage: find-sensors.sh
set -uo pipefail
cd "$(dirname "$0")/../.."
p() { tools/dev/phone-sh.py "$1"; }
p true >/dev/null 2>&1 || { echo "no shell on the phone: run tools/dev/boot-linux.sh" >&2; exit 1; }
p 'dmesg | grep -i "i2c-sensor\|i2c-gpio"'
found=0
for bus in i2c-sensor0 i2c-sensor1; do
    n=$(p "ls /sys/bus/platform/devices/$bus/ | grep '^i2c-[0-9]'" | tr -d '\r' | sed 's/i2c-//')
    [ -n "$n" ] || { echo "FAIL: no bus $bus" >&2; exit 1; }
    echo "== $bus (i2c-$n)"
    map=$(p "i2cdetect -y -r $n" | tr -d '\r'); echo "$map"
    addrs=$(awk 'NR>1{for(i=2;i<=NF;i++) if($i ~ /^[0-9a-f][0-9a-f]$/) print $i}' <<< "$map")
    # An idle line stuck low answers everywhere.
    [ "$(wc -w <<< "$addrs")" -le 12 ] || { echo "too many answers: the lines are stuck"; continue; }
    for a in $addrs; do
        found=$((found + 1))
        # The ID registers of the chips the stock firmware knows: 00 (mmc/qmc and
        # SensorTek style), 0f (ST), 18 and 3b (mCube), 39 (mmc5603), 86/87 (Lite-On).
        echo "0x$a: $(p "for r in 0x00 0x01 0x0f 0x18 0x39 0x3b 0x3e 0x86 0x87; do echo -n \"\$r=\$(i2cget -y -f $n 0x$a \$r 2>/dev/null) \"; done" | tr -d '\r')"
    done
done
[ $found -gt 0 ] && echo "PASS: $found chip(s) answer" || { echo "FAIL: nothing answers"; exit 1; }
