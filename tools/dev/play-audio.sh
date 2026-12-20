#!/usr/bin/env bash
# Play through the earpiece, headphones or loudspeaker of a phone running the RAM kernel (telnet shell),
# with ALSA tools from the installed Nura, mounted read-only.
# Usage: play-audio.sh [seconds] [silence|tone] [earpiece|headphones|speaker]
set -uo pipefail
cd "$(dirname "$0")/../.."
p() { tools/dev/phone-sh.py "$1"; }
die() { echo "FAIL: $*" >&2; exit 1; }
secs=${1:-10} what=${2:-tone} out_to=${3:-earpiece}
p true >/dev/null 2>&1 || die "no shell on the phone: run tools/dev/boot-linux.sh"

p 'if ! grep -qs " /ro " /proc/mounts; then
   d=$(for b in /sys/class/block/mmcblk0p*; do grep -qs "^PARTNAME=userdata$" $b/uevent && echo ${b##*/}; done)
   losetup -r -P /dev/loop0 /dev/$d && sleep 1 && mkdir -p /ro &&
   mount -t ext4 -o ro,noload /dev/loop0p2 /ro && mount -t tmpfs tmpfs /ro/tmp &&
   for m in proc sys dev; do mount --bind /$m /ro/$m; done; fi' >/dev/null
p 'test -x /ro/usr/bin/aplay' || die "no aplay in the Nura root"

# DL1 -> ADDA downlink -> DAC -> receiver or headphone amplifier.
case $out_to in
    earpiece) mux='"RCV Mux:Voice Playback" "LOL Mux:Open" "HPL Mux:Open" "HPR Mux:Open" "Amp Scene:RCV_CH1"' ;;
    speaker) mux='"RCV Mux:Open" "LOL Mux:Open" "HPL Mux:LoudSPK Playback" "HPR Mux:Open" "Amp Scene:BOT_RIGHT_CH2"' ;;
    headphones) mux='"RCV Mux:Open" "LOL Mux:Open" "HPL Mux:Audio Playback" "HPR Mux:Audio Playback"' ;;
    *) die "unknown output: $out_to" ;;
esac
p "for c in 'ADDA_DL_CH1 DL1_CH1 Switch:on' 'ADDA_DL_CH2 DL1_CH2 Switch:on' $mux; do
   chroot /ro amixer -q -c mt6768sound cset \"name=\${c%:*}\" \"\${c#*:}\" || exit 1; done" || die "cannot set the mixer"

pcm=plughw:mt6768sound,0
if [ "$what" = tone ]; then
    cmd="timeout $secs speaker-test -D $pcm -c 2 -r 48000 -t sine -f 600 -S 10"
else
    cmd="aplay -q -D $pcm -f S16_LE -c 2 -r 48000 -d $secs /dev/zero"
fi
out=$(timeout $((secs + 30)) tools/dev/phone-sh.py "s=\$(cut -d' ' -f1 /proc/uptime); chroot /ro $cmd 2>&1; echo rc=\$?; echo took \$(echo \$(cut -d' ' -f1 /proc/uptime) \$s | awk '{print \$1-\$2}')")
took=$(awk '/^took/ { print $2 }' <<< "$out")
awk -v t="$took" -v s="$secs" 'BEGIN { exit !(t >= s - 0.5 && t <= s + 3) }' || die "$secs s of audio took $took s: $(tail -n 4 <<< "$out")"
grep -qiE 'error|broken|i/o' <<< "$out" && die "$(grep -iE 'error|broken|i/o' <<< "$out" | head -3)"
echo "PASS: $secs s of $what to the $out_to played in $took s"
