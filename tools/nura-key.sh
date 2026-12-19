#!/usr/bin/env bash
# Make the package signing key, once. The private half stays in work/keys.
set -euo pipefail
cd "$(dirname "$0")/.."
key=work/keys/nura-lagos.rsa
pub=aports/motorola-lagos-repo/nura-lagos.rsa.pub
if [ -f $pub ]; then
    [ -f $key ] && echo "key already there" && exit 0
    echo "$pub is committed but $key is missing: restore your copy of the key" >&2
    exit 1
fi
mkdir -p work/keys "$(dirname $pub)"
[ -f $key ] || (umask 077; openssl genrsa -out $key 4096 2>/dev/null)
openssl rsa -in $key -pubout -out $pub 2>/dev/null
echo "made $key: keep a copy of it somewhere safe"
