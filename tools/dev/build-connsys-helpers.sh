#!/usr/bin/env bash
# Build the connectivity helper programs of aports/motorola-lagos-connsys as
# static aarch64 binaries into work/connsys/bin (the test image picks them up).
# Runs in a throwaway, unprivileged debian container: the build image has no
# aarch64 C library. The Bluetooth test programs go to work/connsys/test-bin.
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p work/connsys/{bin,test-bin}
docker run --rm -v "$PWD:/src" -w /src debian:stable-slim bash -ec '
    apt-get update -qq >/dev/null
    apt-get install -y -qq gcc-aarch64-linux-gnu libc6-dev-arm64-cross >/dev/null
    for t in wmtdetect wmtlaunch stpbt-bridge; do
        aarch64-linux-gnu-gcc -O2 -static -pthread -o work/connsys/bin/$t aports/motorola-lagos-connsys/$t.c
    done
    for t in lagos-btaddr bt-scan-test bt-loop-test; do
        aarch64-linux-gnu-gcc -Wall -O2 -static -o work/connsys/test-bin/$t tools/connsys/$t.c
    done
    chown '"$(id -u):$(id -g)"' work/connsys/bin/* work/connsys/test-bin/*'
ls -l work/connsys/bin work/connsys/test-bin
