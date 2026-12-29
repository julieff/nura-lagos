#!/usr/bin/env bash
# Check CPU speed scaling and temperature limits on a phone running the RAM
# kernel (telnet shell). Throttling is tested with emulated temperatures, so
# the phone is not heated; emulation is switched off again at the end.
# Usage: check-thermal.sh
set -uo pipefail
cd "$(dirname "$0")/../.."

phone() { tools/dev/phone-sh.py "$1"; }

die() {
    phone '
        for z in /sys/class/thermal/thermal_zone*; do
            echo 0 >$z/emul_temp
        done' >/dev/null 2>&1
    echo "FAIL: $*" >&2
    exit 1
}

phone true >/dev/null 2>&1 || die "no shell on the phone: run tools/dev/boot-linux.sh"

# CPU speed: both clusters scale, to the speed bin's top.
cpufreq=$(phone '
    for c in 0 6; do
        P=/sys/devices/system/cpu/cpufreq/policy$c
        echo "$(cat $P/scaling_driver) $(cat $P/scaling_governor)" \
            "$(cat $P/cpuinfo_min_freq) $(cat $P/cpuinfo_max_freq)"
    done' | tr '\n' ' ')
[ "$cpufreq" = "mtk-cpufreq schedutil 500000 1700000 mtk-cpufreq schedutil 850000 2000000 " ] ||
    die "cpufreq: $cpufreq"

# Every zone is there and reads a believable idle temperature.
zones=$(phone '
    for z in /sys/class/thermal/thermal_zone*; do
        echo "${z##*zone} $(cat $z/type) $(cat $z/temp)"
    done')
for name in a55-cluster a75-cluster cci gpu soc ap board usb charger battery; do
    read -r number _ temp <<<"$(grep " $name-thermal " <<<"$zones")"
    [ -n "${number:-}" ] || die "no $name-thermal zone"
    [ "$temp" -ge 15000 ] && [ "$temp" -le 60000 ] || die "$name-thermal reads $temp"
    eval "z_${name//-/_}=$number"
done
echo "zones: $(awk '{ printf "%s=%.1f ", $2, $3 / 1000 }' <<<"$zones")"

# throttles ZONE TEMPERATURE COOLING_DEVICE POLICY: fake that temperature; the
# cooling device must step in and the policy's top speed drop, until it is over.
throttles() {
    local z=$1 temp=$2 cdev=$3 pol=$4 out
    out=$(phone "
        Z=/sys/class/thermal/thermal_zone$z
        P=/sys/devices/system/cpu/cpufreq/policy$pol
        for c in /sys/class/thermal/cooling_device*; do
            [ \$(cat \$c/type) = $cdev ] && C=\$c
        done
        top=\$(cat \$P/cpuinfo_max_freq)
        for t in \$(seq $((temp - 4000)) 1000 $temp); do
            echo \$t >\$Z/emul_temp
            sleep 1
        done
        hot=\"\$(cat \$C/cur_state) \$(cat \$P/scaling_max_freq)\"
        echo 0 > \$Z/emul_temp
        i=0
        while [ \$(cat \$C/cur_state) != 0 ] && [ \$i -lt 20 ]; do
            sleep 1
            i=\$((i + 1))
        done
        echo \"\$top \$hot \$(cat \$C/cur_state) \$(cat \$P/scaling_max_freq)\"")
    read -r top hstate hmax cstate cmax <<<"$out"
    [ "${hstate:-0}" -ge 1 ] && [ "$hmax" -lt "$top" ] ||
        die "zone $z at $temp: $cdev state ${hstate:-?}, top $hmax"
    [ "$cstate" = 0 ] && [ "$cmax" = "$top" ] ||
        die "zone $z released: $cdev state $cstate, top $cmax"
    echo "zone $z at $((temp / 1000)) C: $cdev step $hstate, top $((hmax / 1000)) MHz; released"
}

throttles $z_a75_cluster 85000 cpufreq-cpu6 6
throttles $z_board 55000 cpufreq-cpu0 0
throttles $z_battery 50000 cpufreq-cpu6 6
echo "PASS: CPU speed scaling and temperature limits"
