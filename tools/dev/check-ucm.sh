#!/usr/bin/env bash
# Try the audio routing profile (aports/device-motorola-lagos/ucm) on a phone
# running the RAM kernel (telnet shell): alsaucm from the installed Nura
# selects each device, and the codec's mixer must end up as the profile says.
# Nothing is written to the phone's storage, and nothing is played.
set -uo pipefail
cd "$(dirname "$0")/../.."
p() { tools/dev/phone-sh.py "$1"; }
die() { echo "FAIL: $*" >&2; exit 1; }
src=aports/device-motorola-lagos/ucm
[ -f $src/HiFi.conf ] || die "$src/HiFi.conf does not exist"
p true >/dev/null 2>&1 || die "no shell on the phone: run tools/dev/boot-linux.sh"

p 'if ! grep -qs " /ro " /proc/mounts; then
   d=$(for b in /sys/class/block/mmcblk0p*; do grep -qs "^PARTNAME=userdata$" $b/uevent && echo ${b##*/}; done)
   losetup -r -P /dev/loop0 /dev/$d && sleep 1 && mkdir -p /ro &&
   mount -t ext4 -o ro,noload /dev/loop0p2 /ro && mount -t tmpfs tmpfs /ro/tmp &&
   for m in proc sys dev; do mount --bind /$m /ro/$m; done; fi' >/dev/null
p 'test -x /ro/usr/bin/alsaucm' || die "no alsaucm in the Nura root"

# The system's top-level file, plus our files where the package installs them.
b64=$(tar -C $src -cz . | base64 -w0)
p 'rm -rf /ro/tmp/ucm2 /ro/tmp/ucm.b64; mkdir -p /ro/tmp/ucm2/Motorola/lagos /ro/tmp/ucm2/conf.d/mt6768-sound; : > /ro/tmp/ucm.b64' >/dev/null
for ((i = 0; i < ${#b64}; i += 300)); do p "printf %s '${b64:$i:300}' >> /ro/tmp/ucm.b64" >/dev/null; done
p 'base64 -d /ro/tmp/ucm.b64 | tar -xz -C /ro/tmp/ucm2/Motorola/lagos &&
   cp -r /ro/usr/share/alsa/ucm2/ucm.conf /ro/usr/share/alsa/ucm2/lib /ro/tmp/ucm2/ &&
   ln -s ../../Motorola/lagos/lagos.conf /ro/tmp/ucm2/conf.d/mt6768-sound/mt6768-sound.conf' || die "cannot unpack the profile"

ucm() { p "ALSA_CONFIG_UCM2=/tmp/ucm2 chroot /ro env ALSA_CONFIG_UCM2=/tmp/ucm2 alsaucm -c hw:mt6768sound $1 2>&1"; }
mix() { p "chroot /ro amixer -c mt6768sound cget name='$1' | grep -E 'values=|: values' | tail -n 1" | sed 's/.*values=//'; }
want() { # control, value as amixer prints it, device
    local got; got=$(mix "$1")
    [ "$got" = "$2" ] || die "$3: '$1' is '$got', not '$2'"
}
enable() { out=$(ucm "set _verb HiFi set _enadev $1"); grep -qiE 'error|fail|unable' <<< "$out" && die "enabling $1: $(head -n 2 <<< "$out")"; }

devices=$(ucm 'set _verb HiFi list _devices')
for d in Speaker Earpiece Headphones Mic Headset; do grep -q "$d" <<< "$devices" || die "no $d device: $(head -n 3 <<< "$devices")"; done

# amixer prints an enumerated control's value as its item number.
item() { p "chroot /ro amixer -c mt6768sound cget name='$1' | grep -E \"Item #[0-9]* '$2'\" | grep -o '#[0-9]*' | tr -d '#'"; }
check_enum() { want "$1" "$(item "$1" "$2")" "$3"; }

enable Speaker
check_enum 'HPL Mux' 'LoudSPK Playback' Speaker; check_enum 'RCV Mux' 'Open' Speaker; check_enum 'Amp Scene' 'BOT_RIGHT_CH2' Speaker
enable Earpiece
check_enum 'RCV Mux' 'Voice Playback' Earpiece; check_enum 'HPL Mux' 'Open' Earpiece; check_enum 'Amp Scene' 'RCV_CH1' Earpiece
enable Headphones
check_enum 'HPL Mux' 'Audio Playback' Headphones; check_enum 'HPR Mux' 'Audio Playback' Headphones; check_enum 'RCV Mux' 'Open' Headphones
enable Mic
check_enum 'PGA L Mux' 'AIN0' Mic; check_enum 'ADC L Mux' 'Left Preamplifier' Mic; want 'PGA Volume' '3,3' Mic
enable Headset
check_enum 'PGA L Mux' 'AIN1' Headset
echo "PASS: the profile lists Speaker, Earpiece, Headphones, Mic and Headset, and each sets the codec as intended"
