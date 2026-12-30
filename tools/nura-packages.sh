#!/usr/bin/env bash
# Build and sign our packages for the Moto G06, without an image. Run it
# yourself: it calls sudo. tools/nura-build.sh runs it before it makes the image.
# Output: work/nura/packages (ready to publish), work/nura/build.log
# UPDATE=1 tools/nura-packages.sh fetches the latest pmaports first; otherwise
# the copy in work/nura/pmaports is used, if there is one.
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

# Use the pmaports that is there, without the packages that the last run copied
# into it. --git-dir: with a broken .git there, plain git would take this
# repository instead and throw away its changes.
pmaports_git() { git --git-dir=$pmaports/.git --work-tree=$pmaports "$@"; }
reuse_pmaports() {
    [ -d $pmaports/.git ] || return 1
    if [ -n "${UPDATE:-}" ]; then
        pmaports_git fetch -q --depth 1 origin HEAD || {
            echo "cannot update $pmaports" >&2
            exit 1
        }
        pmaports_git reset -q --hard FETCH_HEAD || return 1
    else
        pmaports_git reset -q --hard || return 1
    fi
    (cd $pmaports && pmaports_git clean -qffdx) || return 1
    echo "using pmaports of $(pmaports_git log -1 --format=%cs) (UPDATE=1 fetches the latest)"
}

reuse_pmaports || {
    rm -rf $pmaports
    git clone -q --depth 1 https://gitlab.nura.eco/nura/pmaports.git $pmaports
}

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
# Sources come from Alpine's copy where it has one: GitLab makes its archives on
# request, and GitHub's runner once got one with another checksum.
sudo tee $pmwork/config_abuild/abuild.conf >/dev/null <<'CONF'
PACKAGER_PRIVKEY="/mnt/pmbootstrap/abuild-config/nura-lagos.rsa"
DISTFILES_MIRROR="https://distfiles.alpinelinux.org/distfiles/edge"
CONF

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
        motorola-lagos-fingerprint motorola-lagos-modem motorola-lagos-modemmanager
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
