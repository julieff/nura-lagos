#!/usr/bin/env bash
# Render with the GPU on a phone running the RAM kernel (telnet shell):
# kmscube from Alpine, run in a chroot of the installed Nura system, which is
# mounted read-only; nothing is written to userdata.
# Passes when Mesa renders on Panfrost and the screen runs at 59 to 61 Hz.
# Usage: check-gpu.sh [frames]
set -uo pipefail
cd "$(dirname "$0")/../.."
p() { tools/dev/phone-sh.py "$1"; }
die() { echo "FAIL: $*" >&2; exit 1; }
frames=${1:-600}
apk=kmscube-0_git20220902-r1.apk
url=https://dl-cdn.alpinelinux.org/alpine/edge/community/aarch64/$apk
dir=work/kmscube

p true >/dev/null 2>&1 || die "no shell on the phone: run tools/dev/boot-linux.sh"
# This computer's USB network address changes from boot to boot.
host=$(ip -4 -br addr | awk '{ for (i = 3; i <= NF; i++) if ($i ~ /^172\.16\.42\./ && $i !~ /^172\.16\.42\.1\//) { sub("/.*", "", $i); print $i; exit } }')
[ -n "$host" ] || die "this computer has no address on the phone's USB network"
if [ ! -x $dir/usr/bin/kmscube ]; then
    mkdir -p $dir
    curl -sfL -o $dir/$apk $url || die "cannot download $url"
    tar -xzf $dir/$apk -C $dir usr/bin/kmscube 2>/dev/null || die "cannot unpack $apk"
fi

# userdata holds the Nura image; its second partition is the root.
p 'if ! grep -qs " /ro " /proc/mounts; then
   d=$(for b in /sys/class/block/mmcblk0p*; do grep -qs "^PARTNAME=userdata$" $b/uevent && echo ${b##*/}; done)
   losetup -r -P /dev/loop0 /dev/$d && sleep 1 && mkdir -p /ro &&
   mount -t ext4 -o ro,noload /dev/loop0p2 /ro && mount -t tmpfs tmpfs /ro/tmp &&
   for m in proc sys dev; do mount --bind /$m /ro/$m; done; fi' >/dev/null
p 'grep -qs " /ro/tmp " /proc/mounts' || die "could not mount the Nura root read-only"

python3 -m http.server 8642 --bind $host --directory $dir/usr/bin >/dev/null 2>&1 &
srv=$!
trap 'kill $srv 2>/dev/null' EXIT
sleep 1
p "wget -q -O /ro/tmp/kmscube http://$host:8642/kmscube && chmod +x /ro/tmp/kmscube" >/dev/null
kill $srv; trap - EXIT

out=$(timeout $((frames / 20 + 60)) tools/dev/phone-sh.py "chroot /ro /tmp/kmscube -D /dev/dri/card1 -c $frames 2>&1")
grep -q 'renderer: "Mali-G52.*(Panfrost)"' <<< "$out" || die "not rendering on Panfrost: $(grep -m1 renderer <<< "$out")"
fps=$(grep -o '([0-9.]* fps)' <<< "$out" | tail -n 1 | tr -d '(a-z )')
[ -n "$fps" ] || die "kmscube printed no frame rate: $(tail -n 3 <<< "$out")"
awk -v f="$fps" 'BEGIN { exit !(f >= 59 && f <= 61) }' || die "screen runs at $fps Hz, not 60"
echo "PASS: $(grep -o 'Mali-G52[^"]*' <<< "$out"), $frames frames at $fps fps"
