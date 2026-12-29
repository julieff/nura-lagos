#!/usr/bin/env bash
# Check the rotation sensor (MC3419) of a phone running a RAM test kernel.
# Usage: check-accel.sh          lying still: gravity must be 9.8 m/s^2 and steady
#        check-accel.sh watch    print x, y, z once a second for 40 seconds, while
#                                you hold the phone in different positions
set -uo pipefail
cd "$(dirname "$0")/../.."

. tools/dev/phone-lib.sh

phone() { tools/dev/phone-sh.py "$1" | tr -d '\r'; }
need_phone
sensor=$(phone 'grep -l "^mc3419" /sys/bus/iio/devices/iio:device*/name')
[ -n "$sensor" ] || die "no mc3419: $(phone 'dmesg | grep -i "mc3419\|spi0\|11010000"')"
sensor=${sensor%/name}

# read_n COUNT PAUSE: that many readings, "x y z" on each line
read_n() {
    phone "
        i=0
        while [ \$i -lt $1 ]; do
            echo \$(cat $sensor/in_accel_x_raw $sensor/in_accel_y_raw $sensor/in_accel_z_raw)
            sleep $2
            i=\$((i + 1))
        done"
}

scale=$(phone "cat $sensor/in_accel_scale")
if [ "${1:-}" = watch ]; then
    read_n 40 1 | awk -v s="$scale" '
        { printf "%2d s  x %6.1f  y %6.1f  z %6.1f\n", NR, $1 * s, $2 * s, $3 * s }'
    exit
fi
read_n 40 0.05 | awk -v s="$scale" '
    NF == 3 {
        n++
        gravity = sqrt($1^2 + $2^2 + $3^2) * s
        total += gravity
        if (n == 1 || gravity < lowest) lowest = gravity
        if (gravity > highest) highest = gravity
        if ($0 != last) changed++
        last = $0
        x += $1 * s
        y += $2 * s
        z += $3 * s
    }
    END {
        if (!n) {
            print "FAIL: no readings"
            exit 1
        }
        mean = total / n
        printf "gravity %.2f m/s^2 (%.2f to %.2f), ", mean, lowest, highest
        printf "x %.2f y %.2f z %.2f, ", x / n, y / n, z / n
        printf "%d of %d readings new\n", changed, n
        ok = mean > 9.0 && mean < 10.6 && highest - lowest < 0.6 && changed > n / 3
        print ok ? "PASS: rotation sensor" : "FAIL: not steady gravity"
        exit !ok
    }'
