#!/usr/bin/env bash
# Build static aarch64 wpa_supplicant and wpa_cli for the RAM test image
# (work/wpa-build/). Uses a throwaway, unprivileged Debian container; needs network.
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p work/wpa-build
docker run --rm -v "$PWD/work/wpa-build:/w" -w /w debian:stable-slim bash -ec '
    dpkg --add-architecture arm64
    apt-get update -qq >/dev/null
    apt-get install -y -qq gcc-aarch64-linux-gnu make pkg-config curl ca-certificates \
        libnl-3-dev:arm64 libnl-genl-3-dev:arm64 libtommath-dev:arm64 >/dev/null 2>&1
    [ -f wpa.tar.gz ] || curl -fsSL https://w1.fi/releases/wpa_supplicant-2.11.tar.gz -o wpa.tar.gz
    tar xf wpa.tar.gz
    cd wpa_supplicant-2.11/wpa_supplicant
    cat > .config <<CFG
CONFIG_DRIVER_NL80211=y
CONFIG_LIBNL32=y
CONFIG_TLS=internal
CONFIG_CTRL_IFACE=y
CONFIG_IEEE80211W=y
CONFIG_IEEE80211N=y
CONFIG_NO_RANDOM_POOL=n
CONFIG_BACKEND=file
LDFLAGS += -static
LIBS += -lpthread -ldl
LIBS_c += -lpthread -ldl
CFG
    export PKG_CONFIG_LIBDIR=/usr/lib/aarch64-linux-gnu/pkgconfig
    make CC=aarch64-linux-gnu-gcc -j"$(nproc)" wpa_supplicant wpa_cli >/dev/null
    cp wpa_supplicant wpa_cli /w/
    chown '"$(id -u):$(id -g)"' /w/wpa_supplicant /w/wpa_cli'
