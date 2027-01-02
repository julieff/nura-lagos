#!/usr/bin/env bash
# Render with the GPU on a phone running the RAM kernel (telnet shell):
# kmscube from Alpine, run in a chroot of the installed Nura system, which is
# mounted read-only; nothing is written to userdata.
# Passes when Mesa renders on Panfrost and the screen runs within 1 Hz of the
# refresh rate asked for: 120 (the default), 90 or 60.
# Usage: check-gpu.sh [frames] [refresh rate]
set -uo pipefail
cd "$(dirname "$0")/../.."
. tools/dev/phone-lib.sh
frames=${1:-600}
rate=${2:-120}
apk=kmscube-0_git20220902-r1.apk
url=https://dl-cdn.alpinelinux.org/alpine/edge/community/aarch64/$apk
dir=work/kmscube

need_phone

# This computer's USB network address changes from boot to boot.
host=$(ip -4 -br addr | awk '
    {
        for (i = 3; i <= NF; i++)
            if ($i ~ /^172\.16\.42\./ && $i !~ /^172\.16\.42\.1\//) {
                sub("/.*", "", $i)
                print $i
                exit
            }
    }')
[ -n "$host" ] || die "this computer has no address on the phone's USB network"
if [ ! -x $dir/usr/bin/kmscube ]; then
    mkdir -p $dir
    curl -sfL -o $dir/$apk $url || die "cannot download $url"
    tar -xzf $dir/$apk -C $dir usr/bin/kmscube 2>/dev/null || die "cannot unpack $apk"
fi

mount_nura_root
phone 'grep -qs " /ro/tmp " /proc/mounts' || die "could not mount the Nura root read-only"

python3 -m http.server 8642 --bind $host --directory $dir/usr/bin >/dev/null 2>&1 &
server=$!
trap 'kill $server 2>/dev/null' EXIT
sleep 1
phone "wget -q -O /ro/tmp/kmscube http://$host:8642/kmscube && chmod +x /ro/tmp/kmscube" >/dev/null
kill $server
trap - EXIT

out=$(timeout $((frames / 20 + 60)) tools/dev/phone-sh.py \
    "chroot /ro /tmp/kmscube -D /dev/dri/card1 -v 720x1640-$rate -c $frames 2>&1")
grep -q 'renderer: "Mali-G52.*(Panfrost)"' <<<"$out" ||
    die "not rendering on Panfrost: $(grep -m1 renderer <<<"$out")"
fps=$(grep -o '([0-9.]* fps)' <<<"$out" | tail -n 1 | tr -d '(a-z )')
[ -n "$fps" ] || die "kmscube printed no frame rate: $(tail -n 3 <<<"$out")"
awk -v f="$fps" -v r="$rate" 'BEGIN { exit !(f >= r - 1 && f <= r + 1) }' ||
    die "screen runs at $fps Hz, not $rate"
echo "PASS: $(grep -o 'Mali-G52[^"]*' <<<"$out"), $frames frames at $fps fps"
