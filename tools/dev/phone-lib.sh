# Shared by the checks on a phone that runs a RAM test kernel (telnet shell).
# Source it from the repository root.

# Say what is wrong and stop.
die() {
    echo "FAIL: $*" >&2
    exit 1
}

# phone <command>: run a command on the phone and print its output.
phone() { tools/dev/phone-sh.py "$1"; }

need_phone() {
    phone true >/dev/null 2>&1 || die "no shell on the phone: run tools/dev/boot-linux.sh"
}

# Mount the installed Nura system read-only at /ro on the phone, to use its
# programs with chroot. userdata holds the Nura image; its second partition is
# the root. Only /ro/tmp can be written, and that is in memory.
mount_nura_root() {
    phone '
        if ! grep -qs " /ro " /proc/mounts; then
            userdata=$(for part in /sys/class/block/mmcblk0p*; do
                grep -qs "^PARTNAME=userdata$" $part/uevent && echo ${part##*/}
            done)
            losetup -r -P /dev/loop0 /dev/$userdata && sleep 1 &&
                mkdir -p /ro &&
                mount -t ext4 -o ro,noload /dev/loop0p2 /ro &&
                mount -t tmpfs tmpfs /ro/tmp &&
                for dir in proc sys dev; do mount --bind /$dir /ro/$dir; done
        fi' >/dev/null
}
