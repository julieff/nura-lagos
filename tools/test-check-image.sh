#!/usr/bin/env bash
# check-image.sh against small images made without root.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
fail=0

kernel() { # file, image_size in MiB
    python3 -c 'import gzip,struct,sys
h=bytearray(64); struct.pack_into("<Q",h,16,int(sys.argv[2])<<20); h[56:60]=b"ARMd"
open(sys.argv[1],"wb").write(gzip.compress(bytes(h)+bytes(4096)))' "$1" "$2"
}
boot() { # directory: a good /boot
    mkdir -p "$1/extlinux" "$1/dtbs/mediatek"
    kernel "$1/vmlinuz" 40
    echo ramdisk > "$1/initramfs"
    echo dtb > "$1/dtbs/mediatek/mt6768-motorola-lagos.dtb"
    printf 'default Nura\nlabel Nura\n\tkernel /vmlinuz\n\tfdt /dtbs/mediatek/mt6768-motorola-lagos.dtb\n\tinitrd /initramfs\n\tappend console=tty0 pmos_root_uuid=1234\n' \
        > "$1/extlinux/extlinux.conf"
}
image() { # image, boot directory
    truncate -s 40M "$1"
    printf 'label: dos\nstart=2048, size=40960, type=83\nstart=43008, size=20480, type=83\n' | sfdisk -q "$1"
    truncate -s 20M "$t/p1"
    mke2fs -q -F -t ext2 -L pmOS_boot -d "$2" "$t/p1"
    dd if="$t/p1" of="$1" bs=512 seek=2048 conv=notrunc status=none
    rm "$t/p1"
    local r=$t/root; rm -rf "$r"; mkdir -p "$r/etc/apk/repositories.d"
    # pmbootstrap rewrites this file, so it cannot hold our repository.
    echo "${rewritten-http://mirror.example/main}" > "$r/etc/apk/repositories"
    echo "${repo-https://julieff.github.io/nura-lagos/edge}" > "$r/etc/apk/repositories.d/motorola-lagos.list"
    # The initramfs runs /sbin/init (usr/bin): systemd's package links it.
    mkdir -p "$r/usr/bin" "$r/usr/lib/systemd"
    echo systemd > "$r/usr/lib/systemd/systemd"
    ln -s "${init-../lib/systemd/systemd}" "$r/usr/bin/init"
    truncate -s 10M "$t/p2"
    mke2fs -q -F -t ext4 -L pmOS_root -d "$r" "$t/p2"
    dd if="$t/p2" of="$1" bs=512 seek=43008 conv=notrunc status=none
    rm "$t/p2"
}
case_() { # name, expected (pass|fail), command that spoils the /boot in $b
    local b=$t/boot-$1; boot "$b"; eval "$3"; image "$t/$1.img" "$b"
    if "$here/check-image.sh" "$t/$1.img" >/dev/null 2>&1; then r=pass; else r=fail; fi
    [ $r = "$2" ] || { echo "FAIL: $1 should $2" >&2; fail=1; }
}
case_ good pass :
case_ root-arg fail 'sed -i "s/console=tty0/console=tty0 root=\/dev\/mmcblk0p45/" $b/extlinux/extlinux.conf'
case_ panic-arg fail 'sed -i "s/console=tty0/console=tty0 panic=10/" $b/extlinux/extlinux.conf'
case_ raw-kernel fail 'gzip -dc $b/vmlinuz > $b/k && mv $b/k $b/vmlinuz'
case_ big-kernel fail 'kernel $b/vmlinuz 70'
case_ no-dtb fail 'rm $b/dtbs/mediatek/*.dtb'
case_ no-initramfs fail 'rm $b/initramfs'
case_ no-extlinux fail 'rm $b/extlinux/extlinux.conf'
repo=http://mirror.example/edge case_ no-repo fail :
repo=none rewritten=https://julieff.github.io/nura-lagos/edge case_ repo-in-rewritten-file fail :
init=/bin/busybox case_ openrc-init fail :
[ $fail = 0 ] && echo "PASS: check-image"
exit $fail
