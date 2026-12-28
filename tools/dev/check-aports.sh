#!/usr/bin/env bash
# Assert that our packages are consistent and safe to publish. Needs no root.
set -uo pipefail
cd "$(dirname "$0")/../.."
fail=0
bad() { echo "FAIL: $*" >&2; fail=1; }
k=aports/linux-julieff-lagos
d=aports/device-motorola-lagos
[ -f $k/APKBUILD ] && [ -f $d/APKBUILD ] || { echo "FAIL: no aports" >&2; exit 1; }
[ -f work/pmaports/kconfigcheck.toml ] || { echo "FAIL: no work/pmaports: run tools/fetch-sources.sh" >&2; exit 1; }

# Every source is a file of ours, the kernel tarball made from the pinned
# commit, or a download, and has the right checksum.
tools/kernel-source.sh || bad "cannot pack the kernel source: run tools/fetch-sources.sh"
for a in aports/*/; do
    (
        cd "$a" || exit 1
        set +u
        . ./APKBUILD
        n=0
        for f in $source; do
            case $f in https://*)   # abuild downloads it and compares the checksum
                grep -qE "^[0-9a-f]{128}  ${f##*/}$" <<< "$sha512sums" ||
                    { echo "FAIL: $pkgname: no checksum of ${f##*/}" >&2; n=1; }
                continue ;;
            esac
            [ -f "$f" ] || f=$OLDPWD/work/distfiles/$f
            want=$(awk -v n="${f##*/}" '$2 == n { print $1 }' <<< "$sha512sums")
            [ -n "$want" ] && [ "$(sha512sum "$f" 2>/dev/null | cut -d' ' -f1)" = "$want" ] ||
                { echo "FAIL: $pkgname: checksum of ${f##*/}" >&2; n=1; }
        done
        exit $n
    ) || fail=1
done

base=$(sed -n 's/^base=//p' tools/fetch-sources.sh)
branch=$(sed -n 's/^branch=//p' tools/fetch-sources.sh)
head=$(git -C linux-lagos rev-parse $branch) || bad "no linux-lagos repository"
[ "$(sed -n 's/^_commit="\(.*\)"/\1/p' $k/APKBUILD)" = "$head" ] || bad "kernel aport is not at the head of linux-lagos (branch $branch)"
git -C linux-lagos merge-base --is-ancestor $base $branch || bad "linux-lagos is not based on $base"
[ "$(git -C linux-lagos rev-parse HEAD)" = "$head" ] || bad "linux-lagos has another commit checked out than $branch"
[ -z "$(git -C linux-lagos status --porcelain --untracked-files=no)" ] || bad "linux-lagos has uncommitted changes"

cfg=$k/config-julieff-lagos.aarch64
tools/dev/gen-kernel-config.sh work/gen-config >/dev/null || bad "cannot generate the kernel config"
cmp -s work/gen-config $cfg || bad "$cfg differs from what gen-kernel-config.sh produces"
. tools/dev/kernel-config-checks.sh
check_config $cfg
tools/dev/check-kconfig.py work/pmaports/kconfigcheck.toml $cfg 7.4.0 default nftables || fail=1

for kv in 'arch="aarch64"' 'dtb="mediatek/mt6768-motorola-lagos"' 'generate_extlinux_config="true"' 'flash_method="none"'; do
    grep -qx "deviceinfo_$kv" $d/deviceinfo || bad "deviceinfo lacks deviceinfo_$kv"
done
cmdline=$(tr '\n' ' ' < $d/kernel-cmdline.conf)
# plymouth.enable=0: plymouthd sometimes crashes on quit and greetd then never
# shows the greeter. mem_sleep_default=s2idle: deep suspend never wakes up
# (it needs a forced restart), and Phosh suspends after 15 idle minutes.
# spidev.bufsiz: a picture of the fingerprint reader in one transfer.
for w in clk_ignore_unused console=tty0 watchdog.handle_boot_enabled=1 watchdog.open_timeout=180 \
         plymouth.enable=0 -splash mem_sleep_default=s2idle spidev.bufsiz=16384; do
    [[ " $cmdline " == *" $w "* ]] || bad "command line lacks $w"
done
[[ " $cmdline" != *" root="* && " $cmdline" != *" panic="* ]] || bad "command line sets root= or panic="

# On the phone apk takes the highest version from any repository. Should
# upstream ever port this phone, its packages must not replace ours: the kernel
# has a name of our own, and the device package (whose name pmbootstrap fixes)
# a version upstream will not reach.
[ "$(sed -n 's/^pkgname=//p' $k/APKBUILD)" = linux-julieff-lagos ] || bad "the kernel package name is one upstream could use"
[ "$(sed -n 's/^pkgver=//p' $d/APKBUILD)" -ge 9000 ] 2>/dev/null || bad "an upstream device package would outrank ours"

# Nothing to be published may carry a personal address.
addr=$(grep -rhE '^(From|Signed-off-by):|^maintainer=|# (Co-)?[Mm]aintainer' aports patches |
       grep '@' | grep -v '@users\.noreply\.github\.com' || true)
# In the kernel, the patches of others keep their authors' public addresses. Ours
# and every committer must be free of any, and yours must be nowhere.
addr+=$({ git -C linux-lagos log --format='%ce' $base..$branch
          git -C linux-lagos log --author='@users\.noreply\.github\.com' \
              --format='%ae%n%(trailers:key=Signed-off-by,key=Co-authored-by,valueonly)' $base..$branch; } |
       grep '@' | grep -v '@users\.noreply\.github\.com\|<noreply@anthropic\.com>' || true)
# The global setting: this repository's own may be the public noreply address.
me=$(git config --global user.email | grep -v '@users\.noreply\.github\.com$' || true)
[ -z "$me" ] || addr+=$(git -C linux-lagos log --format='%ae %ce %B' $base..$branch | grep -F "$me" || true)
[ -z "$addr" ] || bad "a personal address would be published: $(wc -l <<< "$addr") line(s)"

[ $fail = 0 ] && echo "PASS: aports"
exit $fail
