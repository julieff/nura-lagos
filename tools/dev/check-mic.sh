#!/usr/bin/env bash
# Record from a microphone of a phone running the RAM kernel (telnet shell),
# with ALSA tools from the installed Nura, mounted read-only.
# The first 2 seconds should be quiet; make a noise (speak, clap) after that,
# and keep going until it ends (8 seconds).
# Passes when the peak level after that is clearly above the quiet one.
# MIC_GAIN sets the amplifier's gain in 6 dB steps (0 to 4).
# Usage: check-mic.sh [internal|headset] [quiet]   ("quiet": only print levels)
set -uo pipefail
cd "$(dirname "$0")/../.."
p() { tools/dev/phone-sh.py "$1"; }
die() { echo "FAIL: $*" >&2; exit 1; }
which=${1:-internal} quiet=${2:-} gain=${MIC_GAIN:-3}
p true >/dev/null 2>&1 || die "no shell on the phone: run tools/dev/boot-linux.sh"

p 'if ! grep -qs " /ro " /proc/mounts; then
   d=$(for b in /sys/class/block/mmcblk0p*; do grep -qs "^PARTNAME=userdata$" $b/uevent && echo ${b##*/}; done)
   losetup -r -P /dev/loop0 /dev/$d && sleep 1 && mkdir -p /ro &&
   mount -t ext4 -o ro,noload /dev/loop0p2 /ro && mount -t tmpfs tmpfs /ro/tmp &&
   for m in proc sys dev; do mount --bind /$m /ro/$m; done; fi' >/dev/null
p 'test -x /ro/usr/bin/arecord' || die "no arecord in the Nura root"

# ADDA uplink -> UL1, and the analog microphone input of the codec.
case $which in
    internal) pga='"PGA L Mux:AIN0" "PGA R Mux:AIN0"' pin='"Internal Mic Switch:on" "Headset Mic Switch:off"' ;;
    headset) pga='"PGA L Mux:AIN1" "PGA R Mux:AIN1"' pin='"Internal Mic Switch:off" "Headset Mic Switch:on"' ;;
    *) die "unknown microphone: $which" ;;
esac
p "for c in 'UL1_CH1 ADDA_UL_CH1 Switch:on' 'UL1_CH2 ADDA_UL_CH2 Switch:on' 'Mic Type Mux:ACC' \
   'PGA Volume:$gain,$gain' 'ADC L Mux:Left Preamplifier' 'ADC R Mux:Right Preamplifier' $pga $pin; do
   chroot /ro amixer -q -c mt6768sound cset \"name=\${c%:*}\" \"\${c#*:}\" || { echo \"cannot set \${c%:*}\"; exit 1; }; done" || die "cannot set the mixer"

secs=8
out=$(timeout $((secs + 30)) tools/dev/phone-sh.py "chroot /ro arecord -q -vv -D plughw:mt6768sound,3 -f S16_LE -c 2 -r 48000 -d $secs /dev/null 2>&1 | tr '\r' '\n'; echo rc=\$?")
peaks=$(grep -o '[0-9]*%$' <<< "$out" | tr -d '%')
[ -n "$peaks" ] || die "no levels from arecord: $(tail -n 3 <<< "$out")"
n=$(wc -l <<< "$peaks")
# Readings come 8 times a second: skip the burst when recording starts.
base=$(sed -n "10,15p" <<< "$peaks" | sort -n | tail -n 1)
loud=$(sed -n "20,\$p" <<< "$peaks" | sort -n | tail -n 1)
echo "$which microphone: quiet start peaks at ${base}%, then up to ${loud}% ($n readings)"
[ -n "$quiet" ] && exit 0
(( loud >= 3 && loud >= base * 3 )) || die "no clear sound above the quiet level"
echo "PASS: $which microphone hears sound"
