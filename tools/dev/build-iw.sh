#!/usr/bin/env bash
# Build a static aarch64 iw for the RAM test image (work/iw-build/iw.aarch64).
# Uses a throwaway, unprivileged Debian container; needs network access.
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p work/iw-build
docker run --rm -v "$PWD/work/iw-build:/w" -w /w debian:stable-slim bash -ec '
    dpkg --add-architecture arm64
    apt-get update -qq >/dev/null
    apt-get install -y -qq xz-utils gcc-aarch64-linux-gnu make pkg-config curl ca-certificates \
        libnl-3-dev:arm64 libnl-genl-3-dev:arm64 >/dev/null 2>&1
    [ -f iw.tar.xz ] ||
        curl -fsSL https://www.kernel.org/pub/software/network/iw/iw-6.9.tar.xz -o iw.tar.xz
    tar xf iw.tar.xz
    cd iw-6.9
    export PKG_CONFIG_LIBDIR=/usr/lib/aarch64-linux-gnu/pkgconfig
    make CC=aarch64-linux-gnu-gcc LDFLAGS=-static >/dev/null
    cp iw /w/iw.aarch64
    chown '"$(id -u):$(id -g)"' /w/iw.aarch64'
