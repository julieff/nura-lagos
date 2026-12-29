#!/usr/bin/env bash
# Build and sign our packages for the Moto G06, without an image. Run it
# yourself: it calls sudo. tools/nura-build.sh runs it before it makes the image.
# Output: work/nura/packages (ready to publish), work/nura/build.log
set -euo pipefail
cd "$(dirname "$0")/.."
root=$PWD
[ "$(id -u)" != 0 ] || {
    echo "run this as yourself; it calls sudo where needed" >&2
    exit 1
}

venv=$root/work/pmbootstrap-venv
[ -x $venv/bin/pmbootstrap ] || {
    echo "run tools/nura-setup.sh first" >&2
    exit 1
}

# The phone only accepts packages signed with this key; never replace it silently.
key=$root/work/keys/nura-lagos.rsa
pub=$root/aports/motorola-lagos-repo/nura-lagos.rsa.pub
[ -f $key ] || {
    echo "no signing key $key: restore your copy of it" >&2
    exit 1
}

cmp -s <(openssl rsa -in $key -pubout 2>/dev/null) $pub || {
    echo "$key does not match $pub" >&2
    exit 1
}

ui=${UI:-phosh}

out=$root/work/nura
pmaports=$out/pmaports
pmwork=$out/pmbootstrap
mkdir -p $out
rm -rf $pmaports
git clone -q --depth 1 https://gitlab.nura.eco/nura/pmaports.git $pmaports
for package_dir in aports/*/; do
    name=$(basename $package_dir)
    found=$(find $pmaports -mindepth 2 -maxdepth 3 -type d -name "$name")
    [ -z "$found" ] || {
        echo "upstream now has its own $name ($found): rename or drop ours" >&2
        exit 1
    }
    cp -r $package_dir $pmaports/device/testing/
done
tools/kernel-source.sh
cp work/distfiles/linux-*.tar.gz $pmaports/device/testing/linux-julieff-lagos/

# Phosh, or "console", not "none": without a UI package pmbootstrap only
# offers OpenRC. Both default to systemd, which is what feeds the watchdog.
cat >$out/pmbootstrap.cfg <<CFG
[pmbootstrap]
aports = $pmaports
work = $pmwork
device = motorola-lagos
ui = $ui
ssh_keys = True
ssh_key_glob = $root/work/ssh/*.pub
sudo_timer = True
CFG

pmb() { $venv/bin/pmbootstrap -c $out/pmbootstrap.cfg "$@"; }

mkdir -p $pmwork/config_abuild $pmwork/config_apk_keys
[ -f $pmwork/version ] ||
    $venv/bin/python -c 'import pmb.config; print(pmb.config.work_version)' >$pmwork/version

# abuild runs inside the build chroot as uid 12345 and signs with our key.
sudo install -o 12345 -m 600 $key $pmwork/config_abuild/nura-lagos.rsa
sudo install -m 644 $pub $pmwork/config_abuild/nura-lagos.rsa.pub
sudo install -m 644 $pub $pmwork/config_apk_keys/nura-lagos.rsa.pub
echo 'PACKAGER_PRIVKEY="/mnt/pmbootstrap/abuild-config/nura-lagos.rsa"' |
    sudo tee $pmwork/config_abuild/abuild.conf >/dev/null

finish() {
    sudo cat $pmwork/log.txt >$out/build.log 2>/dev/null || true
    pmb shutdown >/dev/null 2>&1 || true
}
trap finish EXIT
pmb kconfig check linux-julieff-lagos

# pmbootstrap's cleanup sometimes finds a chroot's /proc still busy and gives up:
# shut down and try once more. Packages already built are not built again.
build() {
    pmb build --arch aarch64 linux-julieff-lagos device-motorola-lagos \
        firmware-motorola-lagos motorola-lagos-repo motorola-lagos-connsys \
        motorola-lagos-fingerprint
}

build || {
    sleep 10
    pmb shutdown || true
    build
}

# Our packages only, with the index pmbootstrap signed.
found=$(sudo find $pmwork/packages -name 'linux-julieff-lagos-*.apk' -path '*/aarch64/*' | head -n 1)
[ -n "$found" ] || {
    echo "no built kernel package under $pmwork/packages" >&2
    exit 1
}

rm -rf $out/packages
mkdir -p $out/packages/edge/aarch64
sudo cp "$(dirname "$found")"/*.apk "$(dirname "$found")"/APKINDEX.tar.gz $out/packages/edge/aarch64/
sudo chown -R "$(id -u):$(id -g)" $out/packages
echo "built the packages in $out/packages"
