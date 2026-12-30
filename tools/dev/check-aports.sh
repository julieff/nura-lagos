#!/usr/bin/env bash
# Assert that our packages are consistent and safe to publish. Needs no root.
set -uo pipefail
cd "$(dirname "$0")/../.."
fail=0

bad() {
    echo "FAIL: $*" >&2
    fail=1
}

kernel_pkg=aports/linux-julieff-lagos
device_pkg=aports/device-motorola-lagos
[ -f $kernel_pkg/APKBUILD ] && [ -f $device_pkg/APKBUILD ] || {
    echo "FAIL: no aports" >&2
    exit 1
}

[ -f work/pmaports/kconfigcheck.toml ] || {
    echo "FAIL: no work/pmaports: run tools/fetch-sources.sh" >&2
    exit 1
}

# Every source is a file of ours, the kernel tarball made from the pinned
# commit, or a download, and has the right checksum.
tools/kernel-source.sh || bad "cannot pack the kernel source: run tools/fetch-sources.sh"
for package_dir in aports/*/; do
    (
        cd "$package_dir" || exit 1
        set +u
        . ./APKBUILD
        package_failed=0
        for file in $source; do
            if [[ $file == https://* ]]; then # abuild downloads it and compares the checksum
                grep -qE "^[0-9a-f]{128}  ${file##*/}$" <<<"$sha512sums" || {
                    echo "FAIL: $pkgname: no checksum of ${file##*/}" >&2
                    package_failed=1
                }
                continue
            fi
            [ -f "$file" ] || file=$OLDPWD/work/distfiles/$file
            want=$(awk -v n="${file##*/}" '$2 == n { print $1 }' <<<"$sha512sums")
            [ -n "$want" ] && [ "$(sha512sum "$file" 2>/dev/null | cut -d' ' -f1)" = "$want" ] || {
                echo "FAIL: $pkgname: checksum of ${file##*/}" >&2
                package_failed=1
            }
        done
        exit $package_failed
    ) || fail=1
done

# The plugin has a copy of the code that makes network interfaces.
for file in modem-link.c modem-link.h; do
    cmp -s <(sed -n "/^+++ b\/.*mtk-ccci\/$file\$/,/^diff /{/^+++ /d;s/^+//p}" \
        aports/motorola-lagos-modemmanager/mtk-ccci.patch) aports/motorola-lagos-modem/$file ||
        bad "$file in mtk-ccci.patch differs from ours"
done

base=$(sed -n 's/^base=//p' tools/fetch-sources.sh)
branch=$(sed -n 's/^branch=//p' tools/fetch-sources.sh)
head=$(git -C linux-lagos rev-parse $branch) || bad "no linux-lagos repository"
[ "$(sed -n 's/^_commit="\(.*\)"/\1/p' $kernel_pkg/APKBUILD)" = "$head" ] ||
    bad "kernel aport is not at the head of linux-lagos (branch $branch)"
git -C linux-lagos merge-base --is-ancestor $base $branch || bad "linux-lagos is not based on $base"
[ "$(git -C linux-lagos rev-parse HEAD)" = "$head" ] ||
    bad "linux-lagos has another commit checked out than $branch"
[ -z "$(git -C linux-lagos status --porcelain --untracked-files=no)" ] ||
    bad "linux-lagos has uncommitted changes"

config=$kernel_pkg/config-julieff-lagos.aarch64
tools/dev/gen-kernel-config.sh work/gen-config >/dev/null || bad "cannot generate the kernel config"
cmp -s work/gen-config $config || bad "$config differs from what gen-kernel-config.sh produces"
. tools/dev/kernel-config-checks.sh
check_config $config
tools/dev/check-kconfig.py work/pmaports/kconfigcheck.toml $config 7.4.0 default nftables || fail=1

for setting in 'arch="aarch64"' 'dtb="mediatek/mt6768-motorola-lagos"' \
    'generate_extlinux_config="true"' 'flash_method="none"'; do
    grep -qx "deviceinfo_$setting" $device_pkg/deviceinfo ||
        bad "deviceinfo lacks deviceinfo_$setting"
done
cmdline=$(tr '\n' ' ' <$device_pkg/kernel-cmdline.conf)

# plymouth.enable=0: plymouthd sometimes crashes on quit and greetd then never
# shows the greeter. mem_sleep_default=s2idle: deep suspend never wakes up
# (it needs a forced restart), and Phosh suspends after 15 idle minutes.
# spidev.bufsiz: a picture of the fingerprint reader in one transfer.
for word in clk_ignore_unused console=tty0 watchdog.handle_boot_enabled=1 watchdog.open_timeout=180 \
    plymouth.enable=0 -splash mem_sleep_default=s2idle spidev.bufsiz=16384; do
    [[ " $cmdline " == *" $word "* ]] || bad "command line lacks $word"
done
[[ " $cmdline" != *" root="* && " $cmdline" != *" panic="* ]] ||
    bad "command line sets root= or panic="

# On the phone apk takes the highest version from any repository. Should
# upstream ever port this phone, its packages must not replace ours: the kernel
# has a name of our own, and the device package (whose name pmbootstrap fixes)
# a version upstream will not reach.
[ "$(sed -n 's/^pkgname=//p' $kernel_pkg/APKBUILD)" = linux-julieff-lagos ] ||
    bad "the kernel package name is one upstream could use"
[ "$(sed -n 's/^pkgver=//p' $device_pkg/APKBUILD)" -ge 9000 ] 2>/dev/null ||
    bad "an upstream device package would outrank ours"

# The rules for devices hold for everything a service starts, also with a "+":
# in such a service the copy could not read the phone's partitions.
unit=$(grep -l '^Exec.*lagos-modem-copy' aports/motorola-lagos-modem/*.service)
[ "$(wc -w <<<"$unit")" = 1 ] || bad "not one service copies the modem's files"
grep -qE '^(DevicePolicy|DeviceAllow|PrivateDevices)=' $unit </dev/null &&
    bad "the service that copies the modem's files may not open the partitions"

# Nothing to be published may carry a personal address.
addresses=$(grep -rhE '^(From|Signed-off-by):|^maintainer=|# (Co-)?[Mm]aintainer' aports patches |
    grep '@' | grep -v '@users\.noreply\.github\.com' || true)

# In the kernel, the patches of others keep their authors' public addresses. Ours
# and every committer must be free of any, and yours must be nowhere.
addresses+=$({
    git -C linux-lagos log --format='%ce' $base..$branch
    git -C linux-lagos log --author='@users\.noreply\.github\.com' \
        --format='%ae%n%(trailers:key=Signed-off-by,key=Co-authored-by,valueonly)' $base..$branch
} | grep '@' | grep -v '@users\.noreply\.github\.com\|<noreply@anthropic\.com>' || true)

# The global setting: this repository's own may be the public noreply address.
my_address=$(git config --global user.email | grep -v '@users\.noreply\.github\.com$' || true)
[ -z "$my_address" ] || addresses+=$(git -C linux-lagos log --format='%ae %ce %B' $base..$branch |
    grep -F "$my_address" || true)
[ -z "$addresses" ] || bad "a personal address would be published: $(wc -l <<<"$addresses") line(s)"

[ $fail = 0 ] && echo "PASS: aports"
exit $fail
