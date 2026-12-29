#!/usr/bin/env bash
# Build a directory of kernel modules against the kernel that build-kernel.sh
# built, copy them to a phone running it, and load them: no restart needed.
# A module of that name that is loaded already is replaced.
# Usage: push-module.sh DIRECTORY [MODULE...]    (default: all in the directory)
set -euo pipefail
cd "$(dirname "$0")/../.."
. tools/dev/variant.sh
dir=$(realpath --relative-to=. "${1:?usage: push-module.sh DIRECTORY [MODULE...]}"); shift

phone() { tools/dev/phone-sh.py "$1"; }
running=$(phone 'uname -r' | tr -d '\r')
built=$(cat $build/include/config/kernel.release)
[ "$running" = "$built" ] || {
    echo "the phone runs $running, but the build is $built" >&2
    exit 1
}

# build-kernel.sh makes no modules, so what they need may be missing or old.
tools/in-docker.sh bash -ec 'export ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu-
    make -s -C linux-lagos O=/src/$0 modules_prepare
    make -s -C linux-lagos O=/src/$0 M=/src/$1 modules' $build $dir
[ $# -gt 0 ] || set -- $(cd $dir && ls *.ko | sed 's/\.ko$//')
ip=$(ip -4 addr | grep -oE '172\.16\.42\.[0-9]+' | grep -v '\.255$' | head -1)
[ -n "$ip" ] || {
    echo "no USB network to the phone" >&2
    exit 1
}

port=8765
python3 -I -m http.server $port --bind $ip -d $dir >/dev/null 2>&1 &
server=$!
trap 'kill $server 2>/dev/null' EXIT
sleep 1
for module; do
    phone "
        wget -q -O /tmp/$module.ko http://$ip:$port/$module.ko || exit 1
        grep -q '^${module//-/_} ' /proc/modules && { rmmod $module || exit 1; }
        insmod /tmp/$module.ko && echo loaded $module"
done
