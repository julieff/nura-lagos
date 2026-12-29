#!/usr/bin/env bash
# Build the Bluetooth address program and the Bluetooth test programs as static
# aarch64 binaries into work/connsys/test-bin (the test image picks them up).
# Runs in a throwaway, unprivileged debian container: the build image has no
# aarch64 C library.
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p work/connsys/test-bin
docker run --rm -v "$PWD:/src" -w /src debian:stable-slim bash -ec '
    apt-get update -qq >/dev/null
    apt-get install -y -qq gcc-aarch64-linux-gnu libc6-dev-arm64-cross >/dev/null
    for program in aports/motorola-lagos-connsys/lagos-btaddr \
        tools/connsys/bt-scan-test tools/connsys/bt-loop-test; do
        aarch64-linux-gnu-gcc -Wall -O2 -static \
            -o work/connsys/test-bin/${program##*/} $program.c
    done
    chown '"$(id -u):$(id -g)"' work/connsys/test-bin/*'
ls -l work/connsys/test-bin
