#!/usr/bin/env bash
# Measure what the installed Nura system draws, over SSH, for a given time.
# Unplug the charger first and reach the phone over Wi-Fi (the USB cable would
# charge it): measure-power.sh <phone address> [seconds, default 60].
# Prints the battery current (positive = discharging; the sign convention is
# checked against the charger state), the time the CPUs spent in deep idle, and
# the interrupts that fired most. Reads only; nothing is changed.
set -uo pipefail
cd "$(dirname "$0")/../.."
host=${1:?usage: measure-power.sh <phone address> [seconds]}
secs=${2:-60}
ssh -i work/ssh/id_ed25519 -o BatchMode=yes -o ConnectTimeout=8 -o StrictHostKeyChecking=no \
    -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR user@"$host" "SECS=$secs sh -s" <<'REMOTE'
battery=/sys/class/power_supply/mt6358-battery
charger=/sys/class/power_supply/sgm4154x-charger
echo "charger: $(cat $charger/status 2>/dev/null)  online=$(cat $charger/online 2>/dev/null)" \
    " battery: $(cat $battery/status) $(cat $battery/capacity)%" \
    "$(($(cat $battery/voltage_now) / 1000)) mV"

# Time that all CPUs together spent in deep idle, in microseconds.
idle() {
    cat /sys/devices/system/cpu/cpu*/cpuidle/state1/time | awk '{ s += $1 } END { print s }'
}

# "count number: name..." for each interrupt.
irqs() {
    awk 'NR > 1 {
        total = 0
        for (i = 2; i <= 9; i++) total += $i
        print total, $1, $10, $11, $12, $13
    }' /proc/interrupts
}

irqs >/tmp/irq1
idle_before=$(idle)
sum=0
n=0
while [ $n -lt $SECS ]; do
    sum=$((sum + $(cat $battery/current_now)))
    n=$((n + 1))
    sleep 1
done
idle_after=$(idle)
irqs >/tmp/irq2

average=$((sum / n / 1000))
sign=$([ $((sum / n)) -gt 0 ] && echo positive || echo negative)
echo "average battery current over $n s: $average mA (sign: $sign)"
echo "deep-idle time: $(((idle_after - idle_before) / 10000 / SECS / 8)) % of CPU time (all 8 CPUs)"
echo "busiest interrupts (per second):"
join -j2 <(sort -k2 /tmp/irq1) <(sort -k2 /tmp/irq2) 2>/dev/null |
    awk -v s=$SECS '{
        new = $4 - $2
        if (new > 0) printf "%7.1f %s %s %s\n", new / s, $1, $5, $6
    }' | sort -rn | head -8
REMOTE
