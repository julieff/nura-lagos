#!/usr/bin/env bash
# Back up every partition of a rooted lagos except userdata, over adb.
# The result holds IMEI and calibration data: keep it private.
set -euo pipefail
umask 077
final=${1:-"$(dirname "$0")/../backup"}

# Work beside the target: a good backup is never written over.
out=$final.new
rm -rf "$out"
mkdir -p "$out"

# Run a command as root on the phone. -n keeps adb off our loop's stdin.
phone() { adb shell -n "su -c '$1'" | tr -d '\r'; }

# "name device size" for each distinct block device; dangling links are skipped.
list=$(phone '
    seen=" userdata-dev "
    seen="$seen$(readlink -f /dev/block/by-name/userdata) /dev/block/mmcblk0 "
    for l in /dev/block/by-name/*; do
        n=${l##*/}
        d=$(readlink -f $l)
        case $n in userdata | mmcblk0) continue ;; esac
        [ -b "$d" ] || continue
        case "$seen" in *" $d "*) continue ;; esac
        seen="$seen$d "
        echo "$n $d $(blockdev --getsize64 $d)"
    done')
[ -n "$list" ] || {
    echo "no partitions listed (is su granted to adb?)" >&2
    exit 1
}

: >"$out/partitions.txt"
: >"$out/SHA256SUMS"
: >"$out/volatile.txt"

# save: name, size, remote read command
save() {
    local name=$1 size=$2 cmd=$3 try here there
    for try in 1 2 3; do
        adb exec-out "su -c '$cmd'" </dev/null >"$out/$name.img"
        there=$(phone "$cmd | sha256sum")
        there=${there%% *}
        here=$(sha256sum "$out/$name.img")
        here=${here%% *}
        [ "$here" = "$there" ] && break
        echo "  $name changed during read (try $try)" >&2
    done
    if [ "$here" != "$there" ]; then
        echo "$name" >>"$out/volatile.txt"
        there=$here
    fi
    echo "$name $size" >>"$out/partitions.txt"
    echo "$there  $name.img" >>"$out/SHA256SUMS"
}

while read -r name dev size; do
    echo "$name ($size bytes)"
    save "$name" "$size" "cat $dev"
done <<<"$list"

echo gpt
save gpt 17408 "dd if=/dev/block/mmcblk0 bs=512 count=34 2>/dev/null"

touch "$out/complete"
if [ -e "$final" ]; then mv "$final" "$final.$(date +%Y%m%d-%H%M%S)"; fi
mv "$out" "$final"
echo "backup written to $final"
