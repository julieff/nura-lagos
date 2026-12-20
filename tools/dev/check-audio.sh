#!/usr/bin/env bash
# Check that the sound card (MT6768 audio engine + MT6358 codec) comes up on a
# phone running the RAM kernel (telnet shell). Plays nothing.
# Usage: check-audio.sh
set -uo pipefail
cd "$(dirname "$0")/../.."
p() { tools/dev/phone-sh.py "$1"; }
die() { echo "FAIL: $*" >&2; exit 1; }
p true >/dev/null 2>&1 || die "no shell on the phone: run tools/dev/boot-linux.sh"
cards=$(p 'cat /proc/asound/cards 2>/dev/null')
grep -qi 'mt6768\|mt6358' <<< "$cards" || die "no sound card: $(p 'dmesg | grep -iE "afe|mt6358-sound|asoc|snd" | grep -iE "error|fail|defer" | tail -3')"
n=$(grep -im1 'mt6768\|mt6358' <<< "$cards" | awk '{print $1}')
pcm=$(p 'cat /proc/asound/pcm' | grep "^0*$n-")
grep -q 'playback' <<< "$pcm" || die "the card has no playback device"
grep -q 'capture' <<< "$pcm" || die "the card has no capture device"
p 'dmesg' | grep -iE '(11220000|mt6768-audio|mt6358-sound|mt6768-mt6358|sound).*(error|fail)' && die "errors from the audio drivers"
echo "PASS: $(grep -im1 'mt6768\|mt6358' <<< "$cards" | tr -s ' '); $(grep -c playback <<< "$pcm") playback and $(grep -c capture <<< "$pcm") capture devices"
