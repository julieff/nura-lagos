#!/usr/bin/env bash
# Make the package signing key, once. The private half stays in work/keys.
set -euo pipefail
cd "$(dirname "$0")/.."
key=work/keys/nura-lagos.rsa
pub=aports/motorola-lagos-repo/nura-lagos.rsa.pub
# The repository package carries the public key and the address: whoever builds
# their own repository changes both, so their checksums are redone here.
sums() {
    local d=aports/motorola-lagos-repo f
    [ -f $d/APKBUILD ] || return 0
    for f in nura-lagos.rsa.pub motorola-lagos.list; do
        sed -i "s|^[0-9a-f]\{128\}  $f\$|$(sha512sum $d/$f | cut -d' ' -f1)  $f|" $d/APKBUILD
    done
}
if [ -f $pub ]; then
    [ -f $key ] && sums && echo "key already there" && exit 0
    echo "$pub is committed but $key is missing: restore your copy of the key" >&2
    exit 1
fi
mkdir -p work/keys "$(dirname $pub)"
[ -f $key ] || (umask 077; openssl genrsa -out $key 4096 2>/dev/null)
openssl rsa -in $key -pubout -out $pub 2>/dev/null
sums
echo "made $key: keep a copy of it somewhere safe"
