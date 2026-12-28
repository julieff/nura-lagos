#!/usr/bin/env bash
# Check the rotation sensor (MC3419) of a phone running a RAM test kernel.
# Usage: check-accel.sh          lying still: gravity must be 9.8 m/s^2 and steady
#        check-accel.sh watch    print x, y, z once a second for 40 seconds, while
#                                you hold the phone in different positions
set -uo pipefail
cd "$(dirname "$0")/../.."
p() { tools/dev/phone-sh.py "$1" | tr -d '\r'; }
die() { echo "FAIL: $*" >&2; exit 1; }
p true >/dev/null 2>&1 || die "no shell on the phone: run tools/dev/boot-linux.sh"
d=$(p 'grep -l "^mc3419" /sys/bus/iio/devices/iio:device*/name')
[ -n "$d" ] || die "no mc3419: $(p 'dmesg | grep -i "mc3419\|spi0\|11010000"')"
d=${d%/name}
read_n() { p "i=0; while [ \$i -lt $1 ]; do echo \$(cat $d/in_accel_x_raw $d/in_accel_y_raw $d/in_accel_z_raw); sleep $2; i=\$((i+1)); done"; }
s=$(p "cat $d/in_accel_scale")
if [ "${1:-}" = watch ]; then
    read_n 40 1 | awk -v s="$s" '{printf "%2d s  x %6.1f  y %6.1f  z %6.1f\n", NR, $1*s, $2*s, $3*s}'
    exit
fi
read_n 40 0.05 | awk -v s="$s" '
    NF==3 {n++; g=sqrt($1^2+$2^2+$3^2)*s; t+=g; if(n==1||g<lo)lo=g; if(g>hi)hi=g; k=$0; if(k!=last)c++; last=k; x+=$1*s; y+=$2*s; z+=$3*s}
    END {if(!n){print "FAIL: no readings"; exit 1}
         printf "gravity %.2f m/s^2 (%.2f to %.2f), x %.2f y %.2f z %.2f, %d of %d readings new\n", t/n, lo, hi, x/n, y/n, z/n, c, n
         ok = t/n>9.0 && t/n<10.6 && hi-lo<0.6 && c>n/3
         print ok ? "PASS: rotation sensor" : "FAIL: not steady gravity"; exit !ok}'
