# Where a test build lives. Sourced from the repository root.
# CONNSYS=mainline, the default, is the test image with our Wi-Fi/Bluetooth drivers.
# CONNSYS=vendor is for kernels before those, which used MediaTek's modules.
# CONNSYS=nura is the default kernel with all that the installed Nura needs built in.
CONNSYS=${CONNSYS:-mainline}
case "$CONNSYS" in
mainline) build=work/build-connsys root=work/initramfs-connsys bootimg=work/linux-boot-connsys.img ;;
nura)     build=work/build-nura root=work/initramfs-connsys bootimg=work/nura-boot-connsys.img ;;
vendor)   build=work/build-linux root=work/initramfs bootimg=work/linux-boot.img ;;
*) echo "CONNSYS must be mainline, nura or vendor" >&2; exit 1 ;;
esac
initramfs=$root.cpio.gz
