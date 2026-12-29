# Where a test build lives. Sourced from the repository root.
# CONNSYS=mainline, the default, is the test image.
# CONNSYS=nura is the default kernel with all that the installed Nura needs built in.
CONNSYS=${CONNSYS:-mainline}
case "$CONNSYS" in
    mainline)
        build=work/build-connsys
        bootimg=work/linux-boot-connsys.img
        ;;
    nura)
        build=work/build-nura
        bootimg=work/nura-boot-connsys.img
        ;;
    *)
        echo "CONNSYS must be mainline or nura" >&2
        exit 1
        ;;
esac
root=work/initramfs-connsys
initramfs=$root.cpio.gz
