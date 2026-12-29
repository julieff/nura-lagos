#!/usr/bin/env bash
# Check that the sound card (MT6768 audio engine + MT6358 codec) comes up on a
# phone running the RAM kernel (telnet shell). Plays only silence.
# Usage: check-audio.sh
set -uo pipefail
cd "$(dirname "$0")/../.."
. tools/dev/phone-lib.sh
need_phone
cards=$(phone 'cat /proc/asound/cards 2>/dev/null')
grep -qi 'mt6768\|mt6358' <<<"$cards" ||
    die "no sound card: $(phone '
        dmesg | grep -iE "afe|mt6358-sound|asoc|snd" |
            grep -iE "error|fail|defer" | tail -3')"
card=$(grep -im1 'mt6768\|mt6358' <<<"$cards" | awk '{print $1}')
pcm=$(phone 'cat /proc/asound/pcm' | grep "^0*$card-")
grep -q 'playback' <<<"$pcm" || die "the card has no playback device"
grep -q 'capture' <<<"$pcm" || die "the card has no capture device"
phone 'ls /sys/bus/i2c/drivers/fs1800 2>/dev/null' | grep -q '^7-0034' ||
    die "the speaker amplifier has no driver"
phone 'dmesg' | grep -iE '(11220000|mt6768-audio|mt6358-sound|mt6768-mt6358|sound).*(error|fail)' &&
    die "errors from the audio drivers"

# Until the volume is set, the codec must not start an output above -10 dB.
# A gain register counts down in dB from 0 (+8 dB); 0x12 is -10 dB.
log=$(mktemp)
trap 'rm -f "$log"' EXIT
for out in earpiece:248e headphones:248c; do
    tools/dev/play-audio.sh 8 silence "${out%:*}" >"$log" 2>&1 &
    sleep 6
    gain=$(phone "
        grep '^${out#*:}:' /sys/kernel/debug/regmap/*pwrap*/registers 2>/dev/null || {
            mount -t debugfs d /sys/kernel/debug
            grep '^${out#*:}:' /sys/kernel/debug/regmap/*pwrap*/registers
        }" | grep -o '[0-9a-f]*$' | tail -n 1)
    wait $! || die "the ${out%:*} does not play: $(tail -n 1 "$log")"
    [ -n "$gain" ] || die "cannot read the ${out%:*} gain"
    (((0x$gain & 0x1f) >= 0x12)) ||
        die "the ${out%:*} starts at $((8 - (0x$gain & 0x1f))) dB, not -10"
    sleep 7
done
name=$(grep -im1 'mt6768\|mt6358' <<<"$cards" | tr -s ' ')
outputs=$(grep -c playback <<<"$pcm")
inputs=$(grep -c capture <<<"$pcm")
echo "PASS: $name; $outputs playback and $inputs capture devices"
