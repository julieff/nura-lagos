#!/usr/bin/env bash
# Check the vibration motor, over SSH, on the installed Nura system.
# Someone must be logged in to Phosh: only the seat's user may open the motor.
# The motor buzzes for one second.
set -uo pipefail
cd "$(dirname "$0")/../.."
. tools/dev/nura-ssh.sh

die() {
    echo "FAIL: $*" >&2
    exit 1
}

phone true || die "no SSH login on the phone"

# Voltages the MT6358 vibr LDO can make: stock's 2.8 V long and 3.0 V short buzz.
voltages=$(phone '
    for f in min-microvolt max-microvolt; do
        od -An -tx1 /proc/device-tree/haptic/$f
    done' | tr -d ' \n')
[ "$voltages" = 002ab980002dc6c0 ] || die "haptic node min/max is '$voltages', not 2800000/3000000"

event=$(phone '
    for e in /sys/class/input/event*; do
        [ "$(cat $e/device/name)" = regulator-haptic ] && echo ${e##*/}
    done')
[ -n "$event" ] || die "no regulator-haptic input device"

# FF_RUMBLE is bit 80: bit 16 of the second word from the right.
ff=$(phone "cat /sys/class/input/$event/device/capabilities/ff")
read -r -a words <<<"$ff"
((${#words[@]} >= 2 && (0x${words[-2]} >> 16) & 1)) || die "$event cannot rumble: ff=$ff"
phone "udevadm info /dev/input/$event" | grep -q 'FEEDBACKD_TYPE=vibra' ||
    die "feedbackd does not see $event as a vibrator"

# Busybox test -w reads only the mode bits; the seat user's access is an ACL.
phone "python3 -c 'import os, sys; sys.exit(not os.access(\"/dev/input/$event\", os.W_OK))'" ||
    die "cannot open /dev/input/$event: log in to Phosh first"
phone 'cat > /tmp/rumble.py' <tools/dev/rumble.py
vibr_state='for r in /sys/class/regulator/*; do [ "$(cat $r/name)" = vibr ] && cat $r/state; done'
states=$(phone "
    python3 /tmp/rumble.py /dev/input/$event 1000 &
    sleep 0.5
    $vibr_state
    wait
    $vibr_state" | tr '\n' ' ')
[ "$states" = "enabled disabled " ] || die "vibr regulator during/after the buzz: $states"
echo "PASS: $event rumbles, vibr switched on and off again"
