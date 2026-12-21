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
b=/sys/class/power_supply/mt6358-battery
c=/sys/class/power_supply/sgm4154x-charger
echo "charger: $(cat $c/status 2>/dev/null)  online=$(cat $c/online 2>/dev/null)  battery: $(cat $b/status) $(cat $b/capacity)% $(( $(cat $b/voltage_now) / 1000 )) mV"
idle() { cat /sys/devices/system/cpu/cpu*/cpuidle/state1/time | awk '{s+=$1} END {print s}'; }
irqs() { awk 'NR>1 {t=0; for (i=2;i<=9;i++) t+=$i; print t, $1, $10, $11, $12, $13}' /proc/interrupts; }
irqs > /tmp/irq1; i1=$(idle)
sum=0; n=0
t=0
while [ $t -lt $SECS ]; do
	v=$(cat $b/current_now); sum=$((sum + v)); n=$((n + 1)); sleep 1; t=$((t + 1))
done
i2=$(idle); irqs > /tmp/irq2
echo "average battery current over $n s: $((sum / n / 1000)) mA (sign: $( [ $((sum / n)) -gt 0 ] && echo positive || echo negative ))"
echo "deep-idle time: $(( (i2 - i1) / 10000 / SECS / 8 )) % of CPU time (all 8 CPUs)"
echo "busiest interrupts (per second):"
join -j2 <(sort -k2 /tmp/irq1) <(sort -k2 /tmp/irq2) 2>/dev/null | awk -v s=$SECS '{d=$4-$2; if (d>0) printf "%7.1f %s %s %s\n", d/s, $1, $5, $6}' | sort -rn | head -8
REMOTE
