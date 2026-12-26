# Where a test build lives. Sourced from the repository root.
# CONNSYS=mainline builds the kernel with our own Wi-Fi/Bluetooth chip driver
# (kernel branch lagos-connsys) beside the usual one, which uses MediaTek's modules.
# CONNSYS=nura is that kernel with all that the installed Nura needs built in.
case "${CONNSYS:-vendor}" in
mainline) build=work/build-connsys root=work/initramfs-connsys bootimg=work/linux-boot-connsys.img ;;
nura)     build=work/build-nura root=work/initramfs-connsys bootimg=work/nura-boot-connsys.img ;;
vendor)   build=work/build-linux root=work/initramfs bootimg=work/linux-boot.img ;;
*) echo "CONNSYS must be mainline, nura or vendor" >&2; exit 1 ;;
esac
initramfs=$root.cpio.gz
