#!/usr/bin/env bash
# Build the modem's file service for the RAM test image and copy it, with the
# script that fetches the modem's files, to /tmp on the phone.
set -euo pipefail
cd "$(dirname "$0")/../.."
src=aports/motorola-lagos-modem
out=work/modem-build
make -s -C $src test >/dev/null
mkdir -p $out
# The build image has no aarch64 C library. work/arm64-libc is one that was
# copied from another image: usr/include and usr/lib of a Debian for arm64.
[ -f work/arm64-libc/usr/lib/aarch64-linux-gnu/libc.a ] || {
    echo "no C library in work/arm64-libc" >&2
    exit 1
}
tools/in-docker.sh bash -ec '
    r=/src/work/arm64-libc
    aarch64-linux-gnu-gcc -std=gnu11 -O2 -Wall -Wextra -static --sysroot=$r \
        -B$r/usr/lib/aarch64-linux-gnu -isystem $r/usr/include/aarch64-linux-gnu \
        -isystem $r/usr/include -L$r/usr/lib/aarch64-linux-gnu \
        -o $1/lagos-modem-files $0/{lagos-modem-files,modem-files,modem-proto}.c' $src $out
tools/in-docker.sh bash -ec '
    r=/src/work/arm64-libc
    aarch64-linux-gnu-gcc -std=gnu11 -O2 -Wall -Wextra -static --sysroot=$r \
        -B$r/usr/lib/aarch64-linux-gnu -isystem $r/usr/include/aarch64-linux-gnu \
        -isystem $r/usr/include -L$r/usr/lib/aarch64-linux-gnu \
        -o $1/lagos-modem-at $0/{lagos-modem-at,modem-at,modem-link}.c
    aarch64-linux-gnu-gcc -std=gnu11 -O2 -Wall -Wextra -static --sysroot=$r \
        -B$r/usr/lib/aarch64-linux-gnu -isystem $r/usr/include/aarch64-linux-gnu \
        -isystem $r/usr/include -L$r/usr/lib/aarch64-linux-gnu \
        -o $1/lagos-modem-sms $0/{lagos-modem-sms,modem-sms,modem-at}.c' $src $out
cp $src/lagos-modem-copy $out/
ip=$(ip -4 addr | grep -oE '172\.16\.42\.[0-9]+' | grep -v '\.255$' | head -1)
[ -n "$ip" ] || {
    echo "no USB network to the phone" >&2
    exit 1
}
python3 -I -m http.server 8766 --bind "$ip" -d $out >/dev/null 2>&1 &
server=$!
trap 'kill $server 2>/dev/null' EXIT
sleep 1
tools/dev/phone-sh.py "cd /tmp && for f in lagos-modem-files lagos-modem-at lagos-modem-sms lagos-modem-copy; do
    rm -f \$f; wget -q http://$ip:8766/\$f && chmod +x \$f || exit 1; done; echo copied"
