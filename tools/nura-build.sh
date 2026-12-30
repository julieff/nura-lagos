#!/usr/bin/env bash
# Build our packages and a Nura image for the Moto G06. Run it yourself: it calls
# sudo, and pmbootstrap asks you for the password of the phone's user.
# Output: work/nura/motorola-lagos.img, and what tools/nura-packages.sh makes
# UI=console tools/nura-build.sh builds the console image instead of Phosh.
# UPDATE=1 tools/nura-build.sh fetches the latest pmaports first.
set -euo pipefail
cd "$(dirname "$0")/.."
root=$PWD
export UI=${UI:-phosh}
[ -f work/ssh/id_ed25519 ] || {
    mkdir -p work/ssh
    ssh-keygen -q -t ed25519 -N '' -C nura-lagos-test -f work/ssh/id_ed25519
}

# The packages, and the pmbootstrap configuration used below.
tools/nura-packages.sh

out=$root/work/nura
pmwork=$out/pmbootstrap

pmb() {
    $root/work/pmbootstrap-venv/bin/pmbootstrap -c $out/pmbootstrap.cfg "$@"
}

finish() {
    sudo cat $pmwork/log.txt >$out/build.log 2>/dev/null || true
    pmb shutdown >/dev/null 2>&1 || true
}
trap finish EXIT
rm -rf $out/export

# Our repository may not be published yet: apk must not stop over that.
# --zap: a root filesystem left over from an earlier run keeps its old init.
# The same busy /proc can stop the install at its very end: try once more.
install() { PMB_APK_FORCE_MISSING_REPOSITORIES=1 pmb install --zap; }
install || {
    sleep 10
    pmb shutdown || true
    install
}

pmb export $out/export
cp -L $out/export/motorola-lagos.img $out/motorola-lagos.img
tools/finish-image.sh $out/motorola-lagos.img
echo "built $out/motorola-lagos.img"
