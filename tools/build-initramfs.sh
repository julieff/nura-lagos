#!/usr/bin/env bash
# Pack initramfs/init and a static busybox into work/initramfs.cpio.gz.
set -euo pipefail
cd "$(dirname "$0")/.."
bb=work/busybox/usr/bin/busybox
[ -f $bb ] || { echo "no $bb: run tools/fetch-sources.sh" >&2; exit 1; }
root=work/initramfs
rm -rf $root
mkdir -p $root/{bin,dev,proc,sys,tmp}
install -m 755 $bb $root/bin/busybox
install -m 755 initramfs/init $root/init
(cd $root && find . | LC_ALL=C sort | busybox cpio -o -H newc -R 0:0 2>/dev/null) | gzip -9n > work/initramfs.cpio.gz
